import { neutralButton } from "../controlStyles";
import { Button, Flex, Popover, SegmentedControl, Text, TextField } from "@radix-ui/themes";
import { Download, FileOutput, GripVertical } from "lucide-preact";
import { useEffect, useState } from "preact/hooks";
import { download, dragFile, exportPages, pageImage, pageImages, parsePages, releaseUrl } from "../../pdf/src/export";
import { activePage } from "../../pdf/src/pdfjs";
import { errorText, name } from "../../pdf/src/state";
import styles from "./ExportMenu.module.css";

type Page = NonNullable<typeof activePage.value>;
type ExportType = "pdf" | "page" | "images";
const fileStem = () => name.value.replace(/\.pdf$/i, "") || "document";

function PageExports({ page }: { page: Page }) {
  const [ranges, setRanges] = useState("");
  const [current, setCurrent] = useState<{ blob: Blob; url: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const filename = `${fileStem()}-page-${page.number}.pdf`;

  useEffect(() => {
    let disposed = false;
    let url: string;
    exportPages(page.pdf, [page.number]).then((blob) => {
      if (disposed) return;
      url = URL.createObjectURL(blob);
      setCurrent({ blob, url });
    }).catch((err) => {
      if (!disposed) setError(errorText(err));
    });
    return () => {
      disposed = true;
      if (url) releaseUrl(url);
    };
  }, [page.pdf, page.number]);

  async function exportSelection(e: SubmitEvent) {
    e.preventDefault();
    if (busy) return;
    setError("");
    setBusy(true);
    const stem = fileStem();
    try {
      const pages = parsePages(ranges, page.count);
      const suffix = pages.length === 1 ? `page-${pages[0]}` : "selected-pages";
      download(await exportPages(page.pdf, pages), `${stem}-${suffix}.pdf`);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Flex direction="column" gap="3">
      <Button
        id="mdpdf-export-current"
        disabled={!current}
        draggable={Boolean(current)}
        title="Download this page or drag it to a folder"
        className={styles.file}
        onClick={() => current && download(current.blob, filename)}
        onDragStart={(e) => current && dragFile(e, current.blob, filename, current.url)}
      >
        <GripVertical />
        Export page {page.number}
        <Download />
      </Button>
      <form onSubmit={exportSelection}>
        <Flex direction="column" gap="2">
          <Text as="label" htmlFor="mdpdf-export-range" size="2" weight="medium">Pages to export</Text>
          <TextField.Root
            id="mdpdf-export-range"
            placeholder="e.g. 1, 3-5"
            value={ranges}
            onInput={(e) => setRanges(e.currentTarget.value)}
          />
          <Button type="submit" variant="soft" disabled={!ranges.trim() || busy}>
            Export selected pages
          </Button>
        </Flex>
      </form>
      {error && <Text size="2" color="red" role="alert">{error}</Text>}
    </Flex>
  );
}

interface ImageExport { blob: Blob; url: string; width: number; height: number }

function ImageExports({ page, wholePage }: { page: Page; wholePage: boolean }) {
  const [images, setImages] = useState<ImageExport[] | null>(null);
  const [error, setError] = useState("");
  useEffect(() => {
    const controller = new AbortController();
    let items: ImageExport[] = [];
    const pending = wholePage
      ? pageImage(page.pdf, page.number, controller.signal).then((image) => [image])
      : pageImages(page.pdf, page.number, controller.signal);
    pending.then((results) => {
      if (controller.signal.aborted) return;
      items = results.map((image) => ({ ...image, url: URL.createObjectURL(image.blob) }));
      setImages(items);
    }).catch((err) => {
      if (!controller.signal.aborted) setError(errorText(err));
    });
    return () => {
      controller.abort();
      items.forEach(({ url }) => releaseUrl(url));
    };
  }, [page.pdf, page.number, wholePage]);

  if (error) return <Text size="2" color="red" role="alert">{error}</Text>;
  if (!images) return <Text size="2" role="status">
    {wholePage ? `Rendering page ${page.number}…` : `Finding images on page ${page.number}…`}
  </Text>;
  if (!images.length) return <Text size="2">No embedded images on page {page.number}.</Text>;

  return (
    <Flex direction="column" gap="2" className={styles.images}>
      {images.map(({ blob, url, width, height }, i) => {
        const suffix = wholePage ? "" : `-image-${i + 1}`;
        const filename = `${fileStem()}-page-${page.number}${suffix}.png`;
        return (
          <Button asChild {...neutralButton} className={styles.image} key={url}>
            <a href={url} download={filename} draggable
              title="Download this PNG or drag it to a folder"
              onDragStart={(e) => dragFile(e, blob, filename, url)}
            >
              <img src={url} alt="" />
              <Flex direction="column" flexGrow="1">
                <Text size="2">{wholePage ? `Page ${page.number}` : `Image ${i + 1}`}</Text>
                <Text size="1" color="gray">{width} × {height} · PNG</Text>
              </Flex>
              <Download />
            </a>
          </Button>
        );
      })}
    </Flex>
  );
}

export function ExportMenu() {
  const page = activePage.value;
  const [tab, setTab] = useState<ExportType>("pdf");
  if (!page) return null;
  return (
    <Popover.Root modal onOpenChange={(open) => { if (open) setTab("pdf"); }}>
      <Popover.Trigger>
        <Button id="mdpdf-export" size="1" {...neutralButton}><FileOutput /> Export</Button>
      </Popover.Trigger>
      <Popover.Content align="end" width="280px" aria-label="Export PDF pages and images">
        <Flex direction="column" gap="3">
          <SegmentedControl.Root size="1" aria-label="Export type" value={tab}
            onValueChange={(value) => setTab(value as ExportType)}>
            <SegmentedControl.Item value="pdf">PDF</SegmentedControl.Item>
            <SegmentedControl.Item value="page" id="mdpdf-export-page-png">Page PNG</SegmentedControl.Item>
            <SegmentedControl.Item value="images" id="mdpdf-export-images">Images on page {page.number}</SegmentedControl.Item>
          </SegmentedControl.Root>
          <Flex direction="column" key={`${page.pdf.fingerprints[0]}:${page.number}:${tab}`}>
            {tab === "pdf" ? <PageExports page={page} /> : <ImageExports page={page} wholePage={tab === "page"} />}
          </Flex>
        </Flex>
      </Popover.Content>
    </Popover.Root>
  );
}

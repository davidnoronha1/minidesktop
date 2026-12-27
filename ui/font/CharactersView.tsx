import { Button, Flex, Text, TextField } from "@radix-ui/themes";
import { ChevronDown, ChevronRight, Copy, Maximize2, Search } from "lucide-preact";
import { useMemo, useState } from "preact/hooks";
import type { FontMeta } from "../../font/src/fonts";
import { CATEGORY_LABELS, formatCodePoint, type BlockCategory, type CharacterBlock } from "../../font/src/unicode";
import { neutralButton } from "../controlStyles";
import { Range } from "./Specimen";
import styles from "./App.module.css";

interface CharactersViewProps {
  family: string;
  meta: FontMeta | null;
  weight: number;
  italic: boolean;
  synthWeight: boolean;
  synthItalic: boolean;
  variationSettings?: string;
  onZoomChar: (char: string) => void;
}

const INITIAL_CELLS = 160;

export function CharactersView({
  family,
  meta,
  weight,
  italic,
  synthWeight,
  synthItalic,
  variationSettings,
  onZoomChar,
}: CharactersViewProps) {
  const [query, setQuery] = useState("");
  const [category, setCategory] = useState<BlockCategory | "All">("All");
  const [glyphSize, setGlyphSize] = useState(24);
  const [expanded, setExpanded] = useState<Record<string, boolean>>({});
  const [limits, setLimits] = useState<Record<string, number>>({});
  const [selected, setSelected] = useState<{ cp: number; block: string } | null>(null);
  const [copied, setCopied] = useState(false);

  const summary = meta?.characters;

  const filtered = useMemo(() => {
    if (!summary) return [];
    const q = query.trim().toLowerCase();
    const hexQuery = q.replace(/^u\+/, "");
    return summary.blocks.filter((block) => {
      if (category !== "All" && block.category !== category) return false;
      if (!q) return true;
      if (block.name.toLowerCase().includes(q) || block.category.toLowerCase().includes(q)) return true;
      return block.codePoints.some((cp) => {
        const ch = String.fromCodePoint(cp);
        return ch === query.trim() || cp.toString(16).includes(hexQuery);
      });
    });
  }, [summary, query, category]);

  if (!meta || !summary) {
    return (
      <div className={styles.pane}>
        <Text size="2" color="gray" style={{ padding: "24px" }}>
          Character map unavailable for this font.
        </Text>
      </div>
    );
  }

  const fontStyle = {
    fontFamily: family,
    fontWeight: weight,
    fontStyle: italic || synthItalic ? "italic" : "normal",
    fontSynthesisWeight: synthWeight ? "auto" : "none",
    fontSynthesisStyle: synthItalic ? "auto" : "none",
    fontVariationSettings: variationSettings,
  } as const;

  function toggleBlock(name: string) {
    setExpanded((current) => ({ ...current, [name]: !current[name] }));
  }

  function blockChars(block: CharacterBlock) {
    const q = query.trim().toLowerCase();
    if (!q || block.name.toLowerCase().includes(q) || block.category.toLowerCase().includes(q)) {
      return block.codePoints;
    }
    const hexQuery = q.replace(/^u\+/, "");
    return block.codePoints.filter((cp) =>
      String.fromCodePoint(cp) === query.trim() || cp.toString(16).includes(hexQuery));
  }

  const selectedChar = selected !== null ? String.fromCodePoint(selected.cp) : null;
  const cellMinWidth = Math.round(glyphSize * 2.1);
  const cellHeight = Math.round(glyphSize * 2.15);

  async function copyChar(ch: string) {
    try {
      await navigator.clipboard.writeText(ch);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1200);
    } catch {}
  }

  return (
    <div className={styles.charPane}>
      <div className={styles.charHeader}>
        <Flex align="center" justify="between" gap="3" wrap="wrap">
          <Text size="2" color="gray" className={styles.charSummaryLine}>
            <Text color="indigo" weight="medium">{summary.total.toLocaleString()}</Text> chars
            {" · "}{meta.numGlyphs.toLocaleString()} glyphs
            {" · "}{summary.blocks.length} blocks
            {" · "}{meta.format}
            {meta.availableFeatures.length > 0 && ` · ${meta.availableFeatures.length} OT features`}
          </Text>

          <Flex align="center" gap="3" wrap="wrap" className={styles.charControls}>
            <div className={styles.inlineSlider}>
              <Range label="Glyph size" min={16} max={64} step={2} value={glyphSize} unit=" px" onChange={setGlyphSize} />
            </div>
            <TextField.Root
              size="1"
              aria-label="Filter characters or blocks"
              placeholder="Search block, char, or U+0041"
              value={query}
              onInput={(event) => setQuery(event.currentTarget.value)}
              className={styles.charSearch}
            >
              <TextField.Slot><Search size={13} /></TextField.Slot>
            </TextField.Root>
          </Flex>
        </Flex>

        {summary.categories.length > 1 && (
          <div className={styles.categoryBar} role="tablist" aria-label="Character categories">
            <button
              type="button"
              role="tab"
              aria-selected={category === "All"}
              className={styles.categoryTab}
              onClick={() => setCategory("All")}
            >
              All
            </button>
            {summary.categories.map((cat) => (
              <button
                key={cat}
                type="button"
                role="tab"
                aria-selected={category === cat}
                className={styles.categoryTab}
                title={cat}
                onClick={() => setCategory(cat)}
              >
                {CATEGORY_LABELS[cat]}
              </button>
            ))}
          </div>
        )}
      </div>

      <div className={styles.charScroll}>
        {filtered.length === 0 ? (
          <Text size="2" color="gray" style={{ display: "block", padding: "32px" }}>
            No implemented blocks match your filter.
          </Text>
        ) : (
          <div className={styles.blockList}>
            {filtered.map((block) => {
              const isOpen = expanded[block.name] ?? query.trim().length > 0;
              const chars = blockChars(block);
              const limit = limits[block.name] ?? INITIAL_CELLS;
              const pct = Math.min(100, Math.round((block.codePoints.length / block.rangeSize) * 100));
              return (
                <section key={block.name} className={styles.blockSection}>
                  <button
                    type="button"
                    className={styles.blockRow}
                    aria-expanded={isOpen}
                    onClick={() => toggleBlock(block.name)}
                  >
                    <Flex align="center" justify="between" gap="3" style={{ width: "100%" }}>
                      <Flex align="center" gap="2" style={{ minWidth: 0 }}>
                        {isOpen ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
                        <Text size="2" weight="medium">{block.name}</Text>
                        <Text size="1" color="gray" className={styles.blockRange}>
                          {block.start.toString(16).toUpperCase().padStart(4, "0")}–{block.end.toString(16).toUpperCase().padStart(4, "0")}
                        </Text>
                      </Flex>
                      <Flex align="center" gap="3" flexShrink="0">
                        <div className={styles.coverage}>
                          <div className={styles.coverageBar} style={{ width: `${pct}%` }} />
                        </div>
                        <Text size="1" color="gray" className={styles.blockCount}>
                          {block.codePoints.length.toLocaleString()} / {block.rangeSize.toLocaleString()}
                        </Text>
                      </Flex>
                    </Flex>
                    {!isOpen && block.preview.length > 0 && (
                      <div className={styles.blockPreviewLine} style={fontStyle}>
                        {block.preview.map((cp) => String.fromCodePoint(cp)).join("  ")}
                      </div>
                    )}
                  </button>

                  {isOpen && (
                    <div className={styles.charGridWrap}>
                      <div
                        className={styles.charGrid}
                        style={{ gridTemplateColumns: `repeat(auto-fill, minmax(${cellMinWidth}px, 1fr))` }}
                      >
                        {chars.slice(0, limit).map((cp) => {
                          const ch = String.fromCodePoint(cp);
                          return (
                            <button
                              key={cp}
                              type="button"
                              className={styles.charCell}
                              data-selected={selected?.cp === cp}
                              style={{ height: cellHeight }}
                              title={`${formatCodePoint(cp)} — double-click to zoom`}
                              onClick={() => setSelected({ cp, block: block.name })}
                              onDblClick={() => onZoomChar(ch)}
                            >
                              <span
                                className={styles.charGlyph}
                                style={{ ...fontStyle, fontSize: glyphSize }}
                              >
                                {cp === 0x20 || cp === 0xa0 ? "␣" : ch}
                              </span>
                              <span className={styles.charCode}>
                                {cp.toString(16).toUpperCase().padStart(4, "0")}
                              </span>
                            </button>
                          );
                        })}
                      </div>
                      {chars.length > limit && (
                        <Button
                          size="1"
                          {...neutralButton}
                          onClick={() => setLimits((current) => ({ ...current, [block.name]: limit + 240 }))}
                        >
                          Show more ({(chars.length - limit).toLocaleString()} remaining)
                        </Button>
                      )}
                    </div>
                  )}
                </section>
              );
            })}
          </div>
        )}
      </div>

      {selected !== null && selectedChar !== null && (
        <div className={styles.charInspector}>
          <Flex align="center" gap="3">
            <span className={styles.inspectorGlyph} style={fontStyle}>{selectedChar}</span>
            <Flex direction="column">
              <Text size="2" weight="medium">{formatCodePoint(selected.cp)}</Text>
              <Text size="1" color="gray">{selected.block} · #{selected.cp}</Text>
            </Flex>
          </Flex>
          <Flex gap="2">
            <Button size="1" {...neutralButton} onClick={() => void copyChar(selectedChar)}>
              <Copy size={13} /> {copied ? "Copied" : "Copy"}
            </Button>
            <Button size="1" onClick={() => onZoomChar(selectedChar)}>
              <Maximize2 size={13} /> Inspect
            </Button>
          </Flex>
        </div>
      )}
    </div>
  );
}

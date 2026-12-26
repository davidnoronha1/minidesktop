import { useState } from "preact/hooks";
import { formatDuration } from "../../format";
import { type PreviewHeaderInfo, PreviewShell } from "./PreviewHeader";
import styles from "./preview.module.css";

interface Props {
  url: string;
  mime: string;
  header: PreviewHeaderInfo;
}

const fmtDuration = (sec: number) => formatDuration(sec, "");

export function VideoPreview({ url, mime, header }: Props) {
  const [loadedMeta, setLoadedMeta] = useState<{ url: string; items: string[] } | null>(null);
  const [errorUrl, setErrorUrl] = useState("");
  const metaExtra = loadedMeta?.url === url ? loadedMeta.items : [];
  const error = errorUrl === url ? `Could not play video inline (${mime || "unsupported codec"}).` : "";

  return (
    <PreviewShell header={header} metaExtra={metaExtra}>
      {error ? (
        <div class={styles.center}>
          <div>{error}</div>
          <div style={{ fontSize: 11 }}>Press Enter to open in your default video player.</div>
        </div>
      ) : (
        <div class={styles.videoWrap}>
          <video
            key={url}
            src={url}
            controls
            playsInline
            preload="metadata"
            onLoadedMetadata={(e) => {
              const v = e.currentTarget;
              const dims = v.videoWidth && v.videoHeight ? `${v.videoWidth}×${v.videoHeight}` : "";
              const dur = fmtDuration(v.duration);
              setLoadedMeta({ url, items: [dims, dur].filter(Boolean) });
            }}
            onError={() => setErrorUrl(url)}
          />
        </div>
      )}
    </PreviewShell>
  );
}

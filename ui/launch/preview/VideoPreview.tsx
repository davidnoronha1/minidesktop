import { useEffect, useState } from "preact/hooks";
import { formatDuration } from "../../format";
import styles from "./preview.module.css";

interface Props {
  url: string;
  mime: string;
}

const fmtDuration = (sec: number) => formatDuration(sec, "");

export function VideoPreview({ url, mime }: Props) {
  const [info, setInfo] = useState("");
  const [error, setError] = useState("");

  useEffect(() => {
    setInfo("");
    setError("");
  }, [url]);

  if (error) {
    return (
      <div class={styles.center}>
        <div>{error}</div>
        <div style={{ fontSize: 11 }}>Press Enter to open in your default video player.</div>
      </div>
    );
  }

  return (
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
          setInfo([dims, dur].filter(Boolean).join(" · "));
        }}
        onError={() => setError(`Could not play video inline (${mime || "unsupported codec"}).`)}
      />
      {info && <div class={styles.meta}>{info}</div>}
    </div>
  );
}

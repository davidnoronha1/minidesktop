// The popout under the bar, showing one panel at a time (see popout.ts for when and where).

import { useLayoutEffect, useRef } from "preact/hooks";
import { state } from "../../../bar/src/common";
import { contentHeight, leaving, panelEvents, placed, shown, widthOf } from "../../../bar/src/popout";
import { Audio } from "./Audio";
import { Battery } from "./Battery";
import { Bluetooth } from "./Bluetooth";
import { Brightness } from "./Brightness";
import { Cpu, Memory, Vram } from "./Stats";
import { Tailscale } from "./Tailscale";
import { TrayMenu } from "./TrayMenu";
import styles from "./Popout.module.css";

const panels: Record<string, any> = {
  bluetooth: Bluetooth,
  tailscale: Tailscale,
  audio: Audio,
  brightness: Brightness,
  battery: Battery,
  cpu: Cpu,
  memory: Memory,
  vram: Vram,
};

/** The panel called `name`, or null while its tray menu is still loading. */
function contentOf({ name, expanded }: { name: string; expanded?: boolean }) {
  const Shown = panels[name];
  if (Shown) return <Shown expanded={expanded} />;
  const item = state.tray.value?.find((i: any) => `tray:${i.id}` === name);
  return item?.menu ? <TrayMenu item={item.id} menu={item.menu} /> : null;
}

function Body({ width, children }: any) {
  const ref = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const el = ref.current!;
    const measure = () => (contentHeight.value = el.offsetHeight);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, []);
  return (
    <div ref={ref} class={styles.body} style={`width: ${width - 2}px`}>
      {children}
    </div>
  );
}

export function Popout() {
  // Until a tray menu has loaded, the panel before it stays.
  const drawn = useRef<any>(null);
  const open = shown.value;
  if (!open || contentOf(open)) drawn.current = open;
  const view = drawn.current;
  const content = view && contentOf(view);
  const width = content ? widthOf(view.name) : 0;
  useLayoutEffect(() => {
    if (content && (placed.peek()?.x !== view.x || placed.peek()?.w !== width)) placed.value = { x: view.x, w: width };
  });
  if (!content) return null;

  const motion = leaving.value ? styles.leaving : open!.slide ? styles.entering : "";
  const height = contentHeight.value;
  return (
    <div
      data-panel
      class={`${styles.panel} ${motion}`}
      {...panelEvents}
      style={`left: ${view.x}px; width: ${width}px; ${height ? `height: ${height + 2}px` : ""}`}
    >
      <Body key={view.name} width={width}>
        {content}
      </Body>
    </div>
  );
}

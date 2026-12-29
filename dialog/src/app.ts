import { batch, signal } from "@aerogel/ui/signals";

export const spec = signal<any>(null);
export const progress = signal<{ percent: number; text: string | null; done: boolean; steps: any[] }>(null);
/** Address of the picture for `--area-selection`. */
export const image = signal("");
/** Lines of terminal output. */
export const output = signal<string[]>([]);

/** Placed by index: new lines can arrive before the ones that come with the spec. */
function addOutput({ from, lines }: { from: number; lines: string[] }) {
  const all = output.value.slice();
  lines.forEach((line, i) => (all[from + i] = line));
  output.value = all;
}

let settled = false;

function clearPasswords() {
  for (const input of document.querySelectorAll<HTMLInputElement>("input[type=password]")) input.value = "";
}

async function finish(path: string, body: unknown) {
  if (settled) return;
  settled = true;
  clearPasswords();
  await (window as any).aerogel.call(path, body).catch(() => {});
  window.close();
}

export const accept = (values: string[] = []) => finish("dialog.submit", { values });
export const cancel = () => finish("dialog.cancel", {});

export async function connect() {
  const { aerogel } = window as any;
  window.addEventListener("pagehide", clearPasswords);
  aerogel.onMessage("progress", (value: any) => (progress.value = value));
  aerogel.onMessage("output", addOutput);
  await aerogel.ready;
  const reply = await aerogel.call("dialog.spec", {});
  document.title = reply.spec.title;
  if (reply.image) image.value = aerogel.fileUrl(reply.image);
  else window.resizeTo(reply.spec.width, reply.spec.height);
  batch(() => {
    progress.value = reply.progress;
    addOutput({ from: 0, lines: reply.output });
    spec.value = reply.spec;
  });
}

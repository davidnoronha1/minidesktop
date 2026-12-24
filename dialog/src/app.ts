// The page's state and its calls to md-dialog (see dialog.zig): GET /_md/spec says what to show,
// and the answer goes to /_md/submit or /_md/cancel. Progress arrives over the aerogel bridge.

import { batch, signal } from "@aerogel/ui/signals";

export const spec = signal<any>(null);
export const progress = signal<{ percent: number; text: string | null; done: boolean; steps: any[] }>(null);
/** Lines of terminal output. */
export const output = signal<string[]>([]);

/** Placed by index: new lines can arrive before the ones that come with the spec. */
function addOutput({ from, lines }: { from: number; lines: string[] }) {
  const all = output.value.slice();
  lines.forEach((line, i) => (all[from + i] = line));
  output.value = all;
}

const token = new URLSearchParams(location.search).get("k") || "";
let settled = false;

async function rpc(path: string, body?: unknown) {
  const res = await fetch(path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", "X-MD-Token": token },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error((await res.text().catch(() => "request failed")) || `HTTP ${res.status}`);
  return (res.headers.get("content-type") || "").includes("application/json") ? res.json() : null;
}

function clearPasswords() {
  for (const input of document.querySelectorAll<HTMLInputElement>("input[type=password]")) input.value = "";
}

async function finish(path: string, body: unknown) {
  if (settled) return;
  settled = true;
  clearPasswords();
  await rpc(path, body).catch(() => {});
  window.close();
}

export const accept = (values: string[] = []) => finish("/_md/submit", { values });
export const cancel = () => finish("/_md/cancel", {});

export async function connect() {
  const { aerogel } = window as any;
  window.addEventListener("pagehide", clearPasswords);
  aerogel.onMessage("progress", (value: any) => (progress.value = value));
  aerogel.onMessage("output", addOutput);
  await aerogel.ready;
  const reply = await rpc("/_md/spec");
  document.title = reply.spec.title;
  window.resizeTo(reply.spec.width, reply.spec.height);
  batch(() => {
    progress.value = reply.progress;
    addOutput({ from: 0, lines: reply.output });
    spec.value = reply.spec;
  });
}

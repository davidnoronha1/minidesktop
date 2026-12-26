import { signal } from "@preact/signals";

export interface ChatMessage {
  id: number;
  role: "user" | "assistant" | "error";
  text: string;
}

export const messages = signal<ChatMessage[]>([]);
export const busy = signal(false);
export const providerName = signal("cli");

let nextId = 1;
let pendingAssistantId: number | null = null;

function aerogel(): any {
  return (window as any).aerogel;
}

export async function startChat(): Promise<void> {
  const bridge = aerogel();
  await bridge.ready;

  bridge.onMessage("chat.delta", (data: { text?: string }) => {
    if (!data?.text) return;
    if (pendingAssistantId == null) {
      pendingAssistantId = nextId++;
      messages.value = [...messages.value, { id: pendingAssistantId, role: "assistant", text: data.text }];
    } else {
      const target = pendingAssistantId;
      messages.value = messages.value.map((m) => (m.id === target ? { ...m, text: m.text + data.text } : m));
    }
  });

  bridge.onMessage("chat.done", () => {
    pendingAssistantId = null;
    busy.value = false;
  });

  bridge.onMessage("chat.error", (data: { message?: string }) => {
    pendingAssistantId = null;
    busy.value = false;
    messages.value = [
      ...messages.value,
      { id: nextId++, role: "error", text: data?.message ?? "Request failed" },
    ];
  });

  try {
    const info = await bridge.call("chat.init", {});
    if (info?.model) providerName.value = info.model;
    else if (info?.provider) providerName.value = info.provider;
    if (info?.initialPrompt && info?.initialAnswer) {
      messages.value = [
        { id: nextId++, role: "user", text: info.initialPrompt },
        { id: nextId++, role: "assistant", text: info.initialAnswer },
      ];
    } else if (info?.initialPrompt) {
      await sendPrompt(info.initialPrompt);
    }
  } catch (err: any) {
    messages.value = [
      ...messages.value,
      { id: nextId++, role: "error", text: err?.message ?? String(err) },
    ];
  }
}

export async function sendPrompt(raw: string): Promise<void> {
  const prompt = raw.trim();
  if (!prompt || busy.value) return;
  busy.value = true;
  pendingAssistantId = null;
  messages.value = [...messages.value, { id: nextId++, role: "user", text: prompt }];
  try {
    await aerogel().call("chat.send", { prompt });
  } catch (err: any) {
    busy.value = false;
    messages.value = [
      ...messages.value,
      { id: nextId++, role: "error", text: err?.message ?? String(err) },
    ];
  }
}

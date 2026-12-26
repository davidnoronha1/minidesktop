import { signal } from "@aerogel/ui/signals";

/** Undefined before the first snapshot. Closing releases the underlying channel. */
export function follow<T = any>(name: string) {
  const value = signal<T | undefined>(undefined);
  const api = (globalThis as typeof globalThis & {
    aerogel?: { Channel: new (name: string) => BroadcastChannel };
  }).aerogel;
  const channel = api && new api.Channel(name);
  if (channel) channel.onmessage = (event: MessageEvent<T>) => (value.value = event.data);
  return Object.assign(value, { close: () => channel?.close() });
}

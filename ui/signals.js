// Signals for the shared components. Kept apart from index.js so that apps without live state
// don't have to serve them. Importing this also makes components re-render on signal reads.

export { signal, effect, batch } from "./vendor/signals.mjs";

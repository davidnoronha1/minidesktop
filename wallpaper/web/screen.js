const FALLBACK = { w: 1920, h: 1080 };

/** The "this screen" size: CSS screen size times devicePixelRatio, else 1080p. */
export function screenResolution() {
  const dpr = window.devicePixelRatio || 1;
  const w = Math.round((screen.width || 0) * dpr);
  const h = Math.round((screen.height || 0) * dpr);
  return w > 0 && h > 0 ? { w, h, assumed: false } : { ...FALLBACK, assumed: true };
}

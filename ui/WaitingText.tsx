import ShinyText from "./bits/ShinyText";

const palette = getComputedStyle(document.documentElement);
const color = (name: string) => palette.getPropertyValue("--md-" + name).trim();

/** A status line with light sweeping over it, for while there is nothing else to show. */
export const WaitingText = ({ children }: { children: string }) => (
  // It mixes the colours itself, so it needs their values and not var().
  <ShinyText text={children} color={color("muted")} shineColor={color("text")} />
);

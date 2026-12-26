import { createAppViteConfig } from "../vite.shared";

// Radix's variants for wider screens are most of its stylesheet; the bar has no use for them.
const withoutBreakpoints = {
  postcssPlugin: "without-breakpoints",
  AtRule: {
    media(rule: any) {
      if ((rule.source?.input.file ?? "").includes("/@radix-ui/themes/") && /min-width/.test(rule.params)) {
        rule.remove();
      }
    },
  },
};

export default createAppViteConfig({
  aerogelDev: { binary: "zig-out/bin/md-bar" },
  css: { postcss: { plugins: [withoutBreakpoints] } },
});

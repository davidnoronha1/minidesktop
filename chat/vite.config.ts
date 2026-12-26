import { createAppViteConfig } from "../vite.shared";

export default createAppViteConfig({
  aerogelDev: { binary: "zig-out/bin/md-chat" },
  inlineAssets: true,
  inlineDynamicImports: true,
});

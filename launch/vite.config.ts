import { createAppViteConfig } from "../vite.shared";

export default createAppViteConfig({
  aerogelDev: { binary: "zig-out/bin/md-launch" },
});

import { createAppViteConfig } from "../vite.shared";

export default createAppViteConfig({
  aerogelDev: {
    binary: "zig-out/bin/md-dialog",
    args: ["--info", "--title", "md-dialog", "--text", "Dev HMR preview"],
    proxyPaths: ["/_aerogel", "/_md"],
  },
});

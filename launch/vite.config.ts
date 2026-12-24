import preact from "@preact/preset-vite";
import { defineConfig } from "vite";
import { trimCss } from "./trimCss";

export default defineConfig({
  plugins: [preact(), trimCss()],
  resolve: {
    // @aerogel/ui has its own node_modules: without this there are two of each, and two theme contexts.
    dedupe: ["preact", "preact/hooks", "preact/compat", "preact/jsx-runtime", "react", "react-dom", "@radix-ui/themes", "@preact/signals", "lucide-preact"],
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    cssCodeSplit: false,
    rollupOptions: {
      output: {
        entryFileNames: "app.js",
        // Only the calculator: host.zig serves the files it knows by name.
        chunkFileNames: "chunk-math.js",
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "app.css" : "[name][extname]"),
      },
    },
  },
});

import preact from "@preact/preset-vite";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [preact()],
  resolve: {
    // @aerogel/ui has its own node_modules: without this there are two of each, and two theme contexts.
    dedupe: ["preact", "preact/hooks", "preact/compat", "preact/jsx-runtime", "react", "react-dom", "@radix-ui/themes", "@preact/signals", "lucide-preact"],
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    rollupOptions: {
      // Static pure-JS helpers & worker copied into dist/ by Makefile so unit_test.py and workers resolve them.
      external: [
        "/imageinfo.js",
        "/screen.js",
        "/layouts.js",
        "/tiff.js",
      ],
      output: {
        entryFileNames: "md-image-viewer.js",
        chunkFileNames: "assets/[name].js",
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "md-image-viewer.css" : "assets/[name][extname]"),
      },
    },
  },
});

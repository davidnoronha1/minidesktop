import preact from "@preact/preset-vite";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [preact()],
  resolve: {
    dedupe: ["preact", "preact/hooks", "preact/compat", "preact/jsx-runtime", "react", "react-dom"],
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    rollupOptions: {
      // Static pure-JS helpers & worker copied into dist/ by Makefile so unit_test.py and workers resolve them.
      external: [
        "/imageinfo.js",
        "/screen.js",
        "/swaybg-math.js",
        "/backends.js",
        "/tiff.js",
      ],
      output: {
        entryFileNames: "md-wallpaper.js",
        chunkFileNames: "assets/[name].js",
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "md-wallpaper.css" : "assets/[name][extname]"),
      },
    },
  },
});

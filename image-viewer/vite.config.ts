import { createAppViteConfig } from "../vite.shared";

export default createAppViteConfig({
  build: {
    outDir: "dist",
    emptyOutDir: true,
    rollupOptions: {
      // Static pure-JS helpers & worker copied into dist/ by Makefile so unit_test.py and workers resolve them.
      external: ["/imageinfo.js", "/screen.js", "/layouts.js", "/tiff.js"],
      output: {
        entryFileNames: "md-image-viewer.js",
        chunkFileNames: "assets/[name].js",
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "md-image-viewer.css" : "assets/[name][extname]"),
      },
    },
  },
});

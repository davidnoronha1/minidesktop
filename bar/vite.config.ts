import { fileURLToPath, URL } from "node:url";
import preact from "@preact/preset-vite";
import { defineConfig } from "vite";

const uiSrc = fileURLToPath(new URL("../ui/src", import.meta.url));

export default defineConfig({
  plugins: [preact()],
  publicDir: "src/ui/fonts",
  resolve: {
    alias: {
      "@md/ui": uiSrc,
    },
    dedupe: ["preact", "preact/hooks", "preact/compat", "preact/jsx-runtime", "react", "react-dom"],
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    cssCodeSplit: false,
    rollupOptions: {
      output: {
        entryFileNames: "app.js",
        chunkFileNames: "chunk-[name].js",
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "app.css" : "[name][extname]"),
      },
    },
  },
});

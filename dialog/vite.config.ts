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

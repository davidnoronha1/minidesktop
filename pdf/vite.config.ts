import preact from "@preact/preset-vite";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [preact()],
  resolve: {
    dedupe: ["preact", "preact/hooks", "preact/compat", "preact/jsx-runtime", "react", "react-dom"],
  },
  build: {
    outDir: "dist-ui",
    emptyOutDir: true,
    cssCodeSplit: false,
    lib: {
      entry: "src/main.tsx",
      formats: ["es"],
      fileName: () => "md-pdf.js",
    },
    rollupOptions: {
      external: ["./build/pdf.mjs"],
      output: {
        assetFileNames: (info) => (info.name?.endsWith(".css") ? "md-pdf.css" : "assets/[name][extname]"),
      },
    },
  },
});

import { createAppViteConfig } from "../vite.shared";

export default createAppViteConfig({
  build: {
    outDir: "dist-ui",
    emptyOutDir: true,
    cssCodeSplit: false,
    rollupOptions: {
      input: "src/main.tsx",
      external: ["/build/pdf.mjs"],
      output: {
        entryFileNames: "md-pdf.js",
        assetFileNames: "md-pdf[extname]",
      },
    },
  },
});

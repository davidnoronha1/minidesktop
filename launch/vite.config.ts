import { cpSync, existsSync, mkdirSync } from "node:fs";
import { resolve } from "node:path";
import { type Plugin } from "vite";
import { createAppViteConfig } from "../vite.shared";
import { trimCss } from "./trimCss";

/** Copies vendored pdf.js runtime files into dist/pdfjs/ without bundling them into app.js. */
function copyPdfJs(): Plugin {
  const vendorDir = resolve(__dirname, "../pdf/vendor/pdfjs");
  return {
    name: "copy-pdfjs",
    writeBundle(options) {
      const outDir = resolve(options.dir ?? "dist", "pdfjs");
      mkdirSync(outDir, { recursive: true });
      for (const file of ["build/pdf.mjs", "build/pdf.worker.mjs"]) {
        const src = resolve(vendorDir, file);
        if (existsSync(src)) cpSync(src, resolve(outDir, file.split("/").pop()!));
      }
      const fonts = resolve(vendorDir, "web/standard_fonts");
      if (existsSync(fonts)) cpSync(fonts, resolve(outDir, "standard_fonts"), { recursive: true });
    },
  };
}

export default createAppViteConfig({
  aerogelDev: { binary: "zig-out/bin/md-launch" },
  plugins: [trimCss(), copyPdfJs()],
  build: {
    outDir: "dist",
    emptyOutDir: true,
    cssCodeSplit: true,
    assetsInlineLimit: 100_000_000,
    rollupOptions: {
      output: {
        entryFileNames: "app.js",
        chunkFileNames: "chunk-[name]-[hash].js",
        assetFileNames: "[name]-[hash][extname]",
      },
    },
  },
});

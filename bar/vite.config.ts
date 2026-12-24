import preact from "@preact/preset-vite";
import { defineConfig } from "vite";

// Radix's variants for wider screens are most of its stylesheet. The bar has no use for them, and
// without them its page takes less memory.
const withoutBreakpoints = {
  postcssPlugin: "without-breakpoints",
  AtRule: {
    media(rule: any) {
      const file = rule.source?.input.file ?? "";
      if (file.includes("/@radix-ui/themes/") && /min-width/.test(rule.params)) rule.remove();
    },
  },
};

export default defineConfig({
  plugins: [preact()],
  css: { postcss: { plugins: [withoutBreakpoints] } },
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

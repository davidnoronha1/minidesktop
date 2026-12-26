import preact from "@preact/preset-vite";
import { defineConfig, type BuildEnvironmentOptions, type PluginOption, type UserConfig } from "vite";
import { aerogelDev, type AerogelDevOptions } from "./ui/viteAerogel";

// @aerogel/ui has its own node_modules: without this there are two of each, and two theme contexts.
const DEDUPE = [
  "preact",
  "preact/hooks",
  "preact/compat",
  "preact/jsx-runtime",
  "react",
  "react-dom",
  "@radix-ui/themes",
  "@preact/signals",
  "lucide-preact",
];

export interface AppViteOptions {
  plugins?: PluginOption[];
  aerogelDev?: AerogelDevOptions;
  css?: UserConfig["css"];
  build?: BuildEnvironmentOptions;
  entryPrefix?: string;
  outDir?: string;
  cssCodeSplit?: boolean;
  inlineAssets?: boolean;
  inlineDynamicImports?: boolean;
}

export function createAppViteConfig(opts: AppViteOptions = {}) {
  const prefix = opts.entryPrefix ?? "app";
  return defineConfig({
    plugins: [preact(), ...(opts.aerogelDev ? [aerogelDev(opts.aerogelDev)] : []), ...(opts.plugins ?? [])],
    ...(opts.css ? { css: opts.css } : {}),
    resolve: { dedupe: DEDUPE },
    build: opts.build ?? {
      outDir: opts.outDir ?? "dist",
      emptyOutDir: true,
      cssCodeSplit: opts.cssCodeSplit ?? false,
      ...(opts.inlineAssets ? { assetsInlineLimit: 100_000_000 } : {}),
      rollupOptions: {
        output: {
          ...(opts.inlineDynamicImports ? { inlineDynamicImports: true } : {}),
          entryFileNames: `${prefix}.js`,
          chunkFileNames: "chunk-[name].js",
          assetFileNames: (info) => (info.name?.endsWith(".css") ? `${prefix}.css` : "[name][extname]"),
        },
      },
    },
  });
}

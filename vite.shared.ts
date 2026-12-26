import preact from "@preact/preset-vite";
import { defineConfig, type PluginOption, type UserConfig } from "vite";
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
}

// Dev server config. Production builds run through build.ts with Bun.
export function createAppViteConfig(opts: AppViteOptions = {}) {
  return defineConfig({
    plugins: [preact(), ...(opts.aerogelDev ? [aerogelDev(opts.aerogelDev)] : []), ...(opts.plugins ?? [])],
    ...(opts.css ? { css: opts.css } : {}),
    resolve: { dedupe: DEDUPE },
  });
}

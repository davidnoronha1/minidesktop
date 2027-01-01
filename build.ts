// Builds each app's frontend into dist/ with Bun's bundler. Run from an app directory
// (`bun run build`) or pass the app name: `bun build.ts bar`.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { basename, dirname, extname, join, relative, resolve, sep } from "node:path";
import postcss, { type Rule } from "postcss";
import { trimCss } from "./launch/trimCss";

const ROOT = import.meta.dir;

const MIME: Record<string, string> = {
  ".gif": "image/gif",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".svg": "image/svg+xml",
  ".webp": "image/webp",
  ".woff2": "font/woff2",
  ".woff": "font/woff",
  ".ttf": "font/ttf",
  ".otf": "font/otf",
};

// Same packages as the dev server's resolve.dedupe. @aerogel/ui has its own node_modules;
// without this, UI code and aerogel code can pull two copies of Preact or Radix Themes.
const DEDUPE = /^(?:preact|react|react-dom|@radix-ui\/themes|@preact\/signals|lucide-preact)(?:\/|$)/;

// The react/react-dom packages are alias wrappers around preact/compat. Resolve straight to
// Preact: Bun mis-compiles the wrapper's `export *` re-export.
const REACT_COMPAT: Record<string, string> = {
  react: "preact/compat",
  "react-dom": "preact/compat",
  "react-dom/client": "preact/compat/client",
  "react/jsx-runtime": "preact/jsx-runtime",
  "react/jsx-dev-runtime": "preact/jsx-dev-runtime",
};

interface AppBuild {
  entry?: string;
  outDir?: string;
  splitting?: boolean;
  external?: string[];
  naming?: { entry?: string; chunk?: string; asset?: string };
  externalKatexFonts?: boolean;
  post?: "bar" | "launch";
  copyPublic?: boolean;
}

const APPS: Record<string, AppBuild> = {
  bar: {
    naming: { entry: "[name].[ext]", chunk: "app.[ext]" },
    post: "bar",
  },
  chat: {
    naming: { entry: "[name].[ext]", chunk: "app.[ext]" },
  },
  dialog: {
    naming: { entry: "[name].[ext]", chunk: "app.[ext]" },
  },
  launch: {
    splitting: true,
    external: ["/pdfjs/pdf.mjs"],
    naming: { entry: "[name].[ext]", chunk: "chunk-[name]-[hash].[ext]" },
    externalKatexFonts: true,
    post: "launch",
  },
  pdf: {
    entry: "./src/main.tsx",
    outDir: "dist-ui",
    external: ["/build/pdf.mjs"],
    naming: { entry: "md-pdf.[ext]" },
  },
  "image-viewer": {
    external: ["/imageinfo.js", "/screen.js", "/layouts.js", "/tiff.js"],
    naming: { entry: "[name].[ext]", chunk: "md-image-viewer.[ext]" },
    copyPublic: true,
  },
  font: {
    splitting: true,
    naming: {
      entry: "[name].[ext]",
      chunk: "assets/[name]-[hash].[ext]",
      asset: "assets/[name]-[hash].[ext]",
    },
    copyPublic: true,
  },
  record: {
    naming: {
      entry: "[name].[ext]",
      chunk: "assets/[name]-[hash].[ext]",
      asset: "assets/[name]-[hash].[ext]",
    },
    copyPublic: true,
  },
  "wallpaper/window": {
    naming: {
      entry: "[name].[ext]",
      chunk: "assets/[name]-[hash].[ext]",
      asset: "assets/[name]-[hash].[ext]",
    },
    copyPublic: true,
  },
  "aerogel/ui": {
    naming: {
      entry: "[name].[ext]",
      chunk: "assets/[name]-[hash].[ext]",
      asset: "assets/[name]-[hash].[ext]",
    },
  },
};

function stripMinWidthMedia(source: string): string {
  const root = postcss.parse(source);
  root.walkAtRules("media", (at) => {
    if (/(^|[(\s])min-width\s*:|width\s*>=/.test(at.params)) at.remove();
  });
  return root.toString();
}

const app = process.argv[2] ?? relative(ROOT, process.cwd()).split(sep).join("/");
const cfg = APPS[app];
if (!cfg) throw new Error(`No build config for ${app}`);
const appDir = resolve(ROOT, app);
const outDir = resolve(appDir, cfg.outDir ?? "dist");

process.chdir(appDir);
rmSync(outDir, { recursive: true, force: true });

const started = performance.now();
const result = await Bun.build({
  entrypoints: [resolve(appDir, cfg.entry ?? "./index.html")],
  outdir: outDir,
  target: "browser",
  minify: true,
  publicPath: "/",
  splitting: cfg.splitting ?? false,
  external: cfg.external ?? [],
  naming: cfg.naming,
  plugins: [
    {
      name: "dedupe",
      setup(build) {
        build.onResolve({ filter: DEDUPE }, (args) => {
          try {
            return { path: Bun.resolveSync(REACT_COMPAT[args.path] ?? args.path, ROOT) };
          } catch {
            return undefined;
          }
        });
      },
    },
    {
      // Vite's `?inline` imports (the bar's GIFs) become data URLs too.
      name: "inline-assets",
      setup(build) {
        build.onResolve({ filter: /\?inline$/ }, (args) => {
          if (args.kind === "url-token" || args.importer.endsWith(".css")) return undefined;
          const spec = args.path.slice(0, -"?inline".length);
          let file: string;
          if (spec.startsWith(".")) file = resolve(dirname(args.importer), spec);
          else if (spec.startsWith("/")) file = resolve(appDir, "." + spec);
          else file = Bun.resolveSync(spec, appDir);
          return { path: file, namespace: "inline-asset" };
        });
        build.onLoad({ filter: /.*/, namespace: "inline-asset" }, (args) => {
          const data = readFileSync(args.path);
          const mime = MIME[extname(args.path)] ?? "application/octet-stream";
          return {
            contents: `export default "data:${mime};base64,${data.toString("base64")}";`,
            loader: "js",
          };
        });
      },
    },
    {
      name: "url-assets",
      setup(build) {
        build.onResolve({ filter: /\.(svg|png|gif|jpe?g|webp|woff2?|ttf|otf|json)$/i }, (args) => {
          if (args.kind !== "url-token") return undefined;
          // Absolute links in index.html (icon.svg, manifest.json) are public files, not imports.
          if (args.importer.endsWith(".html") && !existsSync(args.path)) {
            return { path: "/" + relative(appDir, args.path).split(sep).join("/"), external: true };
          }
          // Bun inlines CSS assets under 128 KB. Keep KaTeX's ~60 fonts as files so launch's
          // merged stylesheet stays small and fonts load only when a preview shows math.
          if (cfg.externalKatexFonts && args.importer.includes("/katex/dist/")) {
            const file = resolve(dirname(args.importer), args.path);
            if (/\/katex\/dist\/fonts\//.test(file)) {
              return { path: "/fonts/" + basename(file), external: true };
            }
          }
          return undefined;
        });
      },
    },
  ],
});

if (!result.success) {
  for (const log of result.logs) if (log.level === "error") console.error(log.message);
  process.exit(1);
}

let script = "";
if (result.outputs.some((o) => o.path.endsWith(".html"))) {
  const htmlPath = result.outputs.find((o) => o.path.endsWith(".html"))!.path;
  const html = readFileSync(htmlPath, "utf8");
  // Bun folds CSS from lazy chunks into the entry stylesheet and leaves the per-chunk
  // copies unreferenced. Keep only the stylesheets the HTML links.
  const referenced = new Set([...html.matchAll(/href="\/([^"]+\.css)"/g)].map((m) => m[1]));
  for (const o of result.outputs) {
    if (!o.path.endsWith(".css")) continue;
    const name = relative(outDir, o.path).split(sep).join("/");
    if (!referenced.has(name)) rmSync(o.path);
  }
  for (const src of [...html.matchAll(/src="\/([^"]+\.js)"/g)].map((m) => m[1])) {
    const file = join(outDir, src);
    if (existsSync(file)) script += readFileSync(file, "utf8") + "\n";
  }
}

if (cfg.post === "bar") {
  for (const file of readdirSync(outDir)) {
    if (!file.endsWith(".css")) continue;
    const path = join(outDir, file);
    writeFileSync(path, stripMinWidthMedia(readFileSync(path, "utf8")));
  }
}

if (cfg.post === "launch") {
  for (const file of readdirSync(outDir)) {
    if (!file.endsWith(".css")) continue;
    const path = join(outDir, file);
    writeFileSync(path, trimCss(readFileSync(path, "utf8"), script));
  }
  const vendor = resolve(ROOT, "pdf/vendor/pdfjs");
  const pdfjsDir = resolve(outDir, "pdfjs");
  mkdirSync(pdfjsDir, { recursive: true });
  cpSync(resolve(vendor, "build/pdf.mjs"), resolve(pdfjsDir, "pdf.mjs"));
  cpSync(resolve(vendor, "build/pdf.worker.mjs"), resolve(pdfjsDir, "pdf.worker.mjs"));
  for (const dir of ["standard_fonts", "cmaps", "iccs", "wasm"]) {
    // The preview draws pages without running their scripts, so it leaves out the script engine.
    cpSync(resolve(vendor, "web", dir), resolve(pdfjsDir, dir), { recursive: true, filter: (path) => !path.includes("quickjs") });
  }
  cpSync(resolve(ROOT, "node_modules/katex/dist/fonts"), resolve(outDir, "fonts"), { recursive: true });
}

if (cfg.copyPublic) {
  const publicDir = resolve(appDir, "public");
  if (existsSync(publicDir)) cpSync(publicDir, outDir, { recursive: true });
}

console.log(`${app}: built in ${Math.round(performance.now() - started)}ms`);

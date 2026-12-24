# Unified UI Plan: `aerogel` + `minidesktop`

> Status: Done, with one change: the package is `@aerogel/ui` in `aerogel/ui`, so that aerogel depends on nothing outside itself, and each component has its own CSS module. Paths below predate that.
> Scope: Unify all web-based UIs across `aerogel` (`diskspace`, `gsnode`) and `minidesktop` (`bar`, `dialog`, `pdf`, `wallpaper`) onto **one Preact + JSX/TSX component package and one design-token stylesheet**, retiring the temporary zero-build `htm` setup.

---

## 1. Goals & Non-Goals

### Goals
- **One UI runtime and component library** across the suite: Preact + TypeScript/JSX + shared CSS custom properties.
- **Stop hand-rolling fragile primitives** (click-outside, `Escape` handling, focus trapping, roving tabindex, ARIA roles) in every app.
- **One coherent visual language** (`tokens.css` supporting dark + light themes) instead of three drifted dark palettes.
- **Clean dependency direction** so standalone checkouts of `diskspace` and `gsnode` still build without reaching up into `minidesktop/`.
- **Preserve per-tool install/uninstall independence** (`VISION.md` principle 2): each tool still compiles its own self-contained output bundle or embedded assets.

### Non-Goals
- **Rewriting domain-specific heavy widgets** into generic library components (`Treemap.tsx`, `@xyflow/react` graph canvas, `pdf.js` viewer, TIFF/zoom-pan canvas).
- **Forcing non-web tools into this package** (`md-archive`, `md-layer-proxy`, and `md-dialog`'s GTK3 backend).
- **Turning `aerogel` runtime itself into a Preact-only runtime.** `aerogel/demos/*` stay minimal/framework-agnostic to demonstrate the runtime.
- **Runtime-sharing a single JS bundle across installed apps** (each PWA/tool stays offline-capable and independently versioned).

---

## 2. Current State (Baseline)

| Project | Stack (verified on disk) | Build | Shared UI today | Hard constraints / dominant widget |
|---|---|---|---|---|
| `minidesktop/ui` | Preact 11.3.0 + `htm` + Signals 2.12.0 | Zero-build vendored `.mjs` (~36 KB) | Source of `Button`, `TitleBar`, `Modal`, `Toast`, `Select`, `useEvent`, `ui.css` | Currently at top of repo graph; only `minidesktop/` apps can see it |
| `minidesktop/bar` | Preact + `htm` + Signals | Embedded via `bar/build.zig` (8 files) | `index.js`, `signals.js` (embeds `/ui/ui.css` in `bar/src/main.zig`, unused in `bar.html`) | `md-layer-proxy` color-keys `--clear: #010302` and `--surface: #1d1e2f`; no opacity/fade animations |
| `minidesktop/dialog` | Preact + `htm` (or GTK3) | Embedded via `dialog/build.zig` (5 files) | `Button`, `TitleBar`, `ui.css` | Dual GTK3/web frontend; tiny binary |
| `minidesktop/pdf` | Preact + `htm` | `scripts/build_dist.sh` copies `../ui` | `Button`, `Modal`, `TitleBar`, `Toast`, `ui.css` | Wraps vendored `pdf.js`; strict CSP (`index.html` patched at build time) |
| `minidesktop/wallpaper` | Preact + `htm` | `Makefile` copies `../ui` | `Button`, `Select`, `TitleBar`, `useEvent`, `ui.css` | Image/TIFF worker rendering, zoom/pan, wallpaper math |
| `aerogel/diskspace` | React 19.2.3 + TS *(migrating to Preact)* | Vite 7 + `bun` | None (`1,258`-line `App.css`) | Separate git submodule; `1,053`-line `Treemap.tsx` |
| `aerogel/gsnode` | React 19.2.3 + TS | Vite 7 + `bun` | None (`856`-line `App.css`) | Separate git submodule; depends on `@xyflow/react` |
| `aerogel/demos/*` | Vanilla HTML / TS | None / `tsc` | None | Runtime demos (keep framework-agnostic) |

### Key duplication spotted
- **Three dark palettes:** Tokyo Night-ish (`minidesktop/ui/ui.css`: `#14151c` / `#1e1f2a` / `#7aa2f7`), Catppuccin Mocha (`bar`: `#1d1e2f` / `#313244` / `#89b4fa`), Zinc (`diskspace`, `gsnode`, `install_demo`: `#09090b` / `#121215` / `#18181b` / `#27272a`).
- **Modals/dialogs:** `Modal` (`ui/index.js`), `.converter-dialog` (`gsnode/src/editor/Editor.tsx`), `.confirm-bar` (`dialog/src/ui/dialog.js`).
- **Popovers/listboxes:** `ColorSchemeSelector.tsx` and `SearchBar.tsx` in `diskspace` each re-implement click-outside + `Escape` manually (without focus trap or full keyboard navigation in `ColorSchemeSelector`).
- **Start / recent-files screen:** `EntryView.tsx` (`diskspace`), `StartView.js` (`wallpaper`), `OpenScreen` (`md-pdf`).
- **Collapsible tree sidebars:** `diskspace/src/components/Sidebar.tsx` (469 lines) and `gsnode/src/components/Sidebar.tsx` (236 lines).
- **Basic controls & feedback:** `.ui-btn` vs `.toolbar__new-scan` vs `.toolbar__btn`; `.progress-track` (`dialog`) vs `ScanStatusBar.tsx` (`diskspace`); separate `<input>`/`<select>` styling across apps.
- **Minor dead weight:** `bar/build.zig` embeds `ui_css` even though `bar/src/ui/bar.html` never links `/ui/ui.css`; `aerogel/package.json` still lists an unused `rete-history-plugin` dependency.

---

## 3. Target Architecture & Repo Placement

### Current dependency direction (inverted for UI sharing)
```text
minidesktop/  (owns ui/)
  └── aerogel/  (submodule)
        ├── diskspace/  (submodule)
        └── gsnode/     (submodule)
```

### Target dependency direction
Put the shared UI package **below** both projects:

- **Option A (recommended): Dedicated small repo/submodule (e.g. `aerogel-ui` / `md-ui`), or workspace package.**
  - Cleanly versioned and consumed identically by `minidesktop/*`, `diskspace`, and `gsnode`.
  - No standalone app has to reach out of its repo boundary.
- **Option B: Live inside `aerogel/ui/`** (if you don't want another repo).
  - Already below `minidesktop`, though `diskspace`/`gsnode` are separate repos mounted inside `aerogel/`, so standalone builds still need a relative path or package ref.

### Proposed package layout
```text
ui/
├── package.json          # peerDependencies: preact (and optional @preact/signals)
├── tsconfig.json
└── src/
    ├── index.ts          # public component exports
    ├── signals.ts        # optional re-export (keeps apps without live state lean)
    ├── tokens.css        # single source of truth for palette, spacing, radii, typography
    ├── base.css          # minimal reset / focus-visible defaults (opt-in)
    ├── primitives/       # headless-backed interactive components
    │   ├── Button.tsx
    │   ├── IconButton.tsx
    │   ├── Toggle.tsx
    │   ├── Input.tsx
    │   ├── Select.tsx
    │   ├── Dialog.tsx
    │   ├── Popover.tsx
    │   ├── Listbox.tsx
    │   ├── CommandPalette.tsx
    │   ├── Toast.tsx
    │   ├── ProgressBar.tsx
    │   └── TreeView.tsx
    └── layout/           # desktop-app chrome patterns
        ├── TitleBar.tsx
        ├── Toolbar.tsx
        └── StartCard.tsx
```

> **Rule:** `preact`, `preact/hooks`, and `@preact/signals` are **`peerDependencies`**, never bundled twice. Every app configures Vite/bundler dedupe so exactly one Preact runtime instance exists per bundle (prevents broken hooks/context).

---

## 4. Phase 0: Decisions & Compatibility Spike (Before Writing Shared Code)

Do these quick checks first so we don't paint ourselves into a corner:

1. **Pin Preact major version (10.x vs 11.x).**
   - `minidesktop/ui` currently vendors **Preact 11.3.0**, while most ecosystem libraries (`preact/compat`, Base UI, Radix UI, `@xyflow/react`) are battle-tested on **Preact 10.x**.
   - Decision criterion: test the chosen primitive library + `@xyflow/react` on Preact 11 first. If any breakage appears, standardize everything on **Preact 10.x**.
2. **Choose the headless primitive layer.**
   - **Candidate A: Base UI or Radix UI via `preact/compat`** — mature ARIA, focus trapping, portals, keyboard navigation. Verify portal rendering, refs, and `Escape`/outside-click behavior under the chosen Preact version.
   - **Candidate B: Zag.js** — framework-agnostic state machines with first-class adapters for Preact **and** React. Slightly more wiring once inside our `ui/` package, but zero `preact/compat` risk and works natively if `gsnode` stays on React 19.
   - Do **not** adopt a heavy styled kit (MUI, Ant, etc.); our apps are small, custom-chromed desktop tools.
3. **Check `gsnode` (`@xyflow/react`) under `preact/compat`.**
   - Pass criteria: drag/drop nodes, connect/delete edges, pan/zoom, `MiniMap`, `Controls`, and node property inputs work with zero console warnings.
   - Fallback if it fails: `gsnode` remains on React 19 and consumes `tokens.css` (plus Zag-based or CSS-only primitives) until `@xyflow/react` works cleanly.
4. **Pick the build tool (`vite` vs `bun build`).**
   - `diskspace` and `gsnode` already use **Vite 7 + `bun`**. Using Vite across `minidesktop` web UIs keeps config uniform (`@preact/preset-vite` + CSS bundling + single-file/deterministic output for Zig `@embedFile` and PWA service worker caching).
5. **Confirm the canonical theme palette.**
   - Reconcile **Zinc** (`#09090b` / `#121215` / `#18181b` / `#27272a`) vs **Tokyo Night** (`#14151c` / `#1e1f2a` / `#7aa2f7`) for dark mode, plus keep light mode in `tokens.css`.
   - Keep `bar`'s two `md-layer-proxy` key colors (`--clear: #010302`, `--surface: #1d1e2f`) as explicit overrides in `bar`.

---

## 5. Build & Embedding Strategy per App

Switching from zero-build to Vite actually **simplifies** the Zig side:

- **`bar/` & `dialog/` (Zig `@embedFile`):**
  - Currently `bar/build.zig` embeds 8 separate files and `dialog/build.zig` embeds 5.
  - After migration, Vite outputs a deterministic single bundle (e.g., `dist/app.js` + `dist/app.css` with hashing disabled for embedded builds, plus `index.html`).
  - Zig embeds only 3 files (`index.html`, `app.js`, `app.css`) instead of 5–8.
  - Keep `bar/src/ui/fonts/` served as static embedded assets (or let Vite copy them).
  - Keep `dialog`'s GTK3 backend completely untouched.
- **`pdf/` (PWA + vendored `pdf.js`):**
  - Build `pdf`'s Preact overlay (`md-pdf.tsx` + shared UI) into `dist/md-pdf.js` + `dist/md-pdf.css` before `scripts/build_dist.sh` copies `vendor/pdfjs/` and generates the offline service worker cache manifest.
  - Keep `build_dist.sh`'s CSP check intact (`style-src 'self' 'unsafe-inline'` is already allowed; ensure Vite outputs external `.js` with no inline script blocks or `eval`).
- **`wallpaper/` (PWA):**
  - Vite builds `src/` (TSX + shared UI) into `dist/`, preserving `tiff-worker.js`, `manifest.json`, `icon.svg`, and generated `sw.js` precache manifest.
- **`diskspace/` & `gsnode/` (Vite apps):**
  - Import components and `tokens.css` directly from the shared UI package.
  - Dedupe `preact` / `react` in `vite.config.ts`.

---

## 6. Component Consolidation Map

| Shared Component | Replaces | Notes |
|---|---|---|
| `tokens.css` | Palette blocks in `ui/ui.css`, `diskspace/src/index.css` & `App.css`, `gsnode/src/index.css` & `App.css`, `bar` (except proxy key colors) | Dark + light via `prefers-color-scheme` and optional `data-theme` attribute |
| `Button`, `IconButton` | `.ui-btn*`, `.toolbar__new-scan`, `.toolbar__btn`, `dialog` buttons | Variants: `default`, `primary`, `ghost`, `danger`, `icon` |
| `TitleBar`, `Toolbar` | `ui/index.js` `TitleBar`, `diskspace` `.toolbar`, `gsnode` `.toolbar` | Preserve `app-region: drag` and `window-controls-overlay` handling from current `ui.css` |
| `Dialog` / `Modal` | `ui/index.js` `Modal`, `gsnode` `.converter-dialog`, `dialog` `.confirm-bar` | Headless-backed: focus trap, `Escape`, backdrop click, return focus |
| `Select`, `Popover`, `Listbox` | `ui/index.js` `Select`, `diskspace` `ColorSchemeSelector.tsx` | Full keyboard navigation, `aria-selected`, portal positioning |
| `CommandPalette` | `diskspace` `SearchBar.tsx` | Reusable `Ctrl/Cmd+K` or `Ctrl/Cmd+F` filtered popup |
| `Toast` | `ui/index.js` `Toast` | Stacked/accessible `role="status"` notifications |
| `ProgressBar` | `dialog` `.progress-track`, `diskspace` `ScanStatusBar.tsx` | Determinate + indeterminate/pulsate modes |
| `TreeView` | `diskspace` `Sidebar.tsx` tree, `gsnode` `Sidebar.tsx` tree | Generic expandable tree with keyboard support; apps pass node renderer |
| `StartCard` | `diskspace` `EntryView.tsx`, `wallpaper` `StartView.js`, `pdf` `OpenScreen` | Title, subtitle, primary/secondary actions, optional drop zone & recents list |
| `Toggle` / `Input` | Checkboxes/inputs in `wallpaper`, `dialog`, `diskspace`, `gsnode` | Consistent focus ring using `--accent-soft` |

### Explicitly kept app-specific
- `bar`: `md-layer-proxy` key colors (`--clear`, `--surface`), no-fade slide clip-path animations, Siji glyphs, volume curve widget, live stats sparkline.
- `diskspace`: `Treemap.tsx`, `useTreemapLayout.ts`, `useScan.ts`, color scheme swatch math.
- `gsnode`: `@xyflow/react` `Editor.tsx`, `GStreamerFlowNode.tsx`, pipeline ANSI log terminal.
- `pdf`: `pdf.js` range transport, File System Access persistence, annotation dirty-tracking.
- `wallpaper`: `TiffImage.js` / `tiff-worker.js`, `useZoomPan.js`, `WallpaperView.js` backend math.

---

## 7. Phased Rollout

### Phase 1 — Stand up the shared UI package & tokens
- Create the shared package at the agreed location (Option A or B above).
- Author `tokens.css`, `base.css`, and the core primitives (`Button`, `IconButton`, `TitleBar`, `Toolbar`, `Dialog`, `Popover`, `Select`, `Toast`, `ProgressBar`).
- Add a tiny local preview/sandbox page (e.g. `pnpm/bun dev` inside `ui/`) showcasing every component in dark & light themes.
- **Cleanups bundled in:** remove unused `rete-history-plugin` from `aerogel/package.json`; remove unused `ui_css` embed from `bar/build.zig` & `bar/src/main.zig`.
- **Exit check:** `ui/` type-checks and builds cleanly; every primitive handles keyboard nav + `Escape` + focus cleanly in the preview page.

### Phase 2 — Migrate `aerogel/diskspace` (pilot app)
- Finish migrating `diskspace` from React 19 to Preact (update `package.json`, `vite.config.ts`, `tsconfig.app.json`, `src/main.tsx`).
- Replace `EntryView`, toolbar buttons, `ColorSchemeSelector`, `SearchBar`, `ScanStatusBar`, and tree rendering in `Sidebar` with shared components.
- Replace hardcoded Zinc values in `App.css` with `tokens.css` variables.
- **Exit check:** `bun run build` and `bun run lint` pass; scanning, treemap drill-down, search (`Ctrl+F`), color picker keyboard nav, and sidebar work unchanged.

### Phase 3 — Migrate `minidesktop/wallpaper` & `minidesktop/pdf` (PWAs)
- Add Vite build configs producing `dist/` compatible with existing `sw.js` offline caching and `aerogel install-pwa`.
- Convert `.js` + `htm` components to `.tsx` importing the shared UI package.
- Replace `StartView.js` (`wallpaper`) and `OpenScreen` (`pdf`) with `StartCard`.
- Verify `pdf`'s strict CSP and service-worker precache manifest via existing `make test` (`scripts/md_pdf_e2e.py`) and `wallpaper`'s `make test` / `make e2e`.
- **Exit check:** both apps install and run offline cleanly with all existing E2E tests passing.

### Phase 4 — Migrate `minidesktop/dialog` & `minidesktop/bar` (Zig-embedded)
- Add Vite build producing deterministic single `app.js` + `app.css` assets.
- Simplify `addSharedUi()` in `dialog/build.zig` and `bar/build.zig` to embed the built output instead of raw `../ui/vendor/*` files.
- Convert `dialog/src/ui/dialog.js` to TSX using `TitleBar`, `Button`, `Input`, `Select`, `ProgressBar`, `Dialog`. Keep GTK3 frontend unchanged.
- Convert `bar/src/ui/*.js` to TSX using `@preact/signals` and shared tokens **without** altering `--clear`, `--surface`, or the no-fade slide transitions.
- **Exit check:** `dialog/tests/integration.sh` passes; `md-bar` renders transparently under `md-layer-proxy` with working popouts, tray menus, and live stats.

### Phase 5 — Align `aerogel/gsnode` & retire old `minidesktop/ui`
- If Phase 0 confirmed `@xyflow/react` works with `preact/compat`: migrate `gsnode` to Preact + shared UI (`Toolbar`, `Button`, `Dialog` for incompatible-caps prompt, `TreeView` for element sidebar, `tokens.css`).
- If not: keep `gsnode` on React 19 and switch its styles to `tokens.css` (and shared Zag-based primitives if adopted).
- Delete legacy `htm`/vendored `minidesktop/ui/vendor/*` and `minidesktop/ui/index.js` once all consumers have moved.
- Update `VISION.md` layout description to match the new build and shared UI setup.
- **Exit check:** zero remaining imports of `htm` or `ui/vendor/`; every subproject builds, installs, and passes tests independently.

---

## 8. Risks & Mitigations

| Risk | Mitigation |
|---|---|
| Double-bundled Preact breaks hooks/context | Declare `preact` as `peerDependency` and enable Vite `resolve.dedupe` in every app |
| Preact 11 vs `preact/compat` incompatibilities | Run Phase 0 spike before migrating; pin Preact 10.x if any library breaks |
| `@xyflow/react` breaks on Preact | Isolated fallback: `gsnode` stays React 19 while still sharing `tokens.css` (or Zag.js) |
| `md-bar` alpha/key-color regression under `md-layer-proxy` | Keep `--clear`/`--surface` and no-opacity animation rules explicitly scoped in `bar`; verify with existing `wlproxy` visual tests |
| `md-pdf` CSP violation from bundled output | Keep Vite outputting external module `.js` / `.css` (no inline scripts/eval) and run `md_pdf_e2e.py` |
| Standalone builds of `diskspace`/`gsnode` breaking | Place shared UI below both projects (dedicated package/submodule) rather than inside `minidesktop/` |
| Node/bun added to `minidesktop` build requirements | Document build prerequisite clearly in `VISION.md` and Makefiles; keep `dist/` or prebuilt assets strategy optional if zero-Node installs are still desired |

---

## 9. Open Questions to Resolve Before Phase 1

1. **Where should the shared UI package live?** Dedicated repo/submodule (`aerogel-ui` / `md-ui`) vs inside `aerogel/`?
2. **Which primitive layer?** `Base UI`/`Radix` (via `preact/compat`) vs `Zag.js` (native Preact + React adapters)?
3. **Which dark palette wins as the default in `tokens.css`?** Zinc (`#09090b` / `#18181b`) vs Tokyo Night (`#14151c` / `#1e1f2a`)?
4. **Package manager & build convention for `minidesktop`:** `bun` + Vite everywhere (matching `aerogel/diskspace` and `aerogel/gsnode`)?
5. **Should `md-bar` and `md-dialog` require Vite during `zig build`, or should `Makefile` run Vite first and hand `dist/` to `zig build`?** *(Recommended: `Makefile` runs `vite build`, `zig build` stays pure Zig and embeds `dist/`.)*

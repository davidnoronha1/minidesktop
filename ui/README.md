# Editing the UI

Start with [desktop.css](desktop.css) for the shared palette, typography, and window chrome. [DesktopTheme.tsx](DesktopTheme.tsx) sets the Radix theme and icon defaults.

| Shared UI | Where to edit |
| --- | --- |
| Secondary buttons | [controlStyles.ts](controlStyles.ts) |
| Viewer toolbar, icon buttons, and navigation | [ViewerControls.tsx](ViewerControls.tsx) |
| Open buttons, read-only folder picker, and recent-file or folder lists | [FileControls.tsx](FileControls.tsx) |
| Code editor, with highlight.js | [CodeEditor.tsx](CodeEditor.tsx) |
| File drop target | [FileDropTarget.tsx](FileDropTarget.tsx) |
| Backgrounds of empty screens | [Backdrop.tsx](Backdrop.tsx), with pictures from [backdrops/](backdrops/README.md) |
| Status text while waiting | [WaitingText.tsx](WaitingText.tsx) |
| Effects from react-bits, under their own licence | [bits/](bits/README.md) |
| Dialog footer and messages | [DialogActions.tsx](DialogActions.tsx) and [Notice.tsx](Notice.tsx) |

| App | Where to edit |
| --- | --- |
| Bar | [bar/](bar/) for the panel, status icons, popouts, and in-bar power menu |
| Dialog | [dialog/](dialog/) for the dialog frame and individual dialog types |
| Launcher | [launch/](launch/) for the search box, results, and mode icons |
| PDF | [pdf/](pdf/) for the toolbar, start screen, app icon, and PDF.js style overrides |
| Image viewer | [image-viewer/](image-viewer/) for viewer controls, thumbnails, previews, and the app icon |
| Wallpaper | [wallpaper/](wallpaper/) for the window to choose a wallpaper |

App-specific window overrides live in `page.css` where needed. Component styles sit next to the TSX in `*.module.css` files.

App source directories handle state, file operations, and host integration. Native window dimensions such as the [bar's reserved height](../bar/src/main.zig) and [popout widths](../bar/src/popout.ts) also size the compositor surfaces. Archive browsing uses Thunar's appearance. Shared Radix and Aerogel components and the vendored PDF.js viewer provide base styles that minidesktop can override here.

Run `bun run build` at the repo root to build the five web frontends. Use the app's usual build and install targets to update its installed copy.

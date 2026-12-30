# MiniDesktop capabilities on Linux

[md-shared](md-shared/) is a source dependency. Each executable compiles the pieces it imports. There is no shared service to install or separate library to distribute. Aerogel provides the bridge, permissions, file grants and built-in filesystem functions.

## Adding a capability to an app

For a sibling app, add `.md_shared = .{ .path = "../md-shared" }` alongside the existing Aerogel dependency in `build.zig.zon`. Import the modules you want from [build.zig](md-shared/build.zig) using the same target and optimization settings as the host.

```zig
const shared = b.dependency("md_shared", .{ .target = target, .optimize = optimize });
module.addImport("md-shared", shared.module("md-shared"));
```

For example, register the folder picker on the host and allow its command in the app's existing configuration. Keep capability instances alive until the app has stopped.

```zig
const md = @import("md-shared");
var picker: md.Picker = .{ .tools = &.{ .md_dialog, .zenity, .kdialog } };
const app = try aerogel.App.init(init, .{
    .config = .{
        .appId = "example",
        .permissions = .{ .functions = &.{"dialogs.pickFolder"} },
    },
    .capabilities = &.{.init("dialogs", &picker)},
});
defer app.deinit();
```

The picker requires permission to start the selected desktop tool. Its result is a path. File access still depends on the host's configured roots or grants.

```ts
import { pickFolder } from "../../md-shared/ui/capabilities";

const folder = await pickFolder();
if (folder !== null) console.log(folder);
```

## Modules and consumers

| Export | What it does | Consumer |
| --- | --- | --- |
| [launcher.Sources](md-shared/src/launcher.zig) | Sets up every source of a launcher at once, and lists the functions to allow: Files, chat and the five below. | [Launcher](launch/src/main.zig) adds a window and its command line. |
| [apps.AppsCap](md-shared/src/apps.zig) | List desktop entries, resolve icons and launch by installed ID. Pass a usage ID for persistence or null for memory only. | `includeApplication` leaves out Chromium's duplicates of the viewers. |
| [windows.WindowsCap](md-shared/src/windows.zig) and [tabs.TabsCap](md-shared/src/tabs.zig) | List, focus and close niri windows and Chromium tabs on request. Tabs need the daemon's hub and the [extension](launch/chromium-tabs). | `own` leaves out the windows of the app itself. |
| [clipboard.ClipboardCap](md-shared/src/clipboard.zig) | List, preview and copy `cliphist` entries. | |
| [open.OpenCap](md-shared/src/open.zig) | Open HTTP(S) URLs, with the default browser's last used window focused first on niri. | |
| [ChatWindowCap](md-shared/src/chat_window.zig) | Hand a prompt, or an answer to continue from, to md-chat. | |
| [Files](md-shared/src/files.zig) | `files.open`, `files.reveal` and `files.thumbs` check the resolved Linux file descriptor against configured roots. Reveal opens the containing folder, staying within the root. | `launcher.Sources` has the same roots for this capability and Aerogel. |
| [chat.Capability](md-shared/src/chat.zig) | `init`, `send` and `cancel` with request IDs and namespaced stream events. [provider.zig](md-shared/src/provider.zig) supplies MiniDesktop's configuration and prompts. | [Chat](chat/src/chat.zig) retains history. `launcher.Sources` replaces the active request. |
| [Dialog(Model)](md-shared/src/dialog.zig) | Serve a model's snapshot, accept form values and handle cancellation. | [Dialog](dialog/src/dialog.zig) owns progress input, timeout, output formatting and process exit. |
| [Picker](md-shared/src/picker.zig) and [desktop helpers](md-shared/src/desktop_actions.zig) | Choose a folder asynchronously, invoke desktop tools, open an approved path or lock a single instance. | [Archive](archive/build.zig) imports the standalone Zig file directly. Launcher uses the opener and single-instance helper. |

The [Bar build](bar/build.zig) imports the following modules individually. Only tray and sysinfo require libdbus development headers.

| Module | API |
| --- | --- |
| [niri](md-shared/src/niri/niri.zig) | `Niri` publishes windows and workspaces. Register `Session` separately for lock and power controls. `Actions` accepts fixed host commands, as in [Bar shortcuts](bar/src/actions.zig). |
| [sysinfo](md-shared/src/sysinfo/capability.zig) | Select topics on startup, for example `.topics = .initOne(.power)`. Related topics may share a watcher. Use the function allowlist to limit controls independently of monitored topics. |
| [tray](md-shared/src/tray/tray.zig) | StatusNotifier items and menu operations over the session bus. |

## UI helpers

Import the TypeScript files directly from [md-shared/ui](md-shared/ui/). The typed [client](md-shared/ui/capabilities.ts) waits for the bridge. [File helpers](md-shared/ui/files.ts) cover launch arguments, conditional writes, ETag conflicts and grant cleanup, including grants returned after disposal. Call `close()` on a [channel signal](md-shared/ui/signals.ts) when its owner goes away. [Clipboard helpers](md-shared/ui/clipboard.ts) support both boolean and throwing callers.

Run `make test-shared` for the shared Zig and Bun tests. Run `make test-bar` for Niri and isolated D-Bus integration tests. The individual app test suites cover client behavior.

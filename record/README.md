# md-record

Records the desktop, a window or a selection to a video file, by default H.264 in `.mkv`, for [minidesktop](../VISION.md).
It also takes screenshots, as PNG.
Type `record` in [md-launch](../launch/README.md), or `screenshot` to take one
without opening this window.

1. **Choose screen or window…** opens the desktop's own picker.
2. Drag over the preview to capture only that part. Click it to go back to all of it.
3. Pick the file type, codec, frame rate and bit rate. Only what the browser can record is listed, and
   the choices are remembered.
4. **Record…** asks where to save, then starts. **Stop**, or ending the sharing, finishes the file.

For a screenshot, choose the source, then **Screenshot**. It is taken after the delay, 3 seconds unless
changed, which leaves time to switch to another workspace. The picture then stays still: drag over the
part to keep, then **Save screenshot…** or **Copy**.

## Screenshots from md-launch

| Action | Command | |
|---|---|---|
| **Take a screenshot of an area** | `md-record --screenshot` | drag over a part, then Enter |
| **… of the screen** | `md-record --screenshot-screen` | at once |
| **… of the window** | `md-record --screenshot-window` | at once, the focused one |

niri takes them. It saves to its `screenshot-path`, copies to the clipboard and shows a notification.
On another desktop all three open this window, which takes one as soon as a source is chosen.

## Recording from md-launch

**Record an area of the screen** (`md-record --record-area`) opens no window. It takes a still of the screen
to drag over; Enter starts recording that part, or everything if nothing is selected. **Stop recording**, or
the same action again, saves it to the videos folder and shows a notification.

It needs niri, [md-dialog](../dialog/README.md) for the still, [grim](https://gitlab.freedesktop.org/emersion/grim)
and [wf-recorder](https://github.com/ammen99/wf-recorder) (Void: `xbps-install grim wf-recorder`). Without
them it opens the window below.

## The window's dependencies

No native code, ffmpeg or recording library. Chromium does the work:

| Step | API |
|---|---|
| Capture | `getDisplayMedia`, through PipeWire and the desktop's `ScreenCast` portal |
| Selection | `MediaStreamTrackProcessor`, an `OffscreenCanvas` and `MediaStreamTrackGenerator` |
| Encoding and the file | `MediaRecorder`, on the CPU. `isTypeSupported` fills the lists |
| Screenshot | `MediaStreamTrackProcessor` for the frame, `OffscreenCanvas` for the PNG |
| Saving | `showSaveFilePicker`, written once a second, so memory doesn't grow with length |

It needs a portal that supports `ScreenCast`. niri uses
`xdg-desktop-portal-gnome`.

## The "is sharing your screen" bar

Chromium opens it as a window of its own. Its **Hide** button minimizes the window, which niri doesn't
do, so [md-layer-proxy](../aerogel/wlproxy/README.md) takes it off the screen instead. Sharing goes on.

## Limits

- No sound.
- The portal can't share a region, so a selection captures the whole source and crops it here.
- The file appears when the recording stops. A crash before that loses it.
- `MediaRecorder` writes no duration or seek index. `ffmpeg -i in.mkv -c copy out.mkv` adds them.
- The recorder's own window is part of a full desktop recording or screenshot, unless it is on another workspace.

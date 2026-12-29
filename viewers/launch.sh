#!/bin/sh
set -eu

# Chromium registers a second menu entry when Aerogel installs a PWA.
# Direct --app-id launches bypass the daemon. Keep pinned IDs working too.
repair_shortcuts() {
    case "$name" in
        md-font) title="Font Viewer" ;;
        md-image-viewer) title=md-image-viewer ;;
        md-record) title="Screen Recorder" ;;
        *) return 0 ;;
    esac
    for entry in "$1"/applications/chrome-*-Default.desktop; do
        [ -f "$entry" ] || continue
        grep -Fxq "Name=$title" "$entry" || continue
        grep '^Exec=' "$entry" | grep -Fq -- "--user-data-dir=$1/aerogel/daemon-browser " || continue
        sed -i -e '/^NoDisplay=/d' -e "s|^Exec=.*|Exec=$name %F\\nNoDisplay=true|" "$entry"
    done
}

name=${0##*/}
# The checkout uses the same script under its source filename.
if [ "$name" = launch.sh ]; then
    name=$1
    shift
    if [ "${1:-}" = --repair-shortcuts ]; then
        repair_shortcuts "$2"
        exit 0
    fi
fi

case "$name" in
    md-wallpaper) name=md-image-viewer ;; # legacy image viewer launcher
    md-pdf|md-image-viewer|md-font|md-record) ;;
    *) printf 'Unknown viewer: %s\n' "$name" >&2; exit 2 ;;
esac

bin_dir=$(dirname -- "$(readlink -f -- "$0")")
app_dir=${MD_VIEWER_APP_DIR:-"$bin_dir/../share/$name"}
aerogel=${AEROGEL:-"$bin_dir/aerogel-prod"}
if [ -z "${AEROGEL:-}" ] && [ ! -x "$aerogel" ]; then
    aerogel=aerogel
fi

# The launcher an action is chosen in must be off the screen first. Not longer than 2 seconds.
await_launcher() {
    tries=40
    while [ $tries -gt 0 ] && pidof md-launch >/dev/null; do
        sleep 0.05
        tries=$((tries - 1))
    done
}

# Records what is picked on the screen, until stop_recording. No window.
record_area() {
    await_launcher
    # A drag for an area, a click for the whole screen. Escape cancels. It would read more choices from stdin.
    area=$(slurp -o </dev/null) || return 0
    dir=$(xdg-user-dir VIDEOS 2>/dev/null) || dir=$HOME/Videos
    mkdir -p "$dir"
    file="$dir/Recording $(date '+%Y-%m-%d %H-%M-%S').mkv"
    # H.264 needs even sizes.
    wf-recorder -g "$area" -F 'crop=trunc(iw/2)*2:trunc(ih/2)*2' -f "$file" >"$recording.log" 2>&1 &
    echo $! >"$recording"
    wait $! || true
    rm -f "$recording"
    if [ -s "$file" ]; then
        notify-send -a "Screen Recorder" "Recording saved" "$file"
    else
        notify-send -a "Screen Recorder" "Nothing was recorded" "Details are in $recording.log"
    fi
}

# False if there is none.
stop_recording() {
    pid=$(cat "$recording" 2>/dev/null) && [ "$(cat "/proc/$pid/comm" 2>/dev/null)" = wf-recorder ] && kill -INT "$pid"
}

# The actions in md-record.desktop.
recording=${XDG_RUNTIME_DIR:-/tmp}/md-record.pid
case "$name ${1:-}" in
    "md-record --screenshot"*)
        if [ -n "${NIRI_SOCKET:-}" ]; then
            # niri takes, saves and copies it, and shows a notification.
            await_launcher
            exec niri msg action "${1#--}" --show-pointer false
        fi
        "$aerogel" launch --app-dir "$app_dir" -- --screenshot >/dev/null
        repair_shortcuts "${XDG_DATA_HOME:-$HOME/.local/share}"
        exit 0 ;;
    "md-record --record-area")
        # Again to stop, for a key binding.
        if stop_recording; then exit 0; fi
        if command -v slurp >/dev/null && command -v wf-recorder >/dev/null; then
            record_area
            exit 0
        fi
        # Its window can record a part too.
        shift ;;
    "md-record --stop-recording")
        stop_recording || notify-send -a "Screen Recorder" "Nothing is being recorded"
        exit 0 ;;
esac

# Validate the batch before opening the first window. Aerogel resolves and
# checks each path again when issuing its window-scoped grant.
for path do
    if [ ! -f "$path" ] || [ ! -r "$path" ]; then
        printf '%s: could not open %s\n' "$name" "$path" >&2
        exit 1
    fi
done

if [ "$name" = md-pdf ] && [ "$#" -gt 0 ]; then
    # Open a separate window for each PDF, including when opened together.
    for path do
        "$aerogel" launch --app-dir "$app_dir" "--file-rw=$path" >/dev/null
    done
else
    # Keep read-only files together in one window.
    for path do
        shift
        set -- "$@" "--file=$path"
    done
    "$aerogel" launch --app-dir "$app_dir" "$@" >/dev/null
    repair_shortcuts "${XDG_DATA_HOME:-$HOME/.local/share}"
fi

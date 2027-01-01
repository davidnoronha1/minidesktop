#!/bin/sh
set -eu

# Chromium writes a menu entry of its own when Aerogel installs a PWA, before `aerogel launch`
# returns. It would be a duplicate that bypasses the daemon. Older versions of this script hid it
# and pointed it at the tool; those go too. Chromium doesn't write it again.
remove_shortcuts() {
    case "$name" in
        md-font) title="Font Viewer" ;;
        md-image-viewer) title=md-image-viewer ;;
        md-pdf) title=md-pdf ;;
        md-record) title="Screen Recorder" ;;
        md-wallpaper) title=Wallpaper ;;
        *) return 0 ;;
    esac
    for entry in "$1"/applications/chrome-*-Default.desktop; do
        [ -f "$entry" ] || continue
        grep -Fxq "Name=$title" "$entry" || continue
        grep '^Exec=' "$entry" | grep -Fq -e "--user-data-dir=$1/aerogel/daemon-browser " -e "Exec=$name %F" || continue
        rm -f -- "$entry"
    done
}

name=${0##*/}
[ "$name" != md-wallpaper ] || name=md-image-viewer # legacy image viewer launcher
# The checkout uses the same script under its source filename.
if [ "$name" = launch.sh ]; then
    name=$1
    shift
    if [ "${1:-}" = --remove-shortcuts ]; then
        remove_shortcuts "$2"
        exit 0
    fi
fi

case "$name" in
    md-pdf|md-image-viewer|md-font|md-record|md-wallpaper) ;;
    *) printf 'Unknown viewer: %s\n' "$name" >&2; exit 2 ;;
esac

bin_dir=$(dirname -- "$(readlink -f -- "$0")")
app_dir=${MD_VIEWER_APP_DIR:-"$bin_dir/../share/$name"}
aerogel=${AEROGEL:-"$bin_dir/aerogel-prod"}
if [ -z "${AEROGEL:-}" ] && [ ! -x "$aerogel" ]; then
    aerogel=aerogel
fi

# It saves there without asking. Aerogel needs the folders to exist.
[ "$name" != md-record ] || mkdir -p "$HOME/Videos" "$HOME/Pictures/Screenshots"
[ "$name" != md-wallpaper ] || mkdir -p "$HOME/.local/share/aerogel/md-wallpaper" "$HOME/Pictures/Wallpapers"

# The screenshot actions in md-record.desktop. niri takes, saves and copies them, and shows a notification.
case "$name ${1:-}" in "md-record --screenshot"*)
    if [ -n "${NIRI_SOCKET:-}" ]; then
        # The launcher these are chosen in must be gone first. Not longer than 2 seconds.
        tries=40
        while [ $tries -gt 0 ] && pidof md-launch >/dev/null; do
            sleep 0.05
            tries=$((tries - 1))
        done
        exec niri msg action "${1#--}" --show-pointer false
    fi
    "$aerogel" launch --app-dir "$app_dir" -- --screenshot >/dev/null
    remove_shortcuts "${XDG_DATA_HOME:-$HOME/.local/share}"
    exit 0
esac

# The recording action in md-record.desktop, which the page reads.
if [ "$name ${1:-}" = "md-record --record-area" ]; then
    "$aerogel" launch --app-dir "$app_dir" -- --record-area >/dev/null
    remove_shortcuts "${XDG_DATA_HOME:-$HOME/.local/share}"
    exit 0
fi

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
fi
remove_shortcuts "${XDG_DATA_HOME:-$HOME/.local/share}"

#!/bin/sh
set -eu

name=${0##*/}
# The checkout uses the same script under its source filename.
if [ "$name" = launch.sh ]; then
    name=$1
    shift
fi

case "$name" in
    md-pdf|md-image-viewer|md-font) ;;
    *) printf 'Unknown viewer: %s\n' "$name" >&2; exit 2 ;;
esac

bin_dir=$(dirname -- "$(readlink -f -- "$0")")
app_dir=${MD_VIEWER_APP_DIR:-"$bin_dir/../share/$name"}
aerogel=${AEROGEL:-"$bin_dir/aerogel-prod"}
if [ -z "${AEROGEL:-}" ] && [ ! -x "$aerogel" ]; then
    aerogel=aerogel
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
    if [ "$name" = md-font ]; then
        # The desktop variant also avoids the original viewer's cached config.
        set -- --variant desktop "$@"
    fi
    exec "$aerogel" launch --app-dir "$app_dir" "$@" >/dev/null
fi

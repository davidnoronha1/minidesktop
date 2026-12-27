#!/bin/sh
# Runs `make install` for each tool and shows how it goes in an md-dialog window.
#   ./install.sh            all of them
#   ./install.sh bar pdf    only these
cd "$(dirname "$0")" || exit
[ $# -gt 0 ] || set -- dialog launch chat bar archive pdf image-viewer font record wallpaper lock

dialog=dialog/zig-out/bin/md-dialog
built=aerogel/zig-out/bin
[ -x "$dialog" ] && [ -x $built/md-layer-proxy ] && [ -x $built/aerogel-prod ] || make -C dialog build || exit

# The window opens in the daemon the installed tools share, and that only accepts the md-layer-proxy
# path it was started with. So use the installed copies, not the ones in the build folder.
bin=${PREFIX:-$HOME/.local}/bin
for program in md-layer-proxy aerogel-prod; do
    [ -x "$bin/$program" ] || install -Dm755 "$built/$program" "$bin/$program" || exit
done
export AEROGEL_DAEMON="${AEROGEL_DAEMON:-$bin/aerogel-prod}" AEROGEL_LAYER_PROXY="${AEROGEL_LAYER_PROXY:-$bin/md-layer-proxy}"
tmp=$(mktemp -d) && trap 'rm -rf "$tmp"' EXIT

# row TOOL STATE [SECONDS]: the tool's line in the window. A failed one has the end of its output.
row() {
    log=
    [ "$2" != failed ] || log=$(tail -n 15 "$tmp/log" | LC_ALL=C tr -cd '\n -~' | cut -c1-200 | sed 's/[\\"]/\\&/g' | awk '{ printf "%s\\n", $0 }')
    printf '{"step":"%s","label":"md-%s","state":"%s","seconds":%s,"log":%s}\n' "$1" "$1" "$2" "${3:-null}" "${log:+\"}${log:-null}${log:+\"}"
}

for tool; do row "$tool" waiting; done >"$tmp/rows"
{
    cat "$tmp/rows"
    n=0
    for tool; do
        row "$tool" running
        start=$(date +%s) state=done
        # Lines with "| " are for "Show output". The dialog takes up to 4095 bytes a line.
        { make -C "$tool" install 2>&1 || echo "$tool" >>"$tmp/failed"; } | tee "$tmp/log" | sed -u 's/.\{1000\}/&\n/g; s/^/| /; s/\n/&| /g'
        ! grep -qsx "$tool" "$tmp/failed" || state=failed
        row "$tool" $state $(($(date +%s) - start))
        n=$((n + 1))
        echo $((100 * n / $#))
    done
    if [ -e "$tmp/failed" ]; then echo "# Some tools were not installed."; else echo "# Installed."; fi
} | "$dialog" --progress --title "Install minidesktop" --text "Installing..." --width 640 --height $((400 + 33 * $#)) 2>"$tmp/dialog"
code=$?

# No window, for example without a display: the same in the terminal.
if [ $code = 255 ]; then
    tail -n 2 "$tmp/dialog" >&2
    for tool; do make -C "$tool" install || exit; done
    exit
fi
[ $code = 0 ] && [ ! -e "$tmp/failed" ]

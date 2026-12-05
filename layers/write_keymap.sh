#!/bin/bash
# Merges claude-code-layer.json into the device's keymap.json and writes it over Bluetooth or USB,
# then reads it back. With a file argument it writes that file as is, e.g. a backup to restore.
# Input and cm2-lightd stop meanwhile, because the device takes one writer at a time; each one
# is started again afterwards only if it was running before. See README.md.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source_file=${1:-}
tmp_root=${TMPDIR:-/tmp}
work=$(mktemp -d "${tmp_root%/}/cm2-keymap.XXXXXX")
gui="gui/$(id -u)"
label=local.cm2-lights
backups="$HOME/.local/state/cm2-config-backup"
lights_was_loaded=0
input_was_running=0
restart() {
    local rc=$?
    set +e
    if [[ $lights_was_loaded == 1 ]]; then
        launchctl bootstrap "$gui" "$HOME/Library/LaunchAgents/$label.plist" 2>/dev/null ||
            echo "cm2-lightd did not start; run: launchctl bootstrap $gui ~/Library/LaunchAgents/$label.plist"
    fi
    if [[ $input_was_running == 1 ]]; then
        # open does nothing while a quitting Input is still exiting, so retry until it runs.
        for _ in $(seq 20); do
            pgrep -x input >/dev/null && break
            open -g -b it.focusense.input-app
            sleep 1
        done
        pgrep -x input >/dev/null || echo "Input did not start; open it by hand"
    fi
    rm -f "$work/cm2-fs" "$work/device.json" "$work/new.json" "$work/back.json"
    rmdir "$work"
    exit "$rc"
}
trap restart EXIT

[[ -z $source_file || -f $source_file ]] || { echo "no such file: $source_file"; exit 1; }
swiftc -O -swift-version 5 -o "$work/cm2-fs" "$here/cm2-fs.swift"
if launchctl print "$gui/$label" >/dev/null 2>&1; then
    lights_was_loaded=1
    launchctl bootout "$gui/$label" 2>/dev/null || true
fi
if pgrep -x input >/dev/null; then
    input_was_running=1
    osascript -e 'tell application id "it.focusense.input-app" to quit'
fi
for _ in $(seq 60); do
    pgrep -x input >/dev/null || break
    sleep 0.5
done
if pgrep -x input >/dev/null; then echo "Input did not quit within 30 s"; exit 1; fi
# cm2-lightd may still be exiting after bootout, so wait for launchd to drop it.
for _ in $(seq 40); do
    launchctl print "$gui/$label" >/dev/null 2>&1 || break
    sleep 0.25
done
if launchctl print "$gui/$label" >/dev/null 2>&1; then echo "cm2-lightd did not stop within 10 s"; exit 1; fi

"$work/cm2-fs" read keymap.json "$work/device.json"
if [[ -n $source_file ]]; then
    cp "$source_file" "$work/new.json"
else
    python3 -I "$here/apply_layer.py" "$here/claude-code-layer.json" "$work/device.json" "$work/new.json"
fi
if cmp -s "$work/device.json" "$work/new.json"; then
    echo "device already matches the layer file"
    exit 0
fi

mkdir -p "$backups"
backup="$backups/device-keymap-$(date +%Y%m%d-%H%M%S).json"
cp "$work/device.json" "$backup"
"$work/cm2-fs" write "$work/new.json" keymap.json 480 "$(shasum -a 1 "$work/device.json" | cut -d' ' -f1)"
if ! "$work/cm2-fs" read keymap.json "$work/back.json" || ! cmp -s "$work/new.json" "$work/back.json"; then
    echo "READ-BACK FAILED: the device may hold an unverified keymap. Restore the previous one with:"
    echo "  bash '$here/write_keymap.sh' '$backup'"
    exit 1
fi
echo "written and verified"

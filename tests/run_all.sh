#!/bin/bash
# Runs every check that needs no device: builds the three Swift programs into a temporary
# directory (they are never run), lints the LaunchAgent template and the shell scripts, and runs
# the hook, layer, install and keymap-writer tests. Nothing here opens the device, calls the real
# launchctl or writes to your home directory. Set SKIP_SWIFT=1 to skip the builds.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"

if [[ ${SKIP_SWIFT:-0} != 1 ]]; then
    tmp_root=${TMPDIR:-/tmp}
    build=$(mktemp -d "${tmp_root%/}/cm2-build.XXXXXX")
    trap 'rm -rf "$build"' EXIT
    for src in lights/cm2-lightd.swift lights/probe.swift layers/cm2-fs.swift; do
        echo "== swiftc $src"
        swiftc -O -swift-version 5 -o "$build/$(basename "$src" .swift)" "$src"
    done
fi

echo "== plutil -lint"
plutil -lint lights/local.cm2-lights.plist.template
echo "== bash -n"
for f in install.sh uninstall.sh lib/common.sh lights/cm2-state.sh layers/write_keymap.sh tests/*.sh; do
    bash -n "$f"
done
echo "== layers";            python3 -I -B tests/test_layers.py
echo "== hooks example";     python3 -I -B tests/test_hooks_example.py
echo "== cm2-state.sh";      bash tests/test_cm2_state.sh
echo "== install/uninstall"; bash tests/test_install.sh
echo "== write_keymap.sh";   bash tests/test_write_keymap.sh
echo "== all tests passed"

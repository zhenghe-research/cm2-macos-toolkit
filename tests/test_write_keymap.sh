#!/bin/bash
# Runs layers/write_keymap.sh against stand-ins. launchctl, pgrep, osascript, open and swiftc are
# replaced by scripts that act on files in a temporary directory, and the device keymap is a JSON
# file there. PATH holds only those stand-ins and a few basic tools, so no real service, app or
# device can be reached.
set -uo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib.sh
. "$repo/tests/lib.sh"
tmp_root=${TMPDIR:-/tmp}
tmp=$(cd "$(mktemp -d "${tmp_root%/}/cm2-keymap-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
sim="$tmp/sim" stubs="$tmp/stubs" tools="$tmp/tools" home="$tmp/home"
mkdir -p "$sim" "$stubs" "$tools" "$home"

for t in cat chmod cmp cp cut date dirname id mkdir mktemp rm rmdir seq shasum sleep touch; do
    p=$(command -v "$t") || { echo "missing tool: $t"; exit 1; }
    ln -s "$p" "$tools/$t"
done
# Link the interpreter itself: a pyenv or asdf shim on PATH is a script that needs a full PATH.
py=$(python3 -I -c 'import sys; print(sys.executable)') && [[ -x $py ]] || { echo "missing tool: python3"; exit 1; }
ln -s "$py" "$tools/python3"

# launchctl stand-in. bootout unloads at once, or after three more prints with $SIM/slow_unload
# (as when the process takes a moment to exit), or never with $SIM/stuck_unload.
cat >"$stubs/launchctl" <<'EOF'
#!/bin/bash
echo "launchctl $*" >>"$SIM/calls"
case $1 in
    print)
        if [[ -e $SIM/unload_countdown ]]; then
            n=$(<"$SIM/unload_countdown")
            if ((n > 0)); then echo $((n - 1)) >"$SIM/unload_countdown"; else rm -f "$SIM/lights_loaded" "$SIM/unload_countdown"; fi
        fi
        [[ -e $SIM/lights_loaded ]] ;;
    bootout)
        if [[ -e $SIM/stuck_unload ]]; then
            :
        elif [[ -e $SIM/slow_unload ]]; then
            echo 3 >"$SIM/unload_countdown"
        else
            rm -f "$SIM/lights_loaded"
        fi ;;
    bootstrap) touch "$SIM/lights_loaded" ;;
    *) exit 64 ;;
esac
EOF
cat >"$stubs/pgrep" <<'EOF'
#!/bin/bash
[[ $1 == -x && $2 == input && -e $SIM/input_running ]]
EOF
cat >"$stubs/osascript" <<'EOF'
#!/bin/bash
echo "osascript $*" >>"$SIM/calls"
rm -f "$SIM/input_running"
EOF
cat >"$stubs/open" <<'EOF'
#!/bin/bash
echo "open $*" >>"$SIM/calls"
touch "$SIM/input_running"
EOF
cat >"$stubs/swiftc" <<'EOF'
#!/bin/bash
# Stand-in for swiftc: writes a cm2-fs stand-in whose device keymap is $SIM/device.json.
echo "swiftc $*" >>"$SIM/calls"
while (($#)); do
    if [[ $1 == -o ]]; then out=$2; shift; fi
    shift
done
cat >"$out" <<'FS'
#!/bin/bash
echo "cm2-fs $*" >>"$SIM/calls"
case $1 in
    read) cp "$SIM/device.json" "$3" ;;
    write)
        current=$(shasum -a 1 "$SIM/device.json" | cut -d' ' -f1)
        [[ $current == "$5" ]] || { echo "ERROR device keymap is $current, expected $5"; exit 1; }
        if [[ -e $SIM/corrupt ]]; then printf '{}' >"$SIM/device.json"; else cp "$2" "$SIM/device.json"; fi ;;
    *) exit 1 ;;
esac
FS
chmod 755 "$out"
EOF
chmod 755 "$stubs"/*

for c in launchctl pgrep osascript open swiftc; do
    found=$(PATH="$stubs:$tools" command -v "$c")
    [[ $found == "$stubs/$c" ]] || { echo "unsafe PATH: $c resolves to '$found'"; exit 1; }
done
if grep -nE '/(usr/)?s?bin/(launchctl|pgrep|osascript|open)' "$repo/layers/write_keymap.sh"; then
    echo "write_keymap.sh calls a tool by absolute path; this test cannot stand in for it"
    exit 1
fi

run() {
    : >"$sim/calls"
    out=$(/usr/bin/env -i HOME="$home" PATH="$stubs:$tools" TMPDIR="$tmp" SIM="$sim" \
        /bin/bash "$repo/layers/write_keymap.sh" "$@" 2>&1)
    rc=$?
}
backups() { ls "$home/.local/state/cm2-config-backup" 2>/dev/null | tr '\n' ' '; }
work_dirs() { find "$tmp" -mindepth 1 -maxdepth 1 -name 'cm2-keymap.*' | wc -l | tr -d ' '; }

python3 -I -B "$repo/tests/fixtures.py" "$tmp/fixture.json"
python3 -I -B "$repo/layers/apply_layer.py" "$repo/layers/claude-code-layer.json" "$tmp/fixture.json" "$tmp/expected.json" >/dev/null

cp "$tmp/fixture.json" "$sim/device.json"
touch "$sim/lights_loaded" "$sim/input_running"
run
expect "a merge exits 0" "$rc" 0
check "and is verified" grep -q "written and verified" <<<"$out"
check "the device holds the merged keymap" cmp -s "$sim/device.json" "$tmp/expected.json"
backup=$(ls "$home/.local/state/cm2-config-backup"/device-keymap-*.json | head -1)
check "the previous keymap is backed up" cmp -s "$backup" "$tmp/fixture.json"
check "cm2-lightd was stopped" grep -q "launchctl bootout" "$sim/calls"
check "Input was asked to quit" grep -q "osascript" "$sim/calls"
check "cm2-lightd runs again" test -e "$sim/lights_loaded"
check "Input runs again" test -e "$sim/input_running"
check "the work directory was made under TMPDIR" grep -q -- "-o $tmp/cm2-keymap\.[A-Za-z0-9]*/cm2-fs" "$sim/calls"
expect "and is removed" "$(work_dirs)" 0

listed=$(backups)
run
expect "an unchanged layer exits 0" "$rc" 0
check "and writes nothing" grep -q "device already matches the layer file" <<<"$out"
check "no write was sent" test -z "$(grep 'cm2-fs write' "$sim/calls")"
expect "no new backup" "$(backups)" "$listed"

cp "$tmp/fixture.json" "$sim/device.json"
rm -f "$sim/lights_loaded" "$sim/input_running"
run
expect "a merge with nothing running exits 0" "$rc" 0
check "starts no cm2-lightd" test ! -e "$sim/lights_loaded"
check "starts no Input" test ! -e "$sim/input_running"
check "sends no bootstrap or open" test -z "$(grep -E 'bootstrap|^open|bootout|osascript' "$sim/calls")"

cp "$tmp/fixture.json" "$sim/device.json"
touch "$sim/lights_loaded" "$sim/slow_unload"
run
expect "with only cm2-lightd running, slow to unload, a merge exits 0" "$rc" 0
check "after waiting for it to unload" test "$(grep -c 'launchctl print' "$sim/calls")" -ge 5
check "the device holds the merged keymap" cmp -s "$sim/device.json" "$tmp/expected.json"
check "cm2-lightd runs again" test -e "$sim/lights_loaded"
check "Input is neither quit nor started" test -z "$(grep -E 'osascript|^open' "$sim/calls")" -a ! -e "$sim/input_running"
rm -f "$sim/slow_unload" "$sim/unload_countdown"

cp "$tmp/fixture.json" "$sim/device.json"
touch "$sim/lights_loaded" "$sim/stuck_unload"
run
check "a cm2-lightd that does not unload fails" test "$rc" -ne 0
check "and says so" grep -q "cm2-lightd did not stop within 10 s" <<<"$out"
check "before the device is read or written" test -z "$(grep '^cm2-fs' "$sim/calls")"
check "which is left as it was" cmp -s "$sim/device.json" "$tmp/fixture.json"
rm -f "$sim/stuck_unload"

cp "$tmp/fixture.json" "$sim/device.json"
touch "$sim/lights_loaded" "$sim/input_running" "$sim/corrupt"
run
check "a bad read-back fails" test "$rc" -ne 0
check "and says so" grep -q "READ-BACK FAILED" <<<"$out"
check "with the restore command" grep -q "write_keymap.sh' '$home/.local/state/cm2-config-backup/device-keymap-" <<<"$out"
check "cm2-lightd runs again after the failure" test -e "$sim/lights_loaded"
check "Input runs again after the failure" test -e "$sim/input_running"
rm -f "$sim/corrupt"

run "$tmp/fixture.json"
expect "restoring a file exits 0" "$rc" 0
check "the device holds that file" cmp -s "$sim/device.json" "$tmp/fixture.json"

python3 -I -B "$repo/tests/fixtures.py" "$sim/device.json" 2,4,4,2
cp "$sim/device.json" "$tmp/other-shape.json"
listed=$(backups)
run
check "a device of another shape is refused" test "$rc" -ne 0
check "and left as it was" cmp -s "$sim/device.json" "$tmp/other-shape.json"
expect "without a new backup" "$(backups)" "$listed"
check "services run again" test -e "$sim/lights_loaded" -a -e "$sim/input_running"

run "$tmp/missing.json"
check "a missing file is refused" test "$rc" -ne 0
check "before anything is stopped" test -z "$(grep -E 'bootout|osascript' "$sim/calls")"
expect "no work directory is left" "$(work_dirs)" 0

finish

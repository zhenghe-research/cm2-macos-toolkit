#!/bin/bash
# Installs into and uninstalls from temporary home directories. swiftc is replaced by a stand-in
# that writes a placeholder binary, and a launchctl stand-in on PATH fails the test if called.
set -uo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib.sh
. "$repo/tests/lib.sh"
tmp_root=${TMPDIR:-/tmp}
tmp=$(cd "$(mktemp -d "${tmp_root%/}/cm2-install-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
stubs="$tmp/stubs"
home="$tmp/home"
mkdir -p "$stubs" "$home"

cat >"$stubs/launchctl" <<EOF
#!/bin/bash
echo "launchctl \$*" >>"$tmp/launchctl.called"
exit 97
EOF
cat >"$stubs/swiftc" <<'EOF'
#!/bin/bash
# Stand-in for swiftc: writes a placeholder binary to the -o path.
while (($#)); do
    if [[ $1 == -o ]]; then out=$2; shift; fi
    shift
done
printf '#!/bin/sh\nexit 0\n' >"$out"
chmod 755 "$out"
EOF
chmod 755 "$stubs/launchctl" "$stubs/swiftc"

# run SCRIPT ARGS...: runs install.sh or uninstall.sh with the stand-ins and a test HOME.
run() {
    local script=$1
    shift
    out=$(env HOME="$home" PATH="$stubs:$PATH" SWIFTC="$stubs/swiftc" /bin/bash "$repo/$script" "$@" 2>&1)
    rc=$?
}
# snapshot DIR: every path with its mode, and a hash for files.
snapshot() {
    (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do
        if [[ -f $p ]]; then
            printf '%s %s %s\n' "$p" "$(stat -f %Lp "$p")" "$(shasum -a 256 <"$p" | cut -c1-64)"
        else
            printf '%s %s\n' "$p" "$(stat -f %Lp "$p")"
        fi
    done)
}

# A home that already has the usual directories and other people's files in them.
mkdir -p "$home/.claude/hooks" "$home/.local/bin" "$home/.local/state" "$home/Library/LaunchAgents" "$home/Library/Logs"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo other"}]}]}}\n' >"$home/.claude/settings.json"
printf 'other hook\n' >"$home/.claude/hooks/other.sh"
printf 'other tool\n' >"$home/.local/bin/other-tool"
printf 'other launch item\n' >"$home/Library/LaunchAgents/other.plist"
before=$(snapshot "$home")
settings_hash=$(shasum -a 256 <"$home/.claude/settings.json")

run install.sh --home "$home" --dry-run
expect "dry-run install exits 0" "$rc" 0
check "dry-run install says so" grep -q "dry run" <<<"$out"
expect "dry-run install changes nothing" "$(snapshot "$home")" "$before"

run install.sh --home "$home" --load
check "--load is refused for a test home" test "$rc" -ne 0
check "with a reason" grep -q "only works for your own home" <<<"$out"
expect "and changes nothing" "$(snapshot "$home")" "$before"

run install.sh --home "$home"
expect "install exits 0" "$rc" 0
plist="$home/Library/LaunchAgents/local.cm2-lights.plist"
check "cm2-lightd is installed" test -x "$home/.local/bin/cm2-lightd"
check "the hook is installed unchanged" cmp -s "$repo/lights/cm2-state.sh" "$home/.claude/hooks/cm2-state.sh"
check "the plist lints" plutil -lint "$plist"
expect "plist label" "$(plutil -extract Label raw -o - "$plist")" local.cm2-lights
expect "plist program" "$(plutil -extract ProgramArguments.0 raw -o - "$plist")" "$home/.local/bin/cm2-lightd"
expect "plist log" "$(plutil -extract StandardErrorPath raw -o - "$plist")" "$home/Library/Logs/cm2-lightd.log"
expect "plist keeps the daemon alive" "$(plutil -extract KeepAlive raw -o - "$plist")" true
expect "plist mode" "$(stat -f %Lp "$plist")" 644
expect "sessions directory is private" "$(stat -f %Lp "$home/.local/state/cm2-lights/sessions")" 700
expect "settings.json is untouched" "$(shasum -a 256 <"$home/.claude/settings.json")" "$settings_hash"
check "nothing was started in a test home" grep -q "nothing was started" <<<"$out"
installed=$(snapshot "$home")

run install.sh --home "$home"
expect "a second install exits 0" "$rc" 0
expect "and gives the same result" "$(snapshot "$home")" "$installed"

# What the daemon and the hook leave behind at run time.
printf 'running' >"$home/.local/state/cm2-lights/sessions/abc"
printf 'started\n' >"$home/Library/Logs/cm2-lightd.log"
with_runtime=$(snapshot "$home")

run uninstall.sh --home "$home" --dry-run
expect "dry-run uninstall exits 0" "$rc" 0
check "dry-run uninstall lists the plist" grep -q "remove  $plist" <<<"$out"
expect "dry-run uninstall changes nothing" "$(snapshot "$home")" "$with_runtime"

run uninstall.sh --home "$home" --unload
check "--unload is refused for a test home" test "$rc" -ne 0
expect "and changes nothing" "$(snapshot "$home")" "$with_runtime"

run uninstall.sh --home "$home"
expect "uninstall exits 0" "$rc" 0
expect "uninstall restores the home exactly" "$(snapshot "$home")" "$before"

run uninstall.sh --home "$home"
expect "a second uninstall exits 0" "$rc" 0
check "and finds nothing to remove" grep -q "nothing to remove" <<<"$out"

printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Label</key><string>someone.else</string></dict></plist>\n' >"$plist"
run uninstall.sh --home "$home"
check "a plist with another label is refused" test "$rc" -ne 0
check "and kept" grep -q someone.else "$plist"
rm -f "$plist"

fresh="$tmp/fresh home"
mkdir "$fresh"
home=$fresh
run install.sh --home "$fresh"
expect "install into an empty home with a space in its path exits 0" "$rc" 0
expect "plist program keeps the space" "$(plutil -extract ProgramArguments.0 raw -o - "$fresh/Library/LaunchAgents/local.cm2-lights.plist")" "$fresh/.local/bin/cm2-lightd"
run uninstall.sh --home "$fresh"
expect "uninstall exits 0" "$rc" 0
expect "no files are left" "$(find "$fresh" -type f | wc -l | tr -d ' ')" 0

mkdir "$tmp/a&b"
run install.sh --home "$tmp/a&b"
check "a home path with & is refused" test "$rc" -ne 0
run install.sh --home relative/path
check "a relative home is refused" test "$rc" -ne 0
run install.sh --home "$tmp/missing"
check "a missing home is refused" test "$rc" -ne 0
check "the template itself lints" plutil -lint "$repo/lights/local.cm2-lights.plist.template"

for script in install.sh uninstall.sh; do
    run "$script" --help
    expect "$script --help exits 0" "$rc" 0
    check "and prints the usage" grep -q "^# Usage: ./$script" <<<"$out"
    check "and only the leading comments" test -z "$(grep -v '^#' <<<"$out")"
done

check "launchctl was never called" test ! -e "$tmp/launchctl.called"
finish

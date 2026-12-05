# Small assertion helpers for the shell tests.
# shellcheck shell=bash
fails=0

pass() { printf 'ok    %s\n' "$1"; }
fail() {
    printf 'FAIL  %s\n' "$1"
    fails=$((fails + 1))
}

# check NAME COMMAND...: passes when the command succeeds.
check() {
    local name=$1
    shift
    if "$@"; then pass "$name"; else fail "$name"; fi
}

# expect NAME ACTUAL EXPECTED
expect() {
    if [[ $2 == "$3" ]]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi
}

finish() {
    if ((fails)); then
        echo "$fails check(s) failed"
        exit 1
    fi
    echo "all checks passed"
}

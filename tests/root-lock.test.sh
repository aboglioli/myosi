#!/usr/bin/env bash
# root-lock locks root only after the guard agreed.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
export MYOSI_ALLOW_NON_ROOT=1 STUB_LOG=$workdir/log

fail() {
    echo "root-lock: $*" >&2
    exit 1
}

mkdir "$workdir/libexec" "$workdir/bin"
cp "$REPO"/mkosi.extra/usr/libexec/myosi/{lib.sh,root-lock} "$workdir/libexec/"
printf '#!/usr/bin/env bash\necho "guard $*" >> "$STUB_LOG"\n[ -z "${STUB_GUARD_REFUSES:-}" ]\n' > "$workdir/libexec/user-guard"
printf '#!/usr/bin/env bash\necho "passwd $*" >> "$STUB_LOG"\n' > "$workdir/bin/passwd"
chmod +x "$workdir/libexec/user-guard" "$workdir/bin/passwd"
PATH=$workdir/bin:$PATH

test_a_refusing_guard_keeps_root_unlocked() {
    : > "$STUB_LOG"
    if STUB_GUARD_REFUSES=1 "$workdir/libexec/root-lock" >/dev/null 2>&1; then fail "root was locked although the guard refused"; fi
    [ "$(cat "$STUB_LOG")" = "guard can-lock-root" ] || fail "a refused lock did more than ask the guard: $(cat "$STUB_LOG")"
}

test_root_is_locked_after_the_guard_agreed() {
    : > "$STUB_LOG"
    "$workdir/libexec/root-lock" >/dev/null
    [ "$(cat "$STUB_LOG")" = $'guard can-lock-root\npasswd -l root' ] || fail "unexpected steps: $(cat "$STUB_LOG")"
}

test_an_argument_is_refused() {
    : > "$STUB_LOG"
    if "$workdir/libexec/root-lock" extra >/dev/null 2>&1; then fail "an argument was accepted"; fi
    [ ! -s "$STUB_LOG" ] || fail "a refused call reached the guard"
}

test_a_refusing_guard_keeps_root_unlocked
test_root_is_locked_after_the_guard_agreed
test_an_argument_is_refused
echo "root-lock: ok"

#!/usr/bin/env bash
# Tests that the bootstrap key only reads as retired when cryptsetup says that no slot accepts it: a failed
# or unreadable test is an error, never "retired".

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STATE=$PWD/mkosi.extra/usr/libexec/myosi/bootstrap-key-state
mkdir -p "$WORK/bin"
cat > "$WORK/bin/cryptsetup" << 'STUB'
#!/usr/bin/env bash
[ "$LC_ALL" = C ] || { echo "the answer is parsed, so the locale must be fixed" >&2; exit 9; }
[[ " $* " == *" --disable-external-tokens "* ]] || { echo "with token plugins the TPM2 slot answers for the key file" >&2; exit 9; }
printf '%s\n' "$STUB_ANSWER"
exit "$STUB_STATUS"
STUB
chmod +x "$WORK/bin/cryptsetup"
echo key > "$WORK/data.key"
export PATH=$WORK/bin:$PATH BOOTSTRAP_KEY=$WORK/data.key

assert_state() {
    local expected=$1 actual
    actual=$("$STATE" /dev/fake 2> /dev/null) || actual=error
    [ "$actual" = "$expected" ] || { echo "FAIL $2: expected '$expected', got '$actual'" >&2; exit 1; }
}

STUB_STATUS=0 STUB_ANSWER="Key slot 0 unlocked." assert_state "slot 0" "the key opens slot 0"
STUB_STATUS=0 STUB_ANSWER="Key slot 12 unlocked." assert_state "slot 12" "the key opens another slot"
STUB_STATUS=2 STUB_ANSWER="No key available with this passphrase." assert_state retired "no slot accepts the key"
STUB_STATUS=0 STUB_ANSWER="" assert_state error "an answer without a slot"
STUB_STATUS=4 STUB_ANSWER="Device /dev/fake does not exist or access denied." assert_state error "an unreadable device"
STUB_STATUS=1 STUB_ANSWER="" assert_state error "a failed test without an answer"
STUB_STATUS=127 STUB_ANSWER="" assert_state error "a missing tool"
rm "$WORK/data.key"
STUB_STATUS=2 STUB_ANSWER="" assert_state error "a missing key file"
echo "bootstrap-key-state: ok"

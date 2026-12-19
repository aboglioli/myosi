#!/usr/bin/env bash
# Tests that rollback picks the newest older image by version and skips exhausted and newer entries.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/entries" "$WORK/libexec"
cp mkosi.extra/usr/libexec/myosi/rollback "$WORK/libexec/rollback"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/libexec/esp-check"
cat > "$WORK/bin/bootctl" <<'STUB'
#!/usr/bin/env bash
echo "$*" > "$STUB_BOOTCTL"
STUB
chmod +x "$WORK/libexec/rollback" "$WORK/libexec/esp-check" "$WORK/bin/bootctl"
printf 'IMAGE_ID=demo\nVARIANT_ID=role\nIMAGE_VERSION=2026.12.10.01\n' > "$WORK/os-release"
export MYOSI_ALLOW_NON_ROOT=1 PATH="$WORK/bin:$PATH" ENTRY_DIR="$WORK/entries" OS_RELEASE="$WORK/os-release" STUB_BOOTCTL="$WORK/bootctl.out"

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

for entry in demo_2026.12.01.01_x86-64.efi demo_2026.12.05.01_x86-64.efi demo_2026.12.07.01_x86-64+0-3.efi \
    demo_2026.12.10.01_x86-64.efi demo_2026.12.12.01_x86-64+3.efi; do
    touch "$WORK/entries/$entry"
done
touch "$WORK/entries/demo-other_2026.12.09.01_x86-64.efi"

"$WORK/libexec/rollback" > /dev/null
assert_equal "set-oneshot demo_2026.12.05.01_x86-64.efi" "$(cat "$STUB_BOOTCTL")" "one-shot goes to the newest older good image"
"$WORK/libexec/rollback" pin > /dev/null
assert_equal "set-default demo_2026.12.05.01_x86-64.efi" "$(cat "$STUB_BOOTCTL")" "pin sets the default"
"$WORK/libexec/rollback" unpin > /dev/null
assert_equal "set-default " "$(cat "$STUB_BOOTCTL")" "unpin clears the default"

touch "$WORK/entries/demo_2026.12.06.01_x86-64+2-1.efi"
"$WORK/libexec/rollback" pin > /dev/null
assert_equal "set-default demo_2026.12.06.01_x86-64.efi" "$(cat "$STUB_BOOTCTL")" "an image on trial is named without its boot counter"
rm "$WORK/entries/demo_2026.12.06.01_x86-64+2-1.efi"

rm "$WORK/entries/demo_2026.12.05.01_x86-64.efi" "$WORK/entries/demo_2026.12.01.01_x86-64.efi"
if "$WORK/libexec/rollback" > /dev/null 2>&1; then
    echo "FAIL: nothing older should fail" >&2
    exit 1
fi
echo "rollback: ok"

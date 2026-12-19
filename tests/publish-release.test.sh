#!/usr/bin/env bash
# publish-release makes a release public only after GitHub holds every staged
# file with the staged content, and moves Latest only to the newest stable
# version. gh is replaced by a release kept in a directory.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly PUBLISH=$REPO/scripts/publish-release.sh
readonly TAG=2026.12.20.01

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
export STUB_RELEASE=$workdir/release STUB_LOG=$workdir/log STUB_PUBLISHED=$workdir/published
readonly STAGED=$workdir/staged

fail() {
    echo "publish-release: $*" >&2
    exit 1
}

# The release is a directory: its files are the assets, .draft and
# .prerelease are its flags. STUB_CORRUPT names an asset stored damaged,
# STUB_FAILS a gh subcommand that fails.
mkdir "$workdir/bin"
cat > "$workdir/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "$2" != "${STUB_FAILS:-}" ] || { echo "HTTP 502" >&2; exit 1; }
case "$1 $2" in
    'release view')
        [ -d "$STUB_RELEASE" ] || { echo "release not found" >&2; exit 1; }
        if [[ $* == *isDraft* ]]; then
            draft=false; prerelease=false
            [ ! -e "$STUB_RELEASE/.draft" ] || draft=true
            [ ! -e "$STUB_RELEASE/.prerelease" ] || prerelease=true
            echo "$draft $prerelease"
        else
            for asset in "$STUB_RELEASE"/*; do
                [ -e "$asset" ] || continue
                printf '%s  %s\n' "$(sha256sum < "$asset" | cut -d' ' -f1)" "$(basename "$asset")"
            done
        fi ;;
    'release create') mkdir "$STUB_RELEASE"; touch "$STUB_RELEASE/.draft" ;;
    'release upload')
        shift 3
        for file in "$@"; do
            [ -f "$file" ] || continue
            cp "$file" "$STUB_RELEASE/"
            [ "$(basename "$file")" != "${STUB_CORRUPT:-}" ] || echo damaged >> "$STUB_RELEASE/$(basename "$file")"
        done ;;
    'release list') cat "$STUB_PUBLISHED" ;;
    'release edit') rm -f "$STUB_RELEASE/.draft" ;;
esac
STUB
chmod +x "$workdir/bin/gh"
PATH=$workdir/bin:$PATH

reset_state() {
    rm -rf "$STUB_RELEASE" "$STAGED" "$STUB_LOG"
    mkdir "$STAGED"
    echo root > "$STAGED/myosi_${TAG}_x86-64.efi"
    echo sysext > "$STAGED/desktop_${TAG}_x86-64.raw"
    (cd "$STAGED" && sha256sum -- * > SHA256SUMS)
    printf '2026.12.01.01\n2026.11.15.01\n' > "$STUB_PUBLISHED"
}

test_a_new_release_is_a_draft_until_verified_then_latest() {
    reset_state
    "$PUBLISH" "$TAG" "$STAGED" >/dev/null
    [ ! -e "$STUB_RELEASE/.draft" ] || fail "the release was left as a draft"
    grep -Fxq "release create $TAG --draft --title $TAG --notes " "$STUB_LOG" || fail "the release was not created as a draft"
    grep -Fxq "release edit $TAG --draft=false --latest=true" "$STUB_LOG" || fail "the newest stable release did not become Latest"
    cmp -s "$STAGED/SHA256SUMS" "$STUB_RELEASE/SHA256SUMS" || fail "the manifest was not uploaded"
}

test_a_damaged_upload_is_never_published() {
    local name
    for name in "myosi_${TAG}_x86-64.efi" SHA256SUMS; do
        reset_state
        if STUB_CORRUPT=$name "$PUBLISH" "$TAG" "$STAGED" >/dev/null 2>&1; then fail "published with a damaged $name"; fi
        [ -e "$STUB_RELEASE/.draft" ] || fail "a release with a damaged $name left the draft state"
    done
}

test_an_older_version_does_not_become_latest() {
    reset_state
    echo 2026.12.25.01 >> "$STUB_PUBLISHED"
    "$PUBLISH" "$TAG" "$STAGED" >/dev/null
    grep -Fxq "release edit $TAG --draft=false --latest=false" "$STUB_LOG" || fail "an older version became Latest"
}

test_a_prerelease_draft_does_not_become_latest() {
    reset_state
    mkdir "$STUB_RELEASE"
    touch "$STUB_RELEASE/.draft" "$STUB_RELEASE/.prerelease"
    "$PUBLISH" "$TAG" "$STAGED" >/dev/null
    grep -Fxq "release edit $TAG --draft=false --latest=false" "$STUB_LOG" || fail "a prerelease became Latest"
    if grep -q 'release create' "$STUB_LOG"; then fail "an existing draft was created again"; fi
}

test_a_public_release_keeps_its_flags() {
    reset_state
    mkdir "$STUB_RELEASE"
    "$PUBLISH" "$TAG" "$STAGED" >/dev/null
    if grep -q 'release edit' "$STUB_LOG"; then fail "a public release was edited"; fi
    cmp -s "$STAGED/SHA256SUMS" "$STUB_RELEASE/SHA256SUMS" || fail "the files of a public release were not replaced"
}

test_an_outage_is_not_a_missing_release() {
    reset_state
    if STUB_FAILS=view "$PUBLISH" "$TAG" "$STAGED" >/dev/null 2>&1; then fail "went on although GitHub could not be asked"; fi
    if grep -q 'release create' "$STUB_LOG"; then fail "an outage was taken for a missing release"; fi
}

test_bad_input_reaches_nothing() {
    reset_state
    if "$PUBLISH" 'v1; id' "$STAGED" >/dev/null 2>&1; then fail "accepted a tag that is not a version"; fi
    echo changed > "$STAGED/desktop_${TAG}_x86-64.raw"
    if "$PUBLISH" "$TAG" "$STAGED" >/dev/null 2>&1; then fail "accepted files that do not match their manifest"; fi
    [ ! -e "$STUB_LOG" ] || fail "gh was called for refused input"
}

test_a_new_release_is_a_draft_until_verified_then_latest
test_a_damaged_upload_is_never_published
test_an_older_version_does_not_become_latest
test_a_prerelease_draft_does_not_become_latest
test_a_public_release_keeps_its_flags
test_an_outage_is_not_a_missing_release
test_bad_input_reaches_nothing
echo "publish-release: ok"

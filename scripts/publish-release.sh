#!/usr/bin/env bash
# Uploads the staged artifacts of a version to its GitHub Release and makes
# the release public only after GitHub holds every file with the staged
# content. Hosts update from the Latest release, so a release must never be
# public while it is incomplete, and Latest must never move to an older
# version or to a prerelease.
#
#   no release yet       created as a draft, filled, verified, published
#   a draft              filled, verified, published; its title, notes and
#                        prerelease flag are kept
#   already published    files are replaced and verified; nothing else changes
#
# Usage: publish-release.sh <tag> <directory>
#   <directory> holds the files to upload and their SHA256SUMS
# Environment: GH_TOKEN and GH_REPO, as gh reads them

set -euo pipefail
shopt -s inherit_errexit

die() {
    echo "publish-release: $*" >&2
    exit 1
}

# release_state <tag>: "missing", or "<draft|published> <prerelease|stable>";
# fails when GitHub cannot be asked, so an outage never reads as "missing".
release_state() {
    local tag=$1 answer
    if answer=$(gh release view "$tag" --json isDraft,isPrerelease --jq '"\(.isDraft) \(.isPrerelease)"' 2>&1); then
        case $answer in
            'true true') echo "draft prerelease" ;;
            'true false') echo "draft stable" ;;
            'false true') echo "published prerelease" ;;
            'false false') echo "published stable" ;;
            *) die "unexpected answer about release $tag: $answer" ;;
        esac
        return
    fi
    [[ $answer == *"release not found"* ]] || die "cannot read release $tag: $answer"
    echo missing
}

# require_uploaded <tag> <directory>: every line of the staged SHA256SUMS,
# and SHA256SUMS itself, is in the release with the same content.
require_uploaded() {
    local tag=$1 directory=$2 assets expected line
    assets=$(gh release view "$tag" --json assets --jq '.assets[] | "\(.digest // "" | ltrimstr("sha256:"))  \(.name)"') \
        || die "cannot list the files of release $tag"
    expected=$(cat "$directory/SHA256SUMS"; cd "$directory" && sha256sum SHA256SUMS)
    while IFS= read -r line; do
        grep --quiet --line-regexp --fixed-strings -- "$line" <<< "$assets" \
            || die "release $tag does not hold ${line#*  } with the staged content"
    done <<< "$expected"
}

# is_newest_stable <tag>: no published stable release is newer.
is_newest_stable() {
    local tag=$1 published
    published=$(gh release list --exclude-drafts --exclude-pre-releases --limit 1000 --json tagName --jq '.[].tagName') \
        || die "cannot list the releases"
    [ "$(printf '%s\n%s\n' "$published" "$tag" | sort --version-sort | tail -n 1)" = "$tag" ]
}

main() {
    local tag=${1:-} directory=${2:-} state latest=false
    [ "$#" -eq 2 ] || die "usage: publish-release.sh <tag> <directory>"
    [[ $tag =~ ^[0-9]{4}(\.[0-9]{2}){2}(\.[0-9]{2})?$ ]] || die "'$tag' is not a release tag"
    [ -s "$directory/SHA256SUMS" ] || die "$directory holds no SHA256SUMS"
    (cd "$directory" && sha256sum --check --quiet --strict SHA256SUMS) || die "the staged files do not match their SHA256SUMS"

    state=$(release_state "$tag")
    if [ "$state" = missing ]; then
        gh release create "$tag" --draft --title "$tag" --notes ""
        state="draft stable"
    fi
    gh release upload "$tag" "$directory"/* --clobber
    require_uploaded "$tag" "$directory"

    case $state in
        published*)
            echo "publish-release: $tag was already public; its files were replaced and verified."
            return
            ;;
        'draft stable')
            if is_newest_stable "$tag"; then latest=true; fi
            ;;
    esac
    gh release edit "$tag" --draft=false "--latest=$latest"
    echo "publish-release: $tag is public (latest: $latest)."
}

main "$@"

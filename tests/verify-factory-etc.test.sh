#!/usr/bin/env bash
# The factory /etc check accepts a clean tree and names each thing that must
# not ship: leftovers of the installation, generated secrets, a machine-id.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly VERIFY=$REPO/mkosi.shared/verify-factory-etc.sh

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
readonly FACTORY=$workdir/etc

fail() {
    echo "verify-factory-etc: $*" >&2
    exit 1
}

build_clean_tree() {
    rm -rf "$FACTORY"
    mkdir -p "$FACTORY/ssh" "$FACTORY/pki"
    echo uninitialized > "$FACTORY/machine-id"
    echo 'root:x:0:0::/root:/bin/bash' > "$FACTORY/passwd"
    echo 'Port 22' > "$FACTORY/ssh/sshd_config"
    echo '-----BEGIN CERTIFICATE-----' > "$FACTORY/pki/ca.crt"
}

assert_refused() {
    local expected=$1 output
    if output=$(bash "$VERIFY" "$FACTORY" 2>&1); then fail "accepted a tree with: $expected"; fi
    [[ $output == *"$expected"* ]] || fail "expected '$expected', got: $output"
}

test_a_clean_tree_passes() {
    build_clean_tree
    bash "$VERIFY" "$FACTORY" || fail "refused a clean tree"
    rm "$FACTORY/machine-id"
    bash "$VERIFY" "$FACTORY" || fail "refused a tree without a machine-id"
}

test_each_leftover_is_named() {
    local name
    for name in passwd- shadow- group- gshadow- subuid- subgid- .pwd.lock brlapi.key; do
        build_clean_tree
        touch "$FACTORY/$name"
        assert_refused "$name was left by the installation"
    done
}

test_generated_secrets_are_named() {
    build_clean_tree
    echo '-----BEGIN OPENSSH PRIVATE KEY-----' > "$FACTORY/pki/host.key"
    assert_refused "pki/host.key holds a private key"
    build_clean_tree
    echo 'ssh-ed25519 AAAA' > "$FACTORY/ssh/ssh_host_ed25519_key.pub"
    assert_refused "ssh/ssh_host_ed25519_key.pub is a host key"
}

test_a_set_machine_id_is_refused() {
    build_clean_tree
    echo 0123456789abcdef0123456789abcdef > "$FACTORY/machine-id"
    assert_refused "machine-id is set"
}

test_a_missing_tree_is_refused() {
    rm -rf "$FACTORY"
    if bash "$VERIFY" "$FACTORY" >/dev/null 2>&1; then fail "accepted a missing tree"; fi
}

test_a_clean_tree_passes
test_each_leftover_is_named
test_generated_secrets_are_named
test_a_set_machine_id_is_refused
test_a_missing_tree_is_refused
echo "verify-factory-etc: ok"

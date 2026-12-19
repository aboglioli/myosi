#!/usr/bin/env bash
# user-create writes the record user-provision reads, and refuses input that
# is not a user name, a storage mode or a number. user-forget removes only
# the record. The provisioner is replaced: it needs root and real accounts.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
readonly LIBEXEC=$workdir/libexec
export MYOSI_USERS_DIR=$workdir/users
export MYOSI_ALLOW_NON_ROOT=1

fail() {
    echo "user-create: $*" >&2
    exit 1
}

install_commands() {
    mkdir -p "$LIBEXEC" "$workdir/bin"
    cp "$REPO"/mkosi.extra/usr/libexec/myosi/{lib.sh,user-create,user-forget} "$LIBEXEC/"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s/provisioned"\n' "$workdir" > "$LIBEXEC/user-provision"
    # No account of the tests is a homed one.
    printf '#!/usr/bin/env bash\nexit 1\n' > "$workdir/bin/homectl"
    chmod +x "$LIBEXEC/user-provision" "$workdir/bin/homectl"
    PATH=$workdir/bin:$PATH
}

reset_state() {
    rm -rf "$MYOSI_USERS_DIR" "$workdir/provisioned"
}

test_a_classic_record_holds_only_what_was_given() {
    reset_state
    "$LIBEXEC/user-create" alice >/dev/null
    jq -e '.userName == "alice" and .homeDirectory == "/home/alice" and (has("uid") | not)
           and (has("service") | not) and (has("memberOf") | not)' "$MYOSI_USERS_DIR/alice.user" >/dev/null \
        || fail "unexpected classic record: $(cat "$MYOSI_USERS_DIR/alice.user")"
    [ "$(cat "$workdir/provisioned")" = "--storage=classic"$'\n'alice ] || fail "the provisioner was not called for alice"
}

test_a_homed_record_carries_every_field() {
    reset_state
    "$LIBEXEC/user-create" bob homed 1000 'wheel,,video' /bin/bash "Bob O'Neil \$(id)" >/dev/null
    jq -e '.uid == 1000 and .gid == 1000 and .memberOf == ["wheel", "video"] and .shell == "/bin/bash"
           and .realName == "Bob O'"'"'Neil $(id)" and .service == "io.systemd.Home"' "$MYOSI_USERS_DIR/bob.user" >/dev/null \
        || fail "unexpected homed record: $(cat "$MYOSI_USERS_DIR/bob.user")"
}

test_bad_input_writes_nothing() {
    local -a arguments
    reset_state
    for arguments in "Bad" "a;b" "../x" "carol nowhere" "carol classic 12x" "carol classic 1 a b c d"; do
        # shellcheck disable=SC2086 # each case is a list of arguments
        if "$LIBEXEC/user-create" $arguments >/dev/null 2>&1; then fail "accepted: $arguments"; fi
    done
    if "$LIBEXEC/user-create" >/dev/null 2>&1; then fail "accepted no name"; fi
    [ ! -e "$MYOSI_USERS_DIR" ] || [ -z "$(ls -A "$MYOSI_USERS_DIR")" ] || fail "a refused call left a record"
    [ ! -e "$workdir/provisioned" ] || fail "a refused call reached the provisioner"
}

test_an_existing_record_is_kept() {
    reset_state
    "$LIBEXEC/user-create" dave >/dev/null
    cp "$MYOSI_USERS_DIR/dave.user" "$workdir/before"
    if "$LIBEXEC/user-create" dave homed >/dev/null 2>&1; then fail "replaced an existing record"; fi
    cmp -s "$workdir/before" "$MYOSI_USERS_DIR/dave.user" || fail "the existing record changed"
}

test_forget_removes_only_the_named_record() {
    reset_state
    "$LIBEXEC/user-create" erin >/dev/null
    "$LIBEXEC/user-create" frank >/dev/null
    "$LIBEXEC/user-forget" erin >/dev/null
    [ ! -e "$MYOSI_USERS_DIR/erin.user" ] || fail "the record is still there"
    [ -e "$MYOSI_USERS_DIR/frank.user" ] || fail "another record was removed"
    if "$LIBEXEC/user-forget" '../users/frank' >/dev/null 2>&1; then fail "accepted a path as a name"; fi
    if "$LIBEXEC/user-forget" erin >/dev/null 2>&1; then fail "forgot a user that has no record"; fi
    [ -e "$MYOSI_USERS_DIR/frank.user" ] || fail "a refused call removed a record"
}

install_commands
test_a_classic_record_holds_only_what_was_given
test_a_homed_record_carries_every_field
test_bad_input_writes_nothing
test_an_existing_record_is_kept
test_forget_removes_only_the_named_record
echo "user-create: ok"

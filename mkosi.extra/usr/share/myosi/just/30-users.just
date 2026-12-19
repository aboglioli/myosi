# User management.
#
# Creating a user cannot happen at BUILD time: /home lives on the data-luks
# pool, and systemd-repart only creates that pool the first time the image
# boots. So there is nothing to bake into the image — unlike mybox, which is a
# container and can take its user from env vars at start.
#
# Nor from a credential: home.create.<name> and sysusers.extra were both
# tried and rejected — see credentials/README.md. These recipes are the only
# way a user is created; a staged SSH key is what makes them reachable on a
# headless host.
#
# The split: these recipes are the operator action, myosi-users.service is
# the upkeep. Creation is one-shot; group membership, subuid ranges and
# linger are re-applied on every boot, so a group that only appears when a
# sysext is merged still lands on the user later.

# storage=homed gives a workstation a per-user LUKS home that unlocks at
# login. The default, classic, gives a server a plain home on the pool with
# linger on, so rootless quadlets start at boot.
#
# Create a user (storage=classic|homed)
[group('users')]
user-create name storage="classic" uid="" groups="" shell="" realname="":
    @/usr/libexec/myosi/user-create "$@"

# Show every declared user and what actually landed on the host.
[group('users')]
user-list:
    #!/usr/bin/env bash
    set -uo pipefail
    printf '%-12s %-8s %-7s %-22s %s\n' NAME STORAGE UID SUBUID GROUPS
    shopt -s nullglob
    seen=" "
    for f in /etc/myosi/users/*.user /usr/share/myosi/users/*.user; do
        name=${f##*/}; name=${name%.user}
        case "$seen" in *" $name "*) continue ;; esac
        seen="$seen$name "
        if homectl inspect "$name" >/dev/null 2>&1; then storage=homed
        elif getent passwd "$name" >/dev/null 2>&1;  then storage=classic
        else storage='(absent)'; fi
        printf '%-12s %-8s %-7s %-22s %s\n' \
            "$name" "$storage" \
            "$(id -u "$name" 2>/dev/null || echo -)" \
            "$(grep "^${name}:" /etc/subuid 2>/dev/null | cut -d: -f2,3 || echo -)" \
            "$(id -nG "$name" 2>/dev/null || echo -)"
    done
    # `if`, not `[ ... ] && echo`: as the recipe's last statement a failing
    # test makes just report the whole recipe as failed.
    if [ "$seen" = " " ]; then echo "(no identities declared)"; fi

# Drops the identity so the boot sweep no longer re-applies it. The account,
# its home and its data are left alone — removing those is deliberately a
# separate, manual act.
#
# Stop managing a user (keeps the account)
[group('users')]
user-forget name:
    @/usr/libexec/myosi/user-forget "$@"

# Lock root, once an administrator can log in and use sudo. Run it with sudo from that account.
[group('users')]
root-lock:
    @/usr/libexec/myosi/root-lock

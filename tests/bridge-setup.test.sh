#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp mkosi.extra/usr/libexec/myosi/{bridge-setup,lib.sh} "$work/"
export MYOSI_ALLOW_NON_ROOT=1 PATH=$work:$PATH STATE_DIR=$work/state LOG=$work/log UPLINK_TIMEOUT=1 OLD=11111111-1111-1111-1111-111111111111
cat > "$work/nmcli" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$*" in
    '-g GENERAL.CON-UUID device show lo')
        if grep -Fxq "con up uuid $OLD" "$LOG" && [ "${FAIL:-}" != wrong-profile ]; then echo "$OLD"; else echo "${PORT:-$OLD}"; fi ;;
    '-g GENERAL.CON-UUID device show br0') echo "$MASTER" ;;
    *'--get-values ipv4.method '*) echo manual ;;
    *'--get-values ipv4.addresses '*) echo 192.0.2.10/24 ;;
    *'--get-values ipv6.method '*) echo auto ;;
    "con up uuid $OLD") [ "${FAIL:-}" != restore ] ;;
esac
STUB
cat > "$work/ip" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    'link show br0') exit 1 ;;
    '-o addr show dev br0 scope global'*)
        if [ "$#" = 7 ] && [ -z "${ONLY6:-}" ]; then
            if [ "${FAIL:-}" = address ]; then echo '1: br0 inet 192.0.2.20/24'; else echo '1: br0 inet 192.0.2.10/24'; fi
        fi
        case ${FAIL:-} in
            autoconf) ;;
            unrelated) if [ "${9:-}" != 2001:db8::a/64 ]; then echo '1: br0 inet6 fd00::b/64 scope global dynamic noprefixroute'; fi ;;
            *) echo "1: br0 inet6 2001:db8::b/64 scope global dynamic ${FAIL:-} noprefixroute" ;;
        esac ;;
    '-o addr show dev lo scope global'*)
        if [ -z "${ONLY6:-}" ]; then echo '2: lo inet 192.0.2.10/24'; fi
        echo '2: lo inet6 2001:db8::a/64 scope global dynamic noprefixroute' ;;
    '-4 route show default dev '*) if [ -z "${ONLY6:-}" ]; then echo default; fi ;;
    '-6 route show default dev '*) if [ "${FAIL:-}:$6" != route6:br0 ]; then echo default; fi ;;
esac
STUB
cat > "$work/busctl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
[ "$5" != "${FAIL:-}" ] || exit 1
if [ "$5" = CheckpointCreate ]; then echo 'o "/org/freedesktop/NetworkManager/Checkpoint/7"'; fi
STUB
chmod +x "$work"/*
state=$STATE_DIR/bridge-br0.uplink
refused() {
    : > "$LOG"
    if bridge-setup "$@" >/dev/null 2>&1; then echo "Unexpected success: $*"; exit 1; fi
}
refused create '--name=br0;bad'
refused delete
FAIL=CheckpointCreate refused create --iface=lo
if grep -q 'con add' "$LOG"; then exit 1; fi
for failure in address autoconf tentative dadfailed deprecated temporary unrelated route6 CheckpointDestroy; do
    FAIL=$failure refused create --iface=lo
    grep -q CheckpointRollback "$LOG"
    [ ! -e "$state" ]
done
: > "$LOG"
bridge-setup create --iface=lo
read -r old MASTER PORT iface < "$state"
export MASTER PORT
[ "$old:$iface" = "$OLD:lo" ]
grep -Fxq "connection modify uuid $MASTER ipv4.method manual ipv4.addresses 192.0.2.10/24 ipv6.method auto" "$LOG"
grep -q CheckpointDestroy "$LOG"
MASTER=unrelated refused delete
if grep -q 'con delete' "$LOG"; then exit 1; fi
for failure in restore wrong-profile CheckpointDestroy; do
    FAIL=$failure refused delete
    grep -q CheckpointRollback "$LOG"
    [ -s "$state" ]
done
: > "$LOG"
bridge-setup delete
grep -Fxq "con up uuid $OLD" "$LOG"
grep -Fxq "con delete uuid $PORT uuid $MASTER" "$LOG"
[ ! -e "$state" ]
export ONLY6=yes PORT=
: > "$LOG"
bridge-setup create --iface=lo
read -r old MASTER PORT iface < "$state"
bridge-setup delete
[ ! -e "$state" ]
echo 'bridge-setup: ok'

#!/usr/bin/env bash
# user-guard lets root be locked only when the administrator who asks could
# log in afterwards, and treats a failed lookup as an error. The account tools
# are replaced: no real account is read or changed.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

GUARD=$PWD/mkosi.extra/usr/libexec/myosi/user-guard
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin" "$WORK/etc"
export ROOT=$WORK
printf '%032d\n' 1 > "$ROOT/etc/machine-id"

stub() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$WORK/bin/$1"
    chmod +x "$WORK/bin/$1"
}

# shellcheck disable=SC2016
stub getent 'if [ "$1" = -s ]; then shift 2; [ "$2" != jane ] || exit 2; fi
case $1 in
    group) [ -z "${FAIL_GROUP:-}" ] || exit 2; echo "wheel:x:10:${WHEEL:-}" ;;
    passwd) shell=/bin/bash; [ "$2" != "${NOLOGIN:-}" ] || shell=/usr/sbin/nologin; echo "$2:x:1000:1000::/home/$2:$shell" ;;
esac'
# shellcheck disable=SC2016
stub passwd 'user=${@: -1}; var=LOCKED_$user; if [ -n "${!var:-}" ]; then echo "$user L"; else echo "$user P"; fi'
# shellcheck disable=SC2016
stub chage '[ -z "${FAIL_EXPIRY:-}" ] || exit 2; echo "Account expires: never"'
stub id 'echo wheel'
# shellcheck disable=SC2016
stub userdbctl '[ -z "${FAIL_USERDB:-}" ] || exit 1; if [ -n "${EXTRA:-}" ]; then echo "{\"group\":\"wheel\",\"user\":\"jane\"}"; fi'
# shellcheck disable=SC2016
stub homectl 'printf "{\"userName\":\"jane\",\"shell\":\"${HOME_SHELL:-/bin/bash}\",\"binding\":{\"%032d\":{\"storage\":\"luks\"}},\"status\":{\"%032d\":{\"state\":\"%s\"}},\"locked\":%s,\"privileged\":{\"hashedPassword\":[\"\$fixture\"]}}\n" 1 1 "${HOME_STATE:-inactive}" "${HOME_LOCKED:-false}"'

run() { PATH="$WORK/bin:$PATH" "$GUARD" "$@" 2> "$WORK/err"; }
expect_ok() { run "$@" || { echo "FAIL: $* was refused: $(cat "$WORK/err")" >&2; exit 1; }; }
expect_refused() { ! run "$@" || { echo "FAIL: $* was accepted" >&2; exit 1; }; }


export WHEEL=alice,bob


SUDO_USER=alice expect_ok can-lock-root
SUDO_USER='' expect_refused can-lock-root
SUDO_USER=root expect_refused can-lock-root
SUDO_USER=carol expect_refused can-lock-root
WHEEL=alice,bob LOCKED_bob=1 SUDO_USER=bob expect_refused can-lock-root
WHEEL=alice LOCKED_alice=1 SUDO_USER=alice expect_refused can-lock-root
WHEEL=alice NOLOGIN=alice SUDO_USER=alice expect_refused can-lock-root
WHEEL='' SUDO_USER=alice expect_refused can-lock-root
[ "$(WHEEL=alice,bob LOCKED_bob=1 PATH="$WORK/bin:$PATH" "$GUARD" administrators)" = alice ] || { echo "FAIL: administrators" >&2; exit 1; }
FAIL_GROUP=1 SUDO_USER=alice expect_refused can-lock-root
FAIL_EXPIRY=1 SUDO_USER=alice expect_refused can-lock-root
FAIL_USERDB=1 SUDO_USER=alice expect_refused can-lock-root
WHEEL='' EXTRA=yes HOME_SHELL=/usr/sbin/nologin SUDO_USER=jane expect_refused can-lock-root
WHEEL='' EXTRA=yes HOME_STATE=absent SUDO_USER=jane expect_refused can-lock-root
WHEEL='' EXTRA=yes HOME_LOCKED=true SUDO_USER=jane expect_refused can-lock-root
expect_refused unknown
expect_refused can-lock-root extra
WHEEL='' EXTRA=yes SUDO_USER=jane expect_ok can-lock-root
WHEEL='' EXTRA=yes HOME_STATE=dirty SUDO_USER=jane expect_ok can-lock-root
echo "user-guard: ok"

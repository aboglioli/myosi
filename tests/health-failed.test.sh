#!/usr/bin/env bash
# Tests that an unhealthy boot restarts the machine only when the host opted in and the image is on trial.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
cat > "$WORK/bin/systemctl" << 'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
STUB
chmod +x "$WORK/bin/systemctl"
export PATH=$WORK/bin:$PATH STUB_LOG=$WORK/log OPT_IN_FILE=$WORK/opt-in TRIAL_VARIABLE=$WORK/trial REBOOT_DELAY_SECONDS=0
FAILED=mkosi.extra/usr/libexec/myosi/health-failed

restarts() {
    : > "$WORK/log"
    "$FAILED" > /dev/null
    grep --count --line-regexp reboot "$WORK/log" || true
}

[ "$(restarts)" -eq 0 ] || { echo "FAIL: restarted without opt-in and without a trial" >&2; exit 1; }
touch "$WORK/opt-in"
[ "$(restarts)" -eq 0 ] || { echo "FAIL: restarted an image that is not on trial" >&2; exit 1; }
rm "$WORK/opt-in"
touch "$WORK/trial"
[ "$(restarts)" -eq 0 ] || { echo "FAIL: restarted a host that did not opt in" >&2; exit 1; }
touch "$WORK/opt-in"
[ "$(restarts)" -eq 1 ] || { echo "FAIL: a host that opted in was not restarted during a trial" >&2; exit 1; }
echo "health-failed: ok"

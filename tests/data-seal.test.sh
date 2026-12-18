#!/usr/bin/env bash
# Tests sealing with a passphrase against a real LUKS file, through a terminal as an owner would type it:
# the bootstrap key is only removed once the passphrase and the recovery key each open the volume, an
# interrupted run is finished by the next one, the passphrase is enrolled exactly as typed, and the sealed
# state is reported without a TPM2 slot.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# The spaces around it are part of the passphrase.
readonly PASSPHRASE='  correct horse  '
readonly VOLUME=$WORK/volume.img
mkdir -p "$WORK/bin" "$WORK/libexec"
cp mkosi.extra/usr/libexec/myosi/{data-seal,bootstrap-key-state} "$WORK/libexec/"
cat > "$WORK/libexec/data-device" << STUB
#!/usr/bin/env bash
echo "$VOLUME"
STUB
cat > "$WORK/bin/id" << 'STUB'
#!/usr/bin/env bash
echo 0
STUB
chmod +x "$WORK"/bin/* "$WORK"/libexec/*
printf bootstrap > "$WORK/data.key"
export PATH=$WORK/bin:$PATH BOOTSTRAP_KEY=$WORK/data.key
SEAL=$WORK/libexec/data-seal

fail() { echo "FAIL: $*" >&2; exit 1; }

new_volume() {
    rm -f "$VOLUME"
    truncate --size=32M "$VOLUME"
    cryptsetup luksFormat --type luks2 --batch-mode --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file "$BOOTSTRAP_KEY" "$VOLUME"
}

# typed [<pattern> <reply>]...: runs data-seal --passphrase in a terminal and types each reply when its
# pattern appears. A reply of \1 types the first group of the match. Exits with the status of data-seal, and
# leaves the number of questions it answered in $WORK/answered. What is typed and shown is recorded nowhere.
typed() {
    python3 - "$SEAL" "$WORK/answered" "$@" << 'PYTHON'
import os, pty, re, select, signal, sys, time

seal, answered, answers = sys.argv[1], sys.argv[2], sys.argv[3:]
deadline = time.monotonic() + 120
pid, terminal = pty.fork()
if pid == 0:
    os.execv(seal, [seal, "--passphrase"])
seen = ""
def read_more():
    global seen
    if not select.select([terminal], [], [], max(0, deadline - time.monotonic()))[0]:
        os.kill(pid, signal.SIGKILL)
        sys.exit("data-seal did not finish in time")
    try:
        data = os.read(terminal, 4096)
    except OSError:
        data = b""
    seen += data.decode(errors="replace")
    return bool(data)
count = 0
for pattern, reply in zip(answers[::2], answers[1::2]):
    while not (match := re.search(pattern, seen)):
        if not read_more():
            break
    if not match:
        break
    seen = seen[match.end():]
    os.write(terminal, (match.expand(reply) + "\n").encode())
    count += 1
while read_more():
    pass
with open(answered, "w") as record:
    record.write(f"{count}\n")
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PYTHON
}

opens() {
    printf '%s' "$1" | cryptsetup open --test-passphrase --disable-external-tokens --key-file - "$VOLUME" 2> /dev/null
}

state() {
    "$WORK/libexec/bootstrap-key-state" "$VOLUME"
}

new_volume
if "$SEAL" --passphrase < /dev/null 2> /dev/null; then fail "sealed without a terminal"; fi
if "$SEAL" --check > /dev/null 2>&1; then fail "a volume the bootstrap key opens was reported as sealed"; fi
if "$SEAL" --passphrase --check > /dev/null 2>&1; then fail "two modes were accepted"; fi

typed 'asked at every boot: ' "$PASSPHRASE" 'Repeat it: ' "other" && fail "sealed with two different passphrases"
[ "$(state)" = "slot 0" ] || fail "the bootstrap key was removed although the passphrases differed"
if opens other || opens "$PASSPHRASE"; then fail "a passphrase that was not confirmed was enrolled"; fi

typed 'asked at every boot: ' "$PASSPHRASE" 'Repeat it: ' "$PASSPHRASE" "Type 'stored'[^:]*: " no \
    && fail "sealed although the recovery key was not confirmed as stored"
[ "$(state)" = "slot 0" ] || fail "the bootstrap key was removed before the recovery key was stored"

typed 'asked at every boot: ' "$PASSPHRASE" 'press Enter to replace it[^:]*: ' "" \
    '(?s)Recovery key, shown once:\s+(\S+).*Type .stored.[^:]*: ' stored || fail "an interrupted run was not finished by the next one"
[ "$(cat "$WORK/answered")" = 3 ] || fail "the passphrase of the interrupted run was not recognized as enrolled"
[ "$(state)" = retired ] || fail "the bootstrap key still opens the sealed volume"
opens "$PASSPHRASE" || fail "the passphrase does not open the sealed volume as it was typed"
if opens 'correct horse'; then fail "the passphrase was enrolled without the spaces around it"; fi
[ "$(LC_ALL=C systemd-cryptenroll "$VOLUME" | awk '$2 == "recovery"' | wc -l)" -eq 1 ] || fail "the unconfirmed recovery key was left enrolled"

output=$("$SEAL" --check) || fail "a volume sealed with a passphrase was reported as unsealed"
[[ $output == *"passphrase and recovery enrolled"*"without a TPM2 slot"* ]] || fail "the check does not name the passphrase mode: $output"

new_volume
typed 'asked at every boot: ' "" && fail "sealed with an empty passphrase"
typed 'asked at every boot: ' "   " && fail "sealed with a passphrase of spaces only"
typed 'asked at every boot: ' bootstrap && fail "the bootstrap key was accepted as the passphrase"
[ "$(state)" = "slot 0" ] || fail "a refused passphrase changed the volume"
echo "data-seal: ok"

# Report the security state of this host; non-zero while anything needs attention.
[group('security')]
security-check:
    @/usr/libexec/myosi/security-check

# Replace the public bootstrap key of the data volume with a TPM2 slot (or
# `--passphrase`) and a recovery key. `--check` only reports.
[group('security')]
data-seal *mode:
    @/usr/libexec/myosi/data-seal "$@"

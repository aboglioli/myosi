# Error reporting for scripts. Source it; do not execute it.

die() {
    printf '%s\n' "$*" >&2
    return 1
}

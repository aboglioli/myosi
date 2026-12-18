#!/usr/bin/env bash
# The myosi wrapper hands recipe arguments to the recipe as positional
# parameters: a value full of shell syntax arrives as one argument and
# nothing in it runs.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly WRAPPER=$REPO/mkosi.extra/usr/local/bin/myosi

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

fail() {
    echo "operator-wrapper: $*" >&2
    exit 1
}

mkdir "$workdir/just"
cat > "$workdir/just/10-probe.just" <<'MODULE'
probe *args:
    @printf '<%s>\n' "$@"
MODULE

run_wrapper() {
    MYOSI_JUST_DIR="$workdir/just" MYOSI_RUN_JUSTFILE="$workdir/run/justfile" "$WRAPPER" "$@"
}

test_a_hostile_argument_arrives_as_one_argument_and_runs_nothing() {
    local hostile="a b'; touch $workdir/executed; echo '" output
    output=$(run_wrapper probe "$hostile" second)
    [ "$output" = "<$hostile>"$'\n''<second>' ] || fail "arguments were changed on the way: $output"
    [ ! -e "$workdir/executed" ] || fail "an argument was run as a command"
}

test_no_recipe_lists_the_recipes() {
    local output
    output=$(run_wrapper)
    [[ $output == *probe* ]] || fail "the recipe list does not show the module's recipe: $output"
}

test_a_hostile_argument_arrives_as_one_argument_and_runs_nothing
test_no_recipe_lists_the_recipes
echo "operator-wrapper: ok"

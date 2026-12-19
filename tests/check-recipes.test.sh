#!/usr/bin/env bash
# check-recipes refuses a recipe that splices one of its parameters into its
# shell text, in every spelling, and accepts the same name where it is not a
# parameter of that recipe.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
readonly MODULE=$workdir/mkosi.extra/usr/share/myosi/just/10-probe.just

fail() {
    echo "check-recipes: $*" >&2
    exit 1
}

mkdir -p "$(dirname "$MODULE")" "$workdir/mkosi.profiles"
printf 'default:\n    @true\n' > "$workdir/justfile"

check() {
    (cd "$workdir" && "$REPO/scripts/check/check-recipes.sh") >/dev/null 2>&1
}

test_positional_parameters_pass() {
    printf 'show name:\n    #!/usr/bin/env bash\n\n    echo "$1"\n\nother:\n    echo {{ invocation_directory() }}\n' > "$MODULE"
    check || fail "refused a recipe that passes its parameter positionally"
}

test_every_spelling_of_a_spliced_parameter_is_refused() {
    local spelling
    for spelling in '{{name}}' '{{ name }}' '{{ name  }}' '{{name + "x"}}' '{{quote(name)}}'; do
        printf 'show name:\n    #!/usr/bin/env bash\n\n    echo %s\n' "$spelling" > "$MODULE"
        if check; then fail "accepted $spelling after a blank line"; fi
    done
}

test_a_name_of_another_recipe_is_not_a_parameter() {
    printf 'NAME := "x"\n\nshow name:\n    echo "$1"\n\nother:\n    echo {{NAME}} {{ justfile_directory() }}\n' > "$MODULE"
    check || fail "refused a variable that is not a parameter of its recipe"
}

test_positional_parameters_pass
test_every_spelling_of_a_spliced_parameter_is_refused
test_a_name_of_another_recipe_is_not_a_parameter
echo "check-recipes: ok"

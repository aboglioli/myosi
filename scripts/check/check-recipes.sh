#!/usr/bin/env bash
# Checks the recipes without running any: the operator recipes of the base
# and of every profile must parse together as the one justfile `myosi` builds
# from them, and no recipe may splice one of its parameters into its shell
# text, where a value with a quote or a semicolon would run as a command.
# Parameters are passed as "$1" or "$@" instead.
#
# Usage: check-recipes.sh    (from the repository root; needs just)

set -euo pipefail

failures=0

fail() {
    echo "check: $*" >&2
    failures=$((failures + 1))
}

operator_modules() {
    find mkosi.extra mkosi.profiles -path '*/usr/share/myosi/just/*.just' | sort
}

# spliced_parameters <justfile>: lines of recipe bodies that interpolate a parameter of their recipe,
# alone or inside an expression. A recipe ends at the next line that is not indented; blank lines are part of it.
spliced_parameters() {
    awk '
        /^[^ \t#]/ { delete parameters }
        /^@?[a-zA-Z_][a-zA-Z0-9_-]*( [^:]*)?:/ {
            header = $0; sub(/:.*/, "", header)
            count = split(header, words, " ")
            for (i = 2; i <= count; i++) { name = words[i]; gsub(/^[*+$]+/, "", name); sub(/=.*/, "", name); parameters[name] = 1 }
            next
        }
        /^[ \t]/ {
            line = $0
            while (match(line, /\{\{[^}]*\}\}/)) {
                expression = substr(line, RSTART + 2, RLENGTH - 4)
                for (name in parameters) if (expression ~ ("(^|[^a-zA-Z0-9_-])" name "($|[^a-zA-Z0-9_-])")) print FILENAME ": " $0
                line = substr(line, RSTART + RLENGTH)
            }
        }
    ' "$1"
}

main() {
    local combined module modules spliced
    combined=$(mktemp --suffix=.just)
    # shellcheck disable=SC2064 # the file is known now and must not change
    trap "rm -f -- '$combined'" EXIT
    modules=$(operator_modules)
    [ -n "$modules" ] || fail "no operator recipes found"
    printf 'set positional-arguments\n\ndefault:\n    @true\n\n' > "$combined"
    while IFS= read -r module; do
        printf 'import "%s"\n' "$(realpath "$module")" >> "$combined"
    done <<< "$modules"
    just --justfile "$combined" --summary > /dev/null || fail "the operator recipes do not parse together"
    while IFS= read -r module; do
        spliced=$(spliced_parameters "$module")
        [ -z "$spliced" ] || fail "a parameter is spliced into shell text, pass it as \"\$1\": $spliced"
    done <<< "$modules"$'\n'justfile
    [ "$failures" -eq 0 ]
}

main "$@"

#!/bin/sh
# Validate the README commands without invoking Docker or a registry.
set -eu

awk '
    BEGIN {
        runtime = "clamav/tests/runtime.sh"
        registry = "clamav/tests/registry.sh"
    }
    function fail(message) {
        print FILENAME ": " message > "/dev/stderr"
        failed = 1
        exit 1
    }
    $0 == "```sh" { in_example = 1; example = ""; continued = 0; next }
    in_example && $0 == "```" {
        in_example = 0
        sub(/^[[:space:]]+/, "", example)
        sub(/[[:space:]]+$/, "", example)
        count = split(example, words, /[[:space:]]+/)
        command = words[1]
        if (command != runtime && command != registry) next
        if (continued || index(example, "\n")) fail(command " must be one shell command")
        if (command == runtime && count != 3 && count != 5) fail(command " requires two or four image arguments")
        first_image = 2
        if (command == registry) {
            if (count < 3 || words[2] !~ /^linux\/[[:alnum:]_]+(,linux\/[[:alnum:]_]+)*$/) {
                fail(command " requires a platform list and at least one image tag")
            }
            first_image = 3
        }
        for (i = first_image; i <= count; i++) {
            if (words[i] !~ /^[[:alnum:]][[:alnum:]._\/:-]*:[[:alnum:]_][[:alnum:]._-]*$/) {
                fail(command " has an invalid image tag argument: " words[i])
            }
        }
        seen[command] = 1
        next
    }
    in_example {
        if (example != "" && !continued) example = example "\n"
        continued = sub(/\\$/, "")
        example = example $0
    }
    END {
        if (!failed && (!seen[runtime] || !seen[registry])) fail("missing runtime or registry shell example")
    }
' "${1:-$(dirname "$0")/README.md}"

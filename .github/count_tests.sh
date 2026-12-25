#!/bin/bash
# Compares the tests that exist with the tests that ran, and names the skipped ones.
#   count_tests.sh <output of "swift test list"> <output of "swift test"> [<more test output> ...]
# XCTest counts a skipped test as executed and still says "0 failures". Here it is never counted as passed.
# Fails when a test failed, when a test did not run, and when nothing ran.
set -u
list="$1"; shift
exist=$(tr -d '\r' < "$list" | grep -E '^[A-Za-z0-9_]+\.[A-Za-z0-9_]+/[A-Za-z0-9_]+' | sed -E 's/^[^.]*\.//; s#/#.#; s/\(\)$//' | sort -u)
# "Test Case 'Class.name' passed (0.1 seconds)"
results=$(cat "$@" | tr -d '\r' | sed -nE "s/^.*Test Case '([^']+)' (passed|failed|skipped) .*$/\2 \1/p" | sort -u)
of() { echo "$results" | sed -n "s/^$1 //p"; }
number() { grep -c . || true; }
passed=$(of passed) failed=$(of failed) skipped=$(of skipped)
missing=$(comm -23 <(echo "$exist") <(echo "$results" | cut -d' ' -f2 | sort -u) | grep . || true)
echo "Core tests: $(echo "$exist" | number) exist, $(echo "$passed" | number) passed, $(echo "$failed" | number) failed, $(echo "$skipped" | number) skipped, $(echo "$missing" | number) without a result."
[ -z "$failed" ] || printf '\nFailed:\n%s\n' "$(echo "$failed" | sed 's/^/- /')"
[ -z "$skipped" ] || printf '\nSkipped, not tested:\n%s\n' "$(echo "$skipped" | sed 's/^/- /')"
[ -z "$missing" ] || printf '\nNo result, the run may have crashed:\n%s\n' "$(echo "$missing" | sed 's/^/- /')"
[ -n "$passed" ] && [ -z "$failed" ] && [ -z "$missing" ]

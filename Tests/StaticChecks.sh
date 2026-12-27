#!/bin/bash
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
for pair in "BadGraph:cycle" "Missing:missing" "Duplicate:duplicate" "DuplicateStandalone:duplicate"; do
    name="${pair%:*}"
    expected="${pair#*:}"
    result=$("$1" "Tests/Fixtures/$name.swift.txt" 2>&1) && exit 1
    grep -q "$expected" <<<"$result" || { echo "$result"; exit 1; }
    if [ "$name" = BadGraph ]; then grep -q 'duplicate route' <<<"$result"; fi
done
echo 'PASS: invalid registration graphs rejected'

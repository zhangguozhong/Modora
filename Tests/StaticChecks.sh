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
# 两个提供者分别合法，合并业务源码后固定路径被动态占位符覆盖。
pair=$(mktemp -d)
trap 'rm -rf "$pair"' EXIT
echo '@DeepLink("/orders/:id") struct A {let id:Int}' > "$pair/A.swift"
echo '@DeepLinkProvider enum B { @DeepLink("/orders/detail") static func show()->A { A(id:1) } }' > "$pair/B.swift"
result=$("$1" "$pair/A.swift" "$pair/B.swift" 2>&1) && exit 1
grep -q 'ambiguous DeepLink' <<<"$result" || { echo "$result"; exit 1; }
echo 'PASS: ambiguous DeepLink declarations rejected'
# 入站路径的静态约束必须与运行时一致。插值模板只报告未核实，不误判为确定路径。
echo '@DeepLink("/x/:key/:key") struct DuplicateField {let key:String}' > "$pair/Invalid.swift"
if "$1" "$pair/Invalid.swift" >"$pair/log" 2>&1; then exit 1; fi
grep -q 'invalid DeepLink pattern' "$pair/log"
echo 'PASS: duplicate path parameters rejected'

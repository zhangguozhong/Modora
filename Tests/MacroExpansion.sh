#!/bin/bash
# 用当前 Xcode 自带的宿主库验证两个成员重载和两个同级入口，不解析或下载 SwiftPM 依赖。
set -euo pipefail
cd "$(dirname "$0")/.."
host="$(dirname "$(xcrun -f swiftc)")/../lib/swift/host"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sources=()
while IFS= read -r -d "" file; do
    sources+=("$file")
done < <(find ModoraMacros/Implementation -name '*.swift' -print0)
check() {
    xcrun --sdk macosx swiftc -swift-version 5 -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" \
        "$@" "${sources[@]}" Tests/MacroExpansion.swift -o "$work/expansion"
    "$work/expansion"
}

# 分别检查默认配置和强制类表配置。旧编译器的默认配置本身就使用类表。
check
check -DMODORA_TEST_CLASSLIST

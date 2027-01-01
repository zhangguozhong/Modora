#!/bin/bash
# 使用真实 Swift 模块验证检测器，避免只拿两个兼容版本比较而掩盖漏报。
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
target=$(xcrun swiftc -print-target-info | python3 -c 'import json, sys; print(json.load(sys.stdin)["target"]["triple"])')
sdk=$(xcrun --sdk macosx --show-sdk-path)
fixture() {
    local dst="$tmp/$1"
    mkdir -p "$dst/Probe"
    cat > "$dst/Probe.swift"
    xcrun swiftc -parse-as-library -package-name Fixture -module-name Probe -emit-module \
        -emit-module-path "$dst/Probe.swiftmodule" "$dst/Probe.swift"
    xcrun swift-symbolgraph-extract -minimum-access-level public -sdk "$sdk" -target "$target" \
        -module-name Probe -I "$dst" -output-dir "$dst/Probe"
}
fixture base <<'SWIFT'
public struct Box { public private(set) var value: Int?; public func ping() {} }
public struct Container<T> { public func check() {} }
public enum ResultKind { case first }
public protocol Provider {}
public func open(_ value: Int) {}
package func internalHook() {}
SWIFT
fixture compatible <<'SWIFT'
public struct Box { public var value: Int? { nil } }
extension Box { public func ping() {} }
public struct Container<T> { public func check() {} }
public enum ResultKind { case first }
public protocol Provider {}
public func open(_ value: Int) {}
public func additional() {}
SWIFT
fixture incompatible <<'SWIFT'
public struct Box { public var value: Int? }
public struct Container<T> {}
extension Container where T: Equatable { public func check() {} }
public enum ResultKind { case first, second }
public protocol Provider { func required() }
public func open(_ value: String) {}
SWIFT
python3 Tools/compare-api.py "$tmp/base/Probe" "$tmp/compatible/Probe"
if python3 Tools/compare-api.py "$tmp/base/Probe" "$tmp/incompatible/Probe" > "$tmp/report" 2>&1; then
    echo "未检测出破坏性修改" >&2
    exit 1
fi
cat "$tmp/report"
grep -Eq '删除公开声明|公开签名改变' "$tmp/report"
grep -q '已有协议新增要求' "$tmp/report"
grep -q '已有枚举新增分支' "$tmp/report"
grep -q '公开签名改变 .*Box' "$tmp/report"

grep -q Container "$tmp/report"

# 复用真实的符号图。兼容扩展可以通过跨版本比较，但必须经过审核才能进入冻结清单。
python3 Tools/public-api.py "$tmp/compatible" "$tmp" "$tmp/api.txt" --write
python3 Tools/public-api.py "$tmp/compatible" "$tmp" "$tmp/api.txt" --exact
grep -v ' | additional() | ' "$tmp/api.txt" > "$tmp/prior.txt"
python3 Tools/public-api.py "$tmp/compatible" "$tmp" "$tmp/prior.txt"
if python3 Tools/public-api.py "$tmp/compatible" "$tmp" "$tmp/prior.txt" --exact > "$tmp/report" 2>&1; then
    echo "未拦截冻结后新增的公开方法" >&2
    exit 1
fi
grep -Fq 'Probe | additional() |' "$tmp/report"

#!/bin/bash
# 通过外部客户端编译检查可见性。即使三个功能包都已经编译，单独导入 Core
# 也只能访问共享契约。分别核对缺失类型，防止插件故障等无关编译错误造成假阳性。
set -euo pipefail
dir=${1:?需要已编译模块的目录}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
compiler=${SWIFTC:-$(xcrun -f swiftc)}
flags=(-sdk "$(xcrun --sdk macosx --show-sdk-path)" -typecheck -I "$dir" -load-plugin-library "$dir/libModoraMacros.dylib")
cat > "$tmp/Shared.swift" <<'SWIFT'
import ModoraCore
@MainActor func shared(_ manager: ModoraManager, _ descriptor: ModuleDescriptor) {
    _ = manager.instances[descriptor.id]
    _ = descriptor.type
    _ = ModuleDestination.self
    _ = ServiceFactory.self
}
SWIFT
"$compiler" "${flags[@]}" "$tmp/Shared.swift"
features=(BizModule SubApplication ModuleStartupMetrics TypedRoute ActionRoute RouteContext RouteProviding ServiceProviding ServiceScope ServiceDependencies SubApplicationEntryValidating)
{
    echo 'import ModoraCore'
    for api in "${features[@]}"; do echo "typealias Probe$api = $api"; done
} > "$tmp/Features.swift"
if "$compiler" "${flags[@]}" "$tmp/Features.swift" >"$tmp/errors" 2>&1; then
    echo 'Core 意外导出了功能契约' >&2
    exit 1
fi
for api in "${features[@]}"; do
    grep -Fq "cannot find type '$api' in scope" "$tmp/errors" || { cat "$tmp/errors"; exit 1; }
done
echo "PASS: Core 共享契约及功能包边界"
# 符号图无法完整表达 package(set)。以外部使用方身份验证可读且不可篡改窗口代次。
for version in 5 6; do
    echo 'import ModoraCore
@MainActor func read(_ manager: ModoraManager) { _ = manager.contextGeneration }' > "$tmp/Client.swift"
    "$compiler" "${flags[@]}" -swift-version "$version" "$tmp/Client.swift"
    echo '@MainActor func write(_ manager: ModoraManager) { manager.contextGeneration = .init() }' >> "$tmp/Client.swift"
    if "$compiler" "${flags[@]}" -swift-version "$version" "$tmp/Client.swift" >"$tmp/errors" 2>&1; then
        echo "外部工程能修改窗口代次" >&2
        exit 1
    fi
    grep -Eq 'setter is inaccessible|get-only property' "$tmp/errors" || { cat "$tmp/errors"; exit 1; }
done

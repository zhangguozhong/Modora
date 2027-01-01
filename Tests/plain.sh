#!/bin/bash
# 直接从源码构建所有非 UI 模块，无需 UI 框架或外部测试产物。
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=${SWIFTC:-$(xcrun -f swiftc)}
v=$("$compiler" --version | awk '/Swift version/{for(i=1;i<NF;i++) if($i=="version") print $(i+1)}' | cut -d. -f1,2)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# 显式指定时让插件、注册器与调用方切换到同一套旧版类表格式。
flags=(-sdk "$(xcrun --sdk macosx --show-sdk-path)")
if [[ "${MODORA_TEST_CLASSLIST:-0}" == 1 ]]; then
    export SWIFT_ACTIVE_COMPILATION_CONDITIONS=MODORA_TEST_CLASSLIST
    flags+=(-DMODORA_TEST_CLASSLIST)
fi
source Tests/modules.sh
modora_build_modules "$tmp" static "${flags[@]}"
# 每套已安装编译器都实际展开链接宏，并运行异步审核，不仅检查声明能否编译。
"$compiler" "${flags[@]}" -package-name Modora -parse-as-library -I "$tmp" \
    -load-plugin-library "$tmp/libModoraMacros.dylib" -module-name ModoraDeepLink \
    -emit-module -emit-module-path "$tmp/ModoraDeepLink.swiftmodule" -emit-library -static \
    ModoraDeepLink/*.swift -o "$tmp/libModoraDeepLink.a"
# 使用外部模块验证迁移边界。每项单独编译并核对对应诊断，避免插件加载或导入失败造成误通过。
reject_client() {
    local pattern=$1
    cat > "$tmp/Retired.swift"
    if "$compiler" "${flags[@]}" -I "$tmp" -parse-as-library -typecheck \
        -load-plugin-library "$tmp/libModoraMacros.dylib" "$tmp/Retired.swift" > "$tmp/retired.log" 2>&1; then
        echo "旧入口仍可编译：$pattern" >&2
        exit 1
    fi
    grep -E "error: .*$pattern" "$tmp/retired.log" || { cat "$tmp/retired.log"; exit 1; }
}
reject_client 'Injectable' <<'SWIFT'
import ModoraService
@Injectable @MainActor final class Model {}
SWIFT
reject_client 'get' <<'SWIFT'
import ModoraService
@MainActor func read(_ property: LazyInjected<Int>) async throws -> Int {
    try await property.get()
}
SWIFT
reject_client 'ServiceInjectable' <<'SWIFT'
import ModoraService
@MainActor final class EmptyHook: ServiceInjectable {}
SWIFT

# 逐项拒绝旧接口，不能让前一个诊断掩盖其余迁移遗漏。
for field in maximumNavigationHops maximumHistoryCount navigationTiming isLoggingEnabled maximumLogCount eventTimeout entryValidationTimeout; do
    reject_client "no member '$field'" <<SWIFT
import ModoraCore
func retired(_ config: ModoraConfiguration) { _ = config.$field }
SWIFT
done
reject_client "no member 'startupDurations'" <<'SWIFT'
import ModoraModule
@MainActor func retired(_ manager: ModoraManager) { _ = manager.startupDurations }
SWIFT
reject_client "no member 'present'" <<'SWIFT'
import ModoraCore
import ModoraRouter
@MainActor func retired<R: ResultRoute>(_ manager: ModoraManager, _ route: R) async throws {
    _ = try await manager.present(route)
}
SWIFT
reject_client "no member 'validate'" <<'SWIFT'
import ModoraCore
@MainActor func retired(_ manager: ModoraManager) { _ = manager.validate() }
SWIFT
reject_client "cannot find type 'ValidationReport'" <<'SWIFT'
import ModoraCore
typealias Retired = ValidationReport
SWIFT
modes=(5)
if (( ${v%%.*} >= 6 )); then modes+=(6); fi
for mode in "${modes[@]}"; do
    modora_compile_probe "$tmp" "${flags[@]}" -swift-version "$mode" Tests/PlainSwift.swift -o "$tmp/plain-$mode"
    "$tmp/plain-$mode"
    modora_compile_probe "$tmp" "${flags[@]}" -swift-version "$mode" -DWITH_DEEPLINK \
        -lModoraDeepLink -Xlinker -ObjC Tests/Combination.swift -o "$tmp/links-$mode"
    "$tmp/links-$mode"
    xcrun otool -L "$tmp/plain-$mode" > "$tmp/plain-$mode.libs"
    if grep -q '/SwiftUI.framework/' "$tmp/plain-$mode.libs"; then exit 1; fi
done

# Swift 6 客户端可以导入以 Swift 5 模式编译的库，无法覆盖核心库自身的并发诊断。
# 使用同一工具链与本地插件另外生成静态库，让编译器执行完整的数据隔离检查。
if (( ${v%%.*} >= 6 )); then
    modora_build_modules "$tmp/strict" static "${flags[@]}" -swift-version 6 -strict-concurrency=complete -whole-module-optimization
    for product in ModoraDeepLink ModoraTesting; do
        "$compiler" "${flags[@]}" -swift-version 6 -strict-concurrency=complete -package-name Modora -parse-as-library -I "$tmp/strict" -load-plugin-library "$tmp/strict/libModoraMacros.dylib" -module-name "$product" -typecheck "$product"/*.swift
    done
    echo "PASS: all non-UI modules, Swift 6 strict concurrency"
fi

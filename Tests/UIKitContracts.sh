#!/bin/bash
# 复用 Examples/verify.sh 的本地产物。只做类型检查，不安装应用或解析依赖。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
products="$PWD/.work/integration"
source Tests/modules.sh
for package in Pod SwiftPM; do
    if [[ "$package" == Pod ]]; then
        module=Modora
        modora_pod_flags "$products/ModoraPodExample/Build/Products/Release-iphonesimulator"
        search=("${modora_search[@]}")
    else
        module=ModoraUIKit
        search=(-I "$products/ModoraNativePackageExample/Build/Products/Release-iphonesimulator")
    fi
    for version in 5 6; do
        check() {
            xcrun --sdk iphonesimulator swiftc -typecheck -sdk "$sdk" -swift-version "$version" \
                -target "$(uname -m)-apple-ios17.0-simulator" "${search[@]}" "$@"
        }
        # 业务协议隐藏具体类，调用者仍可直接调用 UIKit。新名称不得触发弃用警告。
        cat >"$work/Current.swift" <<SWIFT
import UIKit
import $module
protocol Card: UIViewContract {}
protocol Page: UIViewControllerContract {}
final class Label: UILabel, Card {}
final class Detail: UIViewController, Page {}
@MainActor func show(_ card: any Card, _ page: any Page, _ nav: UINavigationController) {
    page.view.addSubview(card)
    nav.pushViewController(page, animated: false)
}

// 同一份客户端分别通过 Pod 和 SwiftPM 导入，检查旧入口和新增回执的可见性与类型推导。
@MainActor
func navigate<R: ModuleRoute>(_ router: ModuleRouter, _ route: R, wait: Bool) async throws -> UUID? {
    if wait { return try await router.openAndWait(route) }
    router.open(route)
    return nil
}

@MainActor
func submit(_ router: ModuleRouter, _ route: any ModuleRoute) -> NavigationRequest {
    router.submit(route)
}

// 保持旧构造器签名不变。只有宿主显式选择后才改变跨子应用的生命周期。
@MainActor func retainedManager() -> ModoraManager {
    var options = ModoraConfiguration()
    options.navigation.retainsSubApplications = true
    return ModoraManager(configuration: options)
}

// 从包外编译宿主的真实调用方式，避免只在使用 package 权限的测试内通过。
@MainActor
func host(_ manager: ModoraManager, _ nav: UINavigationController, _ page: UIViewController) {
    guard manager.attach(nav, synchronization: .hostEvents) else { return }
    let gate = manager.navigation
    guard gate.shouldPush(page, in: nav) else { return }
    nav.pushViewController(page, animated: false)
    gate.didChangeStack(in: nav)
    if gate.shouldPop(in: nav) {
        nav.popViewController(animated: false)
        gate.didChangeStack(in: nav)
    }
}

@MainActor func returnTo(_ gate: NavigationGate, _ page: UIViewController, in nav: UINavigationController) {
    guard gate.shouldPop(to: page, in: nav) else { return }
    nav.popToViewController(page, animated: false)
    gate.didChangeStack(in: nav)
}

@MainActor func choose<R: ResultRoute>(_ manager: ModoraManager, _ route: R) async throws -> R.Result {
    try await manager.openForResult(route)
}

@MainActor func background(_ adapter: ModoraApplicationAdapter, _ identifier: String) {
    // 直接调用允许丢弃结果，旧的 Void 函数引用则需要显式适配。
    let forward: (String, @escaping () -> Void) -> Void = { id, done in
        _ = adapter.beginBackgroundSession(id, completion: done)
    }
    forward(identifier) {}
    adapter.beginBackgroundSession(identifier) {}
    let batch = adapter.beginBackgroundSession(identifier) {}
    adapter.finishBackgroundSession(identifier, batch: batch)
}
SWIFT
        check -warnings-as-errors "$work/Current.swift"
        cat > "$work/Retired.swift" <<SWIFT
import UIKit
import $module
@MainActor func old(_ manager: ModoraManager, _ controller: UINavigationController) {
    _ = manager.attach(controller, observingHostEvents: true)
}
SWIFT
        if check "$work/Retired.swift" > "$work/migration" 2>&1; then
            echo "旧布尔重载仍然存在"; exit 1
        fi
        grep -q "error:.*observingHostEvents" "$work/migration" || { cat "$work/migration"; exit 1; }
        # 各自编译，确保两个 pop 重载都已移除，且错误来自目标成员。
        for call in 'gate.push(page, in: nav)' 'gate.pop(in: nav)' 'gate.pop(to: page, in: nav)' \
            'gate.changed(in: nav)' 'adapter.backgroundSession("session") {}'; do
            member=${call#*.}
            member=${member%%(*}
            cat > "$work/Retired.swift" <<SWIFT
import UIKit
import $module
@MainActor func retired(_ gate: NavigationGate, _ nav: UINavigationController,
                        _ page: UIViewController, _ adapter: ModoraApplicationAdapter) {
    _ = $call
}
SWIFT
            if check "$work/Retired.swift" > "$work/migration" 2>&1; then
                echo "旧方法仍可用 $call"; exit 1
            fi
            grep -q "error:.*no member '$member'" "$work/migration" || { cat "$work/migration"; exit 1; }
        done
        for base in UIView UIViewController; do
            # 每个已删除的名称都必须单独报找不到类型，避免把其他编译错误误判为测试通过。
            printf 'import UIKit\nimport %s\nprotocol Legacy: %sOnly {}\n' "$module" "$base" >"$work/Legacy.swift"
            if check "$work/Legacy.swift" >"$work/migration" 2>&1; then
                echo "仍然导出了 ${base}Only"; exit 1
            fi
            grep -q "error: cannot find type '${base}Only' in scope" "$work/migration" || {
                cat "$work/migration"; exit 1
            }
            # 每种错误单独编译，避免一个错误掩盖另一个错误。
            if [[ "$base" == UIView ]]; then wrong=UIViewController; else wrong=UIView; fi
            cat >"$work/Invalid.swift" <<SWIFT
import UIKit
import $module
protocol Business: ${base}Contract {}
final class Wrong: $wrong, Business {}
SWIFT
            if check "$work/Invalid.swift" >"$work/errors" 2>&1; then
                echo "错误地允许 $wrong 实现 ${base}Contract"; exit 1
            fi
            grep -q "error:.*Wrong" "$work/errors" || { cat "$work/errors"; exit 1; }
        done
        echo "PASS $package Swift $version 导航校验、旧别名移除与双向类型约束"
    done
done

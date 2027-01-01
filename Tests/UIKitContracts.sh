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

// 从包外编译宿主的真实调用方式，避免只在使用 package 权限的测试内通过。
@MainActor
func host(_ manager: ModoraManager, _ nav: UINavigationController, _ page: UIViewController) {
    guard manager.attach(nav, observingHostEvents: true) else { return }
    let gate = manager.navigation
    guard gate.push(page, in: nav) else { return }
    nav.pushViewController(page, animated: false)
    gate.changed(in: nav)
    if gate.pop(in: nav) {
        nav.popViewController(animated: false)
        gate.changed(in: nav)
    }
}

SWIFT
        check -warnings-as-errors "$work/Current.swift"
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

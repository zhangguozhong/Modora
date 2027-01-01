# Modora

**简体中文** · [English](README.en.md)

[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138)](Package.swift)
[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-007AFF)](#安装)
[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-555555)](#安装)
[![Swift Package Manager](https://img.shields.io/badge/SPM-supported-2E7D32)](#swift-package-manager)
[![CocoaPods via Leo Specs](https://img.shields.io/badge/CocoaPods-Leo%20Specs-CC0000)](#cocoapods)
[![MIT License](https://img.shields.io/badge/License-MIT-2563EB)](LICENSE)

适用于 SwiftUI、UIKit 和纯 Swift 项目的模块化框架。模块管理、路由和服务可独立编译、自由组合。

| 能力 | SwiftPM 产品 | CocoaPods 子规格 |
| --- | --- | --- |
| 业务模块、子应用生命周期与依赖管理 | `ModoraModule` | `Modora/Module` |
| 类型安全路由、页面回调、异步拦截与请求恢复 | `ModoraRouter` | `Modora/Router` |
| 按需注入、作用域与资源回收 | `ModoraService` | `Modora/Service` |
| 将外部 URL 转换为类型安全路由 | `ModoraDeepLink` | `Modora/DeepLink` |
| 隔离测试与预览 | `ModoraTesting` | `Modora/Testing` |

`Modora` 包含前三项和 UI 适配层。DeepLink 和 Testing 需单独添加。

2.6 支持[跨 Target 依赖、路由与 DeepLink 检查](Documentation/Guide.md#多-target-注入检查)和[异步等待请求事件](Documentation/Guide.md#测试与预览)。已有业务调用方式保持不变。

Modora 支持接入[已有 UIKit 和 SwiftUI 导航](Documentation/Guide.md#uikit)，每个窗口独立管理访问。异步 Hook、静默改栈和 SwiftUI 编辑状态的处理方式见[接入注意事项与最佳实践](Documentation/Guide.md#接入注意事项与最佳实践)。

升级前请查看[迁移到 2.0](Documentation/Guide.md#迁移到-20)，了解预建对象绑定与异步属性的变化。

## 安装

### Swift Package Manager

在 Xcode 中添加下方仓库并选择所需产品，或在 `Package.swift` 中声明依赖。

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "2.6.0")
```

在使用框架的 target 中添加产品，例如 `.product(name: "ModoraService", package: "Modora")`。首次解析依赖时 SwiftPM 可能需要获取与编译器匹配的 SwiftSyntax。

### CocoaPods

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora', '2.6.0'
end
```

应用推荐使用统一入口。仅依赖路由的 SDK 可直接引入 `ModoraRouter`，与 `Modora/Router` 使用同一份实现。

只需三项功能时，将上面的 Pod 声明换成

```ruby
pod 'Modora', '2.6.0', :subspecs => %w[Module Router Service]
```

## 按需注入服务

宿主持有 `ModoraManager`，启动时调用一次 `try modora.installApplicationServices()`。之后可以直接创建 `ProfileModel()`，首次读取 `title` 时解析服务。

```swift
import ModoraService

@Service(scope: .application)
final class GreetingService {
    func greeting() -> String {
        "Hello, Modora!"
    }
}

@MainActor
final class ProfileModel {
    @Injected private var service: GreetingService

    var title: String {
        service.greeting()
    }
}
```

`@Injected` 只用于保证可用的服务。可能缺失时用 `@OptionalInjected`，异步加载用 `@LazyInjected` 和 `try await service.value`。

## 文档与示例

[接入指南](Documentation/Guide.md) · [独立路由和自动注入](Documentation/Guide.md#独立路由和自动注入) · [外部链接](Documentation/Guide.md#外部链接) · [异步路由拦截](Documentation/Guide.md#异步路由拦截) · [场景状态与导航时机](Documentation/Guide.md#场景状态与导航时机) · [运行 Demo](Documentation/Guide.md#运行-demo)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

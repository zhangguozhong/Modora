# Modora

[简体中文](README.md) · **English**

[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138)](Package.swift)
[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-007AFF)](#installation)
[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-555555)](#installation)
[![Swift Package Manager](https://img.shields.io/badge/SPM-supported-2E7D32)](#swift-package-manager)
[![CocoaPods via Leo Specs](https://img.shields.io/badge/CocoaPods-Leo%20Specs-CC0000)](#cocoapods)
[![MIT License](https://img.shields.io/badge/License-MIT-2563EB)](LICENSE)

A modular framework for SwiftUI, UIKit and plain Swift. Build and use modules, routing and services independently or together.

| Capability | SwiftPM product | CocoaPods subspec |
| --- | --- | --- |
| Business modules, sub-application lifecycles and dependencies | `ModoraModule` | `Modora/Module` |
| Typed routes, page callbacks, asynchronous interception and request resumption | `ModoraRouter` | `Modora/Router` |
| On-demand injection, scopes and resource cleanup | `ModoraService` | `Modora/Service` |
| Map external URLs to typed routes | `ModoraDeepLink` | `Modora/DeepLink` |
| Isolated tests and previews | `ModoraTesting` | `Modora/Testing` |

`Modora` includes the first three products and UI adapters. Add DeepLink and Testing separately.

In 3.2, pages can call `router.submit(route)` to keep a request handle or `try await router.openAndWait(route)` to wait for delivery. Existing `router.open(route)` calls still work.

3.0 groups configuration by purpose, consolidates startup metrics and makes UIKit synchronization explicit. Use `openForResult` for result routes. For navigation checks, change notifications and background sessions, see [Migrating to 3.0](Documentation/Guide.en.md#migrating-to-30) before upgrading.

Modora supports [existing UIKit and SwiftUI navigation](Documentation/Guide.en.md#uikit). Each window owns its visits. See [Integration notes and best practices](Documentation/Guide.en.md#integration-notes-and-best-practices) for asynchronous hooks, silent stack changes and editable SwiftUI state.

## Installation

### Swift Package Manager

Add the repository in Xcode and select the products you need, or declare the dependency in `Package.swift`.

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "3.2.0")
```

Add the product to the target that uses it, for example `.product(name: "ModoraService", package: "Modora")`. On first resolution, SwiftPM may need to fetch the version of SwiftSyntax that matches your compiler.

### CocoaPods

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora', '3.2.0'
end
```

Prefer the umbrella pod for apps. A routing-only SDK can depend directly on `ModoraRouter`, the same implementation used by `Modora/Router`.

For all three features without UI adapters, replace the pod declaration with

```ruby
pod 'Modora', '3.2.0', :subspecs => %w[Module Router Service]
```

## On-demand service injection

Keep a `ModoraManager` in the host and call `try modora.installApplicationServices()` once at startup. Create `ProfileModel()` normally. The service resolves on first access to `title`.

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

Use `@Injected` only for guaranteed services, `@OptionalInjected` for services that may be missing, and `@LazyInjected` with `try await service.value` for asynchronous access.

## Cross-application navigation

Keep native navigation inside each module. With a UIKit or typed SwiftUI stack adapter, set `configuration.navigation.retainsSubApplications = true` before creating the manager to keep the source application alive across `open(route)`. The default is off. Use `open(descriptor)` for an application switch. [Lifecycle and host integration](Documentation/Guide.en.md#cross-application-navigation)

Bind delayed navigation with `router.task` at the tap. Both demos show progress, cancellation and retry. Pause page-owned capture when hidden. [Page tasks and resource lifetime](Documentation/Guide.en.md#page-tasks-and-resource-lifetime)

## Documentation and examples

[Business integration recipes](Examples/Recipes/README.en.md) cover checkout retries, callbacks, account changes, window isolation, UIKit stack changes and SwiftUI resources.

[Integration guide](Documentation/Guide.en.md) · [Standalone routes and automatic injection](Documentation/Guide.en.md#standalone-routes-and-automatic-injection) · [External links](Documentation/Guide.en.md#external-links) · [Asynchronous route interception](Documentation/Guide.en.md#asynchronous-route-interception) · [Scene state and navigation timing](Documentation/Guide.en.md#scene-state-and-navigation-timing) · [Running the demos](Documentation/Guide.en.md#running-the-demos)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

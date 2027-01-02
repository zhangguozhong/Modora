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

## Choose an integration path

Modora requires Swift 5.9 and iOS 15 or macOS 12. These examples target 3.2.0. [Install the package](#installation), then choose one path.

| Project | Start here | First check |
| --- | --- | --- |
| New SwiftUI app | [SwiftUI](#swiftui) | Tap a button and see the order ID |
| New UIKit app | [UIKit](#uikit) | Push the detail page and use native back |
| Existing app | [Incremental adoption](#existing-projects) | Migrate one cross-module link and verify existing navigation |
| Plain Swift, SDK or injection only | [Standalone services](#on-demand-service-injection) | Resolve a service from a model without a window or routes |

Use one dependency manager per app. For the UI walkthrough, choose the full `Modora` product. Pick either UI example. Both use the same [order route](#define-your-first-route).

## Installation

### Swift Package Manager

In Xcode choose **File → Add Package Dependencies…**, paste the repository URL below, select **Exact Version** and enter `3.2.0`. Add the required products to the targets that compile your code.

```text
https://github.com/zhangguozhong/Modora.git
```

If you maintain a `Package.swift`, add this entry to the package’s `dependencies`.

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "3.2.0")
```

Add `.product(name: "Modora", package: "Modora")` to the relevant `.target` dependencies. For services alone, use `ModoraService` as the product name. The first resolution may fetch a compatible SwiftSyntax. Verify the source before trusting a macro plugin in Xcode.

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

Replace `MyApp` with your target name. In an existing Podfile, merge the sources and dependency while preserving compatible deployment and linkage settings. Modora is published via [Leo Specs](https://github.com/zhangguozhong/leo-podspecs). The default CDN alone cannot resolve it.

```sh
pod install
```

Run this in the Podfile directory, or use `bundle exec pod install` with Bundler. Open the generated `.xcworkspace`. Keep `$(inherited)` in `OTHER_SWIFT_FLAGS` and `OTHER_LDFLAGS` for the macro plugin and linker.

Prefer the umbrella pod for apps. A routing-only SDK can depend directly on `ModoraRouter`, the same implementation used by `Modora/Router`.

For all three features without UI adapters, replace the pod declaration with

```ruby
pod 'Modora', '3.2.0', :subspecs => %w[Module Router Service]
```

For feature-only subspecs, import `ModoraModule`, `ModoraRouter` or `ModoraService` as needed. For example, `Modora/Router` brings in `ModoraRouter` without UI adapters. With the full product use `import Modora`. See the [product and import table](Documentation/Guide.en.md#cocoapods).

## Define your first route

Create `OrderDetailRoute.swift` in the app target. A single-target app can keep the contract and implementation together. With multiple targets, put this file in a shared contracts library and import it in the caller and order feature.

```swift
import ModoraRouter

public struct OrderDetailRoute: ModuleRoute {
    public let orderID: String

    public init(orderID: String) {
        self.orderID = orderID
    }
}
```

A separate contracts library only needs `ModoraRouter`. In a single target with the full product you can use `import Modora` instead. Choose one destination below. `@RouteProvider` and `@Route` generate registration metadata. Link the provider into the app and register each request once per manager. No manual route table or sub-application is required.

## SwiftUI

Add `OrdersRoot.swift` to the app target with the following destination and window root.

```swift
import SwiftUI
import Modora

@RouteProvider
enum OrderRoutes {
    @Route
    static func detail(_ route: OrderDetailRoute, context: RouteContext) throws -> Text {
        Text("Order " + route.orderID)
    }
}

@MainActor
struct OrdersRoot: View {
    @StateObject private var modora = ModoraManager()

    var body: some View {
        VStack {
            Button("Open order") {
                modora.open(OrderDetailRoute(orderID: "10086"))
            }
            ModuleHostView(modora)
        }
        .modoraLifecycle(modora)
    }
}
```

Use the following `body` in your existing `@main` app. Each window owns its manager and the root view forwards scene events.

```swift
var body: some Scene {
    WindowGroup {
        OrdersRoot()
    }
}
```

Tap **Open order**. `Order 10086` should appear below the button. This example renders the current content in `ModuleHostView`. To preserve an existing stack and back behavior, use the path adapter described under [Existing projects](#existing-projects).

## UIKit

This example assumes an iOS app using scenes. In a new project, use the code below in your existing `SceneDelegate`. Check that the scene configuration points to that class. Remove the scene’s storyboard name if creating the window in code. Existing storyboard or coordinator apps can keep their window and root controller and follow [Existing projects](#existing-projects).

```swift
import UIKit
import Modora

@RouteProvider
enum OrderRoutes {
    @Route
    static func detail(_ route: OrderDetailRoute, context: RouteContext) throws -> UIViewController {
        let page = UIViewController()
        page.title = "Order " + route.orderID
        return page
    }
}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let modora = ModoraManager()
    private lazy var adapter = ModoraSceneAdapter(modora)

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        adapter.connect(scene, options: options)

        let home = UIViewController()
        home.title = "Orders"
        home.view.backgroundColor = .systemBackground
        let nav = UINavigationController(rootViewController: home)
        home.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Open", style: .plain, target: self, action: #selector(openOrder)
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = nav
        self.window = window
        window.makeKeyAndVisible()
    }

    @objc private func openOrder() {
        guard let nav = window?.rootViewController as? UINavigationController,
              modora.attach(nav) else { return }
        modora.open(OrderDetailRoute(orderID: "10086"))
    }

    func sceneWillEnterForeground(_ scene: UIScene) { adapter.willEnterForeground() }
    func sceneDidBecomeActive(_ scene: UIScene) { adapter.didBecomeActive() }
    func sceneWillResignActive(_ scene: UIScene) { adapter.willResignActive() }
    func sceneDidEnterBackground(_ scene: UIScene) { adapter.didEnterBackground() }
    func sceneDidDisconnect(_ scene: UIScene) { adapter.disconnect() }
}
```

Tap **Open** in the navigation bar. A page titled `Order 10086` should be pushed onto the native stack. Use Back to return home. Attaching on tap lets the navigation controller reach its window first. Return your own detail controller and configure its view in `viewDidLoad()`. For app-level events, retain `ModoraApplicationAdapter` in the existing `AppDelegate` and call `adapter.didFinishLaunching(application)` at launch. See the [complete UIKit example](Examples/Native/NativeApp.swift).

## Existing projects

1. **Select one cross-module link**, such as Profile → Order Detail. Keep the current home screen, tabs, local pushes and sheets. For injection alone, skip to [standalone services](#on-demand-service-injection).
2. **Separate the contract and implementation.** Put `OrderDetailRoute` in a shared target and `OrderRoutes` and the page in the order target. The caller imports the contract and the required Modora product. Link both targets into the host. Avoid compiling the provider in both the app and feature library.
3. **Reuse the window host.** Retain one manager per window in its scene delegate, root view or coordinator. Never recreate it on tap, redraw or inside a route factory. Attach it using the platform steps below.
4. **Change the call site.** Replace direct construction of the order controller or view with `modora.open(OrderDetailRoute(orderID: order.id))`. Within a Modora-created page, prefer its own `router.open(...)`. Use one navigation path per tap.
5. **Verify before expanding.** Test opening, native back, rapid taps, tab switching and disconnection before migrating another link. Add `@BizModule` or `@SubApp` when you need coordinated lifecycles.

### Example target dependencies

| Target | Dependencies | Contents |
| --- | --- | --- |
| OrderContracts | `ModoraRouter` | Public request type and parameters |
| Orders | OrderContracts, `Modora` | Import the contract, register the provider and build the page |
| Profile | OrderContracts, `ModoraRouter` | Receive the page’s `ModuleRouter` and navigate using the request type |
| App | `Modora`, Orders, Profile | Link implementations, own the window manager and attach the UI |

Profile needs no dependency on Orders. Reuse an existing contracts library if available. A single-target app can keep these files together.

### Existing UINavigationController

Merge `adapter.connect`, the four activation and background callbacks and disconnection into the existing scene delegate. Preserve the existing handlers. Run the following after the stack becomes visible or a tab switch completes.

```swift
guard modora.attach(navigationController) else { return }
```

If attachment fails, check the window, selected tab and transition state. Retry on the next visibility event. With a shared stack mutation handler, prefer `synchronization: .hostEvents` and call `modora.navigation.didChangeStack(in: navigationController)` after the actual write, including changes to intermediate pages. Check back permissions before the mutation. See the [navigation recipe](Examples/Recipes/HostNavigation.swift) and [scene integration](Documentation/Guide.en.md#scene-state-and-navigation-timing).

**Legacy apps with only an AppDelegate** can start with standalone services and non-UI routes while keeping existing navigation. The native `attach` API requires a navigation controller in a window with a `UIWindowScene`. Keep the current host until you adopt scenes, then use the stack binding above.

### Existing NavigationStack

On iOS 16 or macOS 13 and later, keep your typed path. Follow these steps with the [complete path example](Documentation/Guide.en.md#swiftui).

1. Keep existing enum cases and add `case visit(UUID)`. Point the read and write closures of `SwiftUINavigationAdapter` at the same path. Convert between visit IDs and enum values with `embed` and `extract`.
2. Retain and observe the adapter per window. Create `ModoraManager(navigator: adapter.session)`, check that `adapter.attach(modora)` succeeds and keep `.modoraLifecycle(modora)` on the root.
3. Use `NavigationStack(path: adapter.binding)`. Render `.visit(let id)` with `ModoraPageView(modora, id: id)` in the existing `navigationDestination`. Leave the other cases unchanged.
4. If a coordinator writes the array directly, call `adapter.observedChange()` after that write. For a type-erased `NavigationPath`, keep a separate typed segment for managed pages. On iOS 15, use the `ModuleHostView` or UIKit example above.

## On-demand service injection

For services only, add the SwiftPM product `ModoraService` or use `pod 'Modora/Service', '3.2.0'`. With the full product, you may use `import Modora`.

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

Place the following code in the same target as `GreetingService` and `ProfileModel` above, with `ModoraService` imported. At startup, retain one `ApplicationServices` instance and call `try services.start()` on the main actor. After success, `ProfileModel().title` should return `Hello, Modora!`. Handle installation errors before showing a dependent screen.

```swift
@MainActor
final class ApplicationServices {
    private let modora = ModoraManager()

    func start() throws {
        try modora.installApplicationServices()
    }

    func stop() {
        modora.removeApplicationServices()
    }
}
```

This entry point exposes only standalone `.application` services to ordinary objects. Call `stop()` when the application service host is retired. Avoid installing per window or removing on page disappearance. Resolve session, window and page services in the owning manager’s scope. See the [window services recipe](Examples/Recipes/WindowServices.swift).

## Integration checklist

| Symptom | Check first |
| --- | --- |
| Missing module or macro implementation | Check target products and import names. Open the CocoaPods workspace and preserve inherited flags. |
| Registration fails or route is missing | Link the provider, use top-level macro declarations and register each request once. Run `try modora.validateOrThrow()` at startup and inspect `modora.configurationIssues`. |
| Nothing appears on tap | Check scene activation, attachment and the destination type. For diagnostics replace the call with `try await modora.openAndWait(route)` and handle the error. |
| Stale data after switching accounts | Invalidate callbacks, reset affected windows and recreate session models in the account coordinator. See the [integration recipes](Examples/Recipes/README.en.md). |

## Cross-application navigation

Keep native navigation inside each module. With a UIKit or typed SwiftUI stack adapter, set `configuration.navigation.retainsSubApplications = true` before creating the manager to keep the source application alive across `open(route)`. The default is off. Use `open(descriptor)` for an application switch. [Lifecycle and host integration](Documentation/Guide.en.md#cross-application-navigation)

Bind delayed navigation with `router.task` at the tap. Both demos show progress, cancellation and retry. Pause page-owned capture when hidden. [Page tasks and resource lifetime](Documentation/Guide.en.md#page-tasks-and-resource-lifetime)

## Documentation and examples

[Business integration recipes](Examples/Recipes/README.en.md) cover checkout retries, callbacks, account changes, window isolation, UIKit stack changes and SwiftUI resources.

[Integration guide](Documentation/Guide.en.md) · [Standalone routes and automatic injection](Documentation/Guide.en.md#standalone-routes-and-automatic-injection) · [External links](Documentation/Guide.en.md#external-links) · [Asynchronous route interception](Documentation/Guide.en.md#asynchronous-route-interception) · [Scene state and navigation timing](Documentation/Guide.en.md#scene-state-and-navigation-timing) · [Running the demos](Documentation/Guide.en.md#running-the-demos)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

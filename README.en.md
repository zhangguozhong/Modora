# Modora

[简体中文](README.md) · **English**

[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138)](Package.swift)
[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-007AFF)](#installation)
[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-555555)](#installation)
[![Swift Package Manager](https://img.shields.io/badge/SPM-supported-2E7D32)](#swift-package-manager)
[![CocoaPods via Leo Specs](https://img.shields.io/badge/CocoaPods-Leo%20Specs-CC0000)](#cocoapods)
[![MIT License](https://img.shields.io/badge/License-MIT-2563EB)](LICENSE)

Modora is a modular architecture framework for SwiftUI and UIKit. Start with a single route or service, or group screens and business logic into a sub-application with its own lifecycle. For a plain Swift project, you can use `ModoraCore` on its own.

## Features

| Feature | How it works |
| --- | --- |
| Automatic registration | Swift macros and Mach-O metadata let Modora discover modules and routes without a hand-written registration list. |
| Type-safe routing | Declare the result type with `TypedRoute` and operations with `ActionRoute`. Use `open` to present a screen, `resolve` to get a component, and `perform` to run an action. |
| Automatic dependency injection | Use `@Injected`, `@OptionalInjected`, or `@LazyInjected` to access services in screens, components, and view models. |
| Modules and sub-applications | Provide services with `@BizModule` and manage a sub-application’s entry screen and lifecycle with `@SubApp`. Standalone routes need only `@RouteProvider` and `@Route`. |
| Multi-window isolation | Each scene has its own `ModoraManager` for navigation history, module instances, and component scopes. |
| Dynamic unloading | Unload modules safely or cascade the unload to dependents, then re-enable modules as needed. Unloading releases managed instances. Compiled code remains in the app. |
| Automatic resource reclamation | When the last external reference to a standalone component goes away, Modora cleans up its scope and reclaims idle modules according to their retention policies. |
| SwiftUI and UIKit | Use the built-in containers or integrate your existing navigation through [ModuleNavigator](#integrating-existing-navigation). See the [SwiftUI and UIKit demos](#running-the-demos). |

## Installation

Modora targets iOS 15 and macOS 12 or later. Macros require a Swift 5.9 or newer compiler. The UIKit examples run on iOS. Choose one dependency manager per app.

### Swift Package Manager

In Xcode, choose **File → Add Package Dependencies**, enter the repository URL below, and select version `0.6.0`.

```text
https://github.com/zhangguozhong/Modora.git
```

Alternatively, add this entry to `dependencies` in `Package.swift`.

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "0.6.0")
```

Add the product to the target that uses it, for example `.product(name: "ModoraUIKit", package: "Modora")`. On first resolution, SwiftPM may need to fetch the version of SwiftSyntax that matches your compiler.

### CocoaPods

Modora is available through the [Leo public Specs index](https://github.com/zhangguozhong/leo-podspecs). Add this source at the top of your Podfile and keep the official CDN for other dependencies. Declare `pod 'Modora'` inside your app target.

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora'
end
```

Replace `MyApp` with your target name, run `pod install`, and open the generated `.xcworkspace` in Xcode. For UIKit only, use `pod 'Modora/UIKit'`. To pin the version, use `pod 'Modora', '0.6.0'`.

- The official CDN alone cannot resolve Modora. If your cached index is out of date, run `pod repo list` to find the local name of the Leo source, then run `pod repo update <local-name>`.
- To upgrade an existing installation, refresh the index, run `pod update Modora --no-repo-update`, and check the version in `Podfile.lock`.
- When migrating from Git or a local path, remove `:git`, `:tag`, or `:path` from the old declaration. Check that Podfile.lock lists Modora under the Leo source in `SPEC REPOS`.

The pod builds the macro plugin on your Mac using the Xcode command-line tools and the Python 3 standard library. Preserve `$(inherited)` in both `OTHER_SWIFT_FLAGS` and `OTHER_LDFLAGS`. The plugin runs only at compile time. Do not embed it in your app.

| Use case | SwiftPM product and import | CocoaPods subspec | Pod import |
| --- | --- | --- | --- |
| SwiftUI and UIKit | Modora | Modora | Modora |
| SwiftUI | ModoraSwiftUI | Modora/SwiftUI | Modora |
| UIKit only | ModoraUIKit | Modora/UIKit | Modora |
| No UI | ModoraCore | Modora/Core | Modora |

## SwiftUI quick start

Declare each module as a non-generic `final class` at file scope. This example uses the full `Modora` product. The host opens a screen by route, and Modora resolves the service on the first visit.

```swift
import Modora
import SwiftUI

@MainActor
protocol Greeting: AnyObject {
    var text: String { get }
}

@BizModule
final class GreetingService: BizModule, Greeting {
    static var provides: [Any.Type] {
        [Greeting.self]
    }

    let text = "Hello, Modora"
}

struct Welcome: ModuleRoute {}

@SubApp
final class WelcomeScreen: SubApplication {
    private var greeting: Greeting?

    func inject(_ context: InjectionContext) throws {
        greeting = try context.resolve(Greeting.self)
    }

    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Welcome.self) { (screen: WelcomeScreen, _, _) in
                Text(screen.greeting?.text ?? "")
            }
        ]
    }
}

@MainActor
struct RootView: View {
    @StateObject private var modora = ModoraManager()

    var body: some View {
        ModuleHostView(modora)
            .modoraLifecycle(modora)
            .task {
                modora.open(Welcome())
            }
    }
}
```

Display `RootView()` inside a `WindowGroup`. Each window owns its manager. In UIKit, use `ModuleHostController(modora)` to host screens and forward lifecycle events through the application and scene delegates. See the demos below for complete integrations.

## Standalone routes and automatic injection

A file-level `@RouteProvider` enum or struct can manage multiple screens without a sub-application. Modora generates one registration record per group and looks up destinations by request type. Callers never need to reference concrete screens. A routing-only project can omit services entirely.

In this example, a SwiftUI screen and its view model share an order service in the same window. Place `OrdersRoot()` inside a `WindowGroup` or use the window’s existing manager.

```swift
import SwiftUI
import Modora

struct OrderDetailRoute: ModuleRoute {
    let orderID: String
}

@MainActor
protocol OrderReading: AnyObject {
    func title(for id: String) -> String
}

@BizModule
final class OrderService: BizModule, OrderReading {
    static var provides: [Any.Type] {
        [OrderReading.self]
    }

    func title(for id: String) -> String {
        "Order " + id
    }
}

@Injectable
@MainActor
final class OrderModel {
    @Injected private var service: any OrderReading

    func title(for id: String) -> String {
        service.title(for: id)
    }
}

@Injectable
@MainActor
struct OrderDetail: View {
    let orderID: String
    let model: OrderModel
    @Injected private var router: ModuleRouter

    var body: some View {
        // Transitions can keep the old view onscreen. Avoid reading its model after the scope ends.
        if (try? $router.value()) != nil {
            Text(model.title(for: orderID))
        }
    }
}

@RouteProvider
enum OrderRoutes {
    @Route
    static func detail(_ request: OrderDetailRoute, context: RouteContext) throws -> OrderDetail {
        let model = try context.bind(OrderModel())
        return OrderDetail(orderID: request.orderID, model: model)
    }
}

@MainActor
struct OrdersRoot: View {
    @StateObject private var modora = ModoraManager()
    @State private var orderID = ""

    var body: some View {
        VStack {
            TextField("Order ID", text: $orderID)
            Button("Open order") {
                modora.open(OrderDetailRoute(orderID: orderID))
            }
            .disabled(orderID.isEmpty)
            ModuleHostView(modora)
        }
        .modoraLifecycle(modora)
    }
}
```

### UIKit and existing projects

For UIKit, change the route method in the previous example to return a view controller and return `OrderController()` directly. Each request type can have only one destination per manager, so register just one handler for the order request. Controllers and models use the same injection syntax.

```swift
import UIKit
import Modora

@Injectable
final class OrderController: UIViewController {
    @Injected private var service: any OrderReading
    @Injected private var router: ModuleRouter

    override func viewDidLoad() {
        super.viewDidLoad()
        // Injection is complete here. The route factory must not access view or call loadViewIfNeeded() early.
        view.backgroundColor = .systemBackground
    }
}
```

- Use the built-in container or your own `ModuleNavigator`. Modora automatically binds an `@Injectable` object returned directly by a route. For models you create, nested views, and objects you wrap in `AnyView`, call `try context.bind(value)` before wrapping them. Bind each object only once. Property wrappers do not search for a window or a global container.
- SwiftUI child views read the page router through `@Environment(\.modoraRouter)`. The built-in container passes it down automatically. Custom containers can use `.environment(\.modoraRouter, presentation.router)`. Once the page exits, its old router ignores navigation requests.
- A sub-application can declare `@Route` methods directly. To attach a group of routes to a registered sub-application, use `@RouteProvider(OrderApplication.self)`. Access the owning instance with `try context.application(OrderApplication.self)`. Existing `destinations` remain supported. Modora rejects conflicts.
- Prefer synchronous static methods marked `@Route` on an `enum` so you can skip constructing a provider. Modora also supports static methods on a `struct`, instance methods on structs with a no-argument initializer, and sub-application instance methods. The first parameter is a concrete request. Additional parameters can take `RouteContext` or `ModuleRouter`. Conditional compilation inside a provider follows the target platform.
- Look up a route group with `modora.descriptor(for: OrderRoutes.self)` and manage its availability with `unload` and `enable`. The full `modules` collection includes route groups. Use `routeProviders`, `subApps`, and `bizModules` to list each kind of entry separately.

### UIKit type constraints for business protocols

In your public contracts, make view protocols inherit from `UIViewContract` and controller protocols inherit from `UIViewControllerContract`. With SwiftPM, use `import ModoraUIKit`. With CocoaPods, include the UIKit subspec and use `import Modora`. Import UIKit in both cases.

```swift
public protocol OrderCardDisplaying: UIViewContract {
    func refresh()
}

public protocol OrderDetailDisplaying: UIViewControllerContract {
    func refresh()
}
```

A caller holding `any OrderCardDisplaying` can pass the card directly to `addSubview(_:)`. A caller holding `any OrderDetailDisplaying` can call `pushViewController(_:animated:)` directly. Use both on the main actor. Declaring the protocols requires no registration. To obtain an instance through `resolve`, provide a route implementation for the request.

### Getting components and running actions across modules

Both `modora` (the window manager) and `router` (the current screen or component’s router) support these calls.

| Call | Use case | Effect on the current screen |
| --- | --- | --- |
| `open(request)` | Hand a screen to the built-in container or a custom navigator | Commits the presentation and updates history |
| `try await resolve(request)` | Get an instance or data of type `TypedRoute.Output` | Leaves the current screen in place |
| `try await resolve(request, as: UIView.self)` | Specify the output type of an existing `ModuleRoute` explicitly | Leaves the current screen in place |
| `try await perform(request)` | Run a synchronous `ActionRoute` operation | Presents no screen and cleans up when the action finishes |
| `canOpen(request)` | Check whether the current window has a unique, enabled destination it can present | Creates no services and runs no interceptors |

`canOpen` returns `false` for actions, invalidated routers, and background or paused windows. It cannot predict authorization decisions, factory errors, or whether the host can present the returned UI type. Opening a screen and resolving a result both run access checks. Asynchronous resolution and action failures propagate to the caller. Avoid awaiting a request on the same queue inside a module’s `prepare()`.

**The contracts module** exposes only requests and capability protocols. This example uses `OrderCardDisplaying` from the previous section.

```swift
public struct OrderCardRoute: TypedRoute {
    public typealias Output = any OrderCardDisplaying
    public let orderID: String

    public init(orderID: String) {
        self.orderID = orderID
    }
}

public struct ClearOrderCache: ActionRoute {
    public init() {}
}
```

**The implementation module** imports the contracts. Screen classes and service implementations can stay internal. The macro checks the return type at compile time and generates one registration record per provider, so there is no name list to maintain.

```swift
@RouteProvider
enum OrderComponentRoutes {
    @Route
    static func card(_ request: OrderCardRoute) -> OrderCardView {
        OrderCardView(orderID: request.orderID)
    }

    @Route
    static func clear(_ request: ClearOrderCache, context: RouteContext) throws {
        let cache = try context.resolve(OrderCache.self)
        cache.removeAll()
    }
}
```

**The calling module** imports only the contracts and the framework. In an asynchronous method on the main actor, pass the result directly to UIKit. The host must link the implementation module.

```swift
let card = try await router.resolve(OrderCardRoute(orderID: order.id))
card.refresh()
stackView.addArrangedSubview(card)
try await router.perform(ClearOrderCache())
```

For a controller, set `Output` to `UIViewController` or `any OrderDetailDisplaying`. A route can also return plain data. If `Output = Order?`, `nil` is a valid result. Use `ActionRoute` for operations with no result and await completion with `perform`. Synchronous factories can throw. Modora cannot roll back external side effects such as writes.

**SwiftUI** contracts shared across modules can declare `Output = AnyView`. In a static factory, use `try context.view(OrderBadge())` to bind the concrete view before type erasure. Wrapping it directly in `AnyView(OrderBadge())` hides the injection points. If the factory creates a view model, call `try context.bind(model)` first. With SwiftPM, link and import `ModoraSwiftUI` or `Modora`. For UIKit, use `ModoraUIKit` or `Modora`.

**Lifetime** belongs to the window that resolves the result. Each resolution gets a separate `.page` cache shared by the screen and its models. UIKit objects and SwiftUI wrapper views retain their own scope tokens. A component remains valid while an external reference exists, even if you remove it from its superview or switch screens. Dropping the last reference queues cleanup on the window. Avoid capturing the component strongly in `onRelease` and create a fresh UI instance on every factory call. Plain values do not automatically extend the scope. Custom value types can adopt `RouteScopeRetaining` and custom reference types can adopt `RouteScopeObject`.

Safe unloading rejects attempts to remove entries or services still in use by components. Cascading unloads invalidate affected components. Resetting a session or disconnecting a window clears all its standalone scopes. The host must remove any UI it manages itself. In delayed callbacks, use `try $service.value()` to avoid reading an invalidated required property directly.

### Action dependencies and window boundaries

When you call `perform`, Modora prepares dependencies, checks for cancellation, and runs the action once. If preparation fails, the action never starts. The macro recognizes direct calls such as `context.resolve(OrderReading.self)` in a synchronous action body. It may prepare direct references inside ordinary conditional branches in advance. For services accessed through helpers, closures, conditional compilation, or dynamic types, declare additional dependencies in the action contract as shown below.

```swift
struct RefreshOrders: ActionRoute {
    @MainActor
    static var requiredServices: [Any.Type] {
        [OrderReading.self]
    }
}
```

Synchronous access fails if an undeclared indirect dependency is still unprepared. Modora never replays the action. Cancellation applies only to the corresponding request. Asynchronous preparation must check for cancellation cooperatively. Once synchronous business code begins, the application is responsible for any writes it commits.

- Use a separate manager for each window. Disconnecting or replacing a window invalidates its required and lazy bindings, even if the new window registers the same service types. Before reusing an object after a reset, wait for `await modora.waitUntilIdle()`. Binding it to another window at the same time raises `alreadyBound`.
- When a route returns a component directly from a `.page` factory, the scope switches to a weak reference for subsequent lookups of the root object. Cached child models do not extend the root’s lease. Using a reference from a shared module, session, scene, or application cache as a standalone component root triggers `lifetimeMismatch`. Instead, create a new component and inject the shared service into it.
- When a cascading unload removes a service used temporarily by a page, only dependent screens and components are removed. Standalone components in the same route group that do not use the service remain available. Long-lived dependencies declared by the module still cascade at the module level. Modora batches cleanup requests as final references disappear. The host can await `waitUntilIdle()` to let the queue drain.

See the runnable three-module example in [Contracts](Tests/RouteModules/Contracts.swift), [Caller](Tests/RouteModules/Caller.swift), and [Implementation](Tests/RouteModules/Feature.swift).

### Accessing and releasing services

| Declaration | Behavior |
| --- | --- |
| `@Injected private var service: any OrderReading` | Required. Activation fails if the service is missing. Once bound, the property reads directly from the cache. |
| `@OptionalInjected private var service: (any OrderReading)?` | Returns nil if unregistered. Duplicate registrations, type mismatches, and preparation failures still produce errors. |
| `@LazyInjected(OrderReading.self) private var service` | Call `try await service.get()` to resolve on first access. Concurrent requests for the same property share one preparation task. |

`@BizModule` and `@SubApp` generate property bindings automatically. Existing `inject(_:)` methods run after automatic binding. Use `@Injectable` on ordinary screens and models. Declare each injected instance property separately in the type body. Avoid reading a required service directly in an initializer, in a property’s default value, or after its scope ends. Direct access to an unbound service triggers a precondition failure. In asynchronous callbacks, check validity with `try $service.value()`.

Service preparation finishes after screen construction and before presentation. You can assemble dependencies during synchronous construction. Run operations that need asynchronous preparation results after presentation. If a module needs a lazy dependency in `prepare()`, declare it as required to avoid waiting on the same queue. The synchronous injection context is valid only during construction.

The `.page` scope of `ServiceFactory` lets a screen and its models share an instance. Reopening the same route creates a fresh instance. When the screen exits, construction rolls back, a module unloads, or the session resets, Modora clears the screen’s bindings and runs `context.onRelease`. Modules cannot inject page-scoped factories directly. The existing `.application`, `.scene`, `.session`, `.module`, and `.transient` scopes retain their behavior. Release strong references held by your own code. If your project switches exhaustively over `ServiceScope` or `ModoraError`, add cases for `.page` or `.alreadyBound` as appropriate.


## Integrating existing navigation

Both `ModuleHostController` and `ModuleHostView` are optional containers. An existing app can create its own `ModuleNavigator` for each window and let the host decide how to present screens. Business code can continue using `@BizModule`, `@SubApp`, `home`, `ModuleDestination`, and `modora.open(...)`. Keep using the existing adapters for application and scene lifecycle events.

The navigation protocol ships with Core. The SwiftUI example below stores presentation state in the window. See the [SwiftUI demo](Examples/Shared/ModoraExampleApp.swift) for the complete view.

```swift
import SwiftUI
import Modora

@MainActor
final class AppNavigator: ObservableObject, ModuleNavigator {
    @Published private(set) var current: ModulePresentation?

    func navigate(_ change: ModuleNavigation) {
        current = change.presentation
    }
}

@MainActor
final class WindowSession {
    let navigator: AppNavigator
    let modora: ModoraManager

    init() {
        let navigator = AppNavigator()
        self.navigator = navigator
        self.modora = ModoraManager(navigator: navigator)
    }
}
```

Keep the session in the window’s root view and observe the navigator with `@ObservedObject`. Use `current?.token` as the view identity so reopening a route does not reuse stale state. The [UIKit demo](Examples/Native/NativeApp.swift) works directly with an existing `UINavigationController`. It replaces only the entry it manages and restores a placeholder on unload. Give each screen a single presenter to avoid mounting one controller in two containers.

| Callback | What the host should do |
| --- | --- |
| `.open(let target)` | Present the home screen or route result. Use `target.id` to identify the module and `target.token` to distinguish separate visits to the same module. |
| `.back(let target)` | Display the destination the manager rebuilt from history. If the host maintains a navigation stack, replace the previous screen there as well. |
| `.clear(let previousID)` | Release the corresponding screen on unload, destruction, reset, or disconnection. Check the token again before removing a screen after an asynchronous animation so a newer screen stays in place. |

- Navigation callbacks run synchronously on the main actor, at most once per command. Modora coalesces intermediate empty states when switching modules. If access is denied and the previous screen stays in place, there is no callback. Sub-applications without a screen still receive `.open` or `.back` with `target.page` set to `nil`.
- `modora.goBack()` handles logical back navigation. The host connects native gestures, navigation bar back buttons, and SwiftUI path changes. Modora does not intercept them automatically. Avoid calling `goBack()` again while handling `.back`. The host owns animations. `waitUntilIdle()` waits only for the manager’s queue.
- The manager holds a strong reference to the navigator. Use weak references from the navigator back to the manager or host controller. Keep only the screens you currently need. Avoid storing navigation events containing screens in long-lived history.
- Existing `currentPage`, `presentationID`, and `pageChanges` APIs remain available. Projects using only services can omit the navigator.

## Running the demos

Clone the repository and select an iPhone simulator in Xcode. The examples reference the framework source in the repository so you can debug the framework and app together.

| Demo | SwiftPM project and scheme | CocoaPods directory |
| --- | --- | --- |
| [SwiftUI](Examples/Shared/ModoraExampleApp.swift) | [ModoraPackageExample.xcodeproj](Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraPackageExample` | [Examples/CocoaPods](Examples/CocoaPods) |
| [UIKit](Examples/Native/NativeApp.swift) | [Same project](Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraNativePackageExample` | [Examples/UIKit](Examples/UIKit) |

- Both examples use standalone routes without sub-applications and default to custom navigation. Add `--default-container` to the scheme’s launch arguments to switch to the built-in container.
- The SwiftUI demo shows automatic injection in a view and its view model, screen mounting, and instance counts. Tap **卸载页面和服务** (Unload screen and services), then **通过路由打开** (Open via route).
- The UIKit demo uses `UIApplicationDelegate`, `SceneDelegate`, and `UINavigationController`. Tap **卸载** (Unload) and **打开** (Open) in the navigation bar to see the screen removed and rebuilt. SwiftUI is optional.
- For the CocoaPods examples, run `pod install` in the corresponding directory above, then open the generated `.xcworkspace` in that directory.
- To explore routing, dependencies, and lifecycles across multiple sub-applications, open [ModoraDemo.xcodeproj](ModoraDemo.xcodeproj) and run `ModoraDemo`.

## License

[MIT](LICENSE)

# Modora integration guide

[README](../README.en.md) · [简体中文](Guide.md)

- [Migrating to 3.0](#migrating-to-30)
- [Migrating to 2.0](#migrating-to-20)
- [Installation](#installation)
- [Standalone services and composition](#standalone-services-and-composition)
- [Resolving services on demand](#resolving-services-on-demand)
- [SwiftUI quick start](#swiftui-quick-start)
- [Standalone routes and automatic injection](#standalone-routes-and-automatic-injection)
- [Requests, navigation results and optional products](#requests-navigation-results-and-optional-products)
- [Scene state and navigation timing](#scene-state-and-navigation-timing)
- [Integrating existing navigation](#integrating-existing-navigation)
- [Running the demos](#running-the-demos)
- [Timeouts and diagnostics](#timeouts-and-diagnostics)

## Migrating to 3.0

The SwiftPM products, Pod names and imports are unchanged. Update initializer labels, property access and key paths. In 2.7 you can already create a default configuration and assign the grouped properties. In 3.0 you can also pass the groups directly.

| 2.7 | 3.0 |
|---|---|
| `maximumHistoryCount` | `navigation.maximumHistoryCount` |
| `maximumNavigationHops` | `navigation.maximumNavigationHops` |
| `navigationTiming` | `navigation.timing` |
| `isLoggingEnabled` | `diagnostics.isEnabled` |
| `maximumLogCount` | `diagnostics.maximumLogCount` |
| `eventTimeout` | `timeout.systemEvent` |
| `entryValidationTimeout` | `timeout.entryValidation` |
| `modora.startupDurations[id]` | `modora.startupMetrics[id]?.totalDuration` |
| `modora.validate().isValid` | `modora.configurationIssues.isEmpty` |
| `modora.validate().issues` | `modora.configurationIssues` |
| `ValidationReport` | `[ModoraError]` |
| `modora.attach(nav, observingHostEvents: true)` | `modora.attach(nav, synchronization: .hostEvents)` |
| `modora.attach(nav, observingHostEvents: false)` | `modora.attach(nav)` |
| `try await modora.present(route)` | `try await modora.openForResult(route)` |
| `gate.push(page, in: nav)` | `gate.shouldPush(page, in: nav)` |
| `gate.pop(in: nav)` | `gate.shouldPop(in: nav)` |
| `gate.pop(to: page, in: nav)` | `gate.shouldPop(to: page, in: nav)` |
| `gate.changed(in: nav)` | `gate.didChangeStack(in: nav)` |
| `adapter.backgroundSession(id, completion: done)` | `adapter.beginBackgroundSession(id, completion: done)` |

Only rename calls on Modora types. Leave UIKit’s `present(_:animated:completion:)` unchanged. Use `openForResult` for a single business result and `openAndWait` for a presentation token. Keep `ApplicationEntry`, `ModuleRoute`, `ModuleDestination` and `ModuleRouter` as written.

With `let gate = modora.navigation`, check the actual destination immediately before changing the stack. A positive decision does not perform the operation. Report the change afterwards, including stack replacements in host event mode.

You can ignore the batch UUID. For overlapping sessions with the same identifier, pass it to `finishBackgroundSession(_:batch:)`. To adapt a stored method reference returning `Void`, use a closure such as `{ id, done in _ = adapter.beginBackgroundSession(id, completion: done) }`.

```swift
let configuration = ModoraConfiguration(
    navigation: .init(maximumHistoryCount: 50, timing: .whenActive),
    diagnostics: .init(isEnabled: false),
    timeout: .init(entryValidation: 5, systemEvent: 15)
)
```

- Defaults are unchanged. A nil entry validation timeout means unlimited time. Zero rejects immediately. Disabling ordinary logs keeps error diagnostics active.
- Use `modora.startupMetrics.mapValues(\.totalDuration)` only for bulk export. Capture `configurationIssues` once if you want a snapshot. `validateOrThrow()` throws the first known registration error. Service graph validation remains separate.
- For a dynamic flag use `synchronization: flag ? .hostEvents : .automatic`. In host mode keep calling `modora.navigation.didChangeStack(in: nav)` after mutations. Check the return value. A UIKit adapter is bound to a single session. Switch stacks with the manager and specify the desired policy when returning to a stack.

## Migrating to 2.0

1. Remove `@Injectable` from ordinary views, controllers and view models. Construct them normally after installing application services. Inside a route, replace `context.bind(DetailModel())` with `DetailModel()`. Its wrappers join the current transaction during initialization.
2. Replace `try await cache.get()` with `try await cache.value` for `LazyInjected`. Swift's `Result.get()` is unchanged.
3. `ServiceInjectable` no longer supplies a default implementation. `LegacyBindingError` has been removed. For a prebuilt object that needs binding, implement the hook and propagate errors to the transaction. The example assumes the host registered `OrderReading`.

```swift
import ModoraService

@MainActor
final class ExistingModel: ServiceInjectable {
    @Injected private var orders: any OrderReading

    func modoraInject(_ context: InjectionContext) throws {
        try _orders.bind(to: context)
    }
}

@MainActor
func attach(_ model: ExistingModel, to modora: ModoraManager) async throws
    -> ScopedValue<ExistingModel>
{
    try await modora.bind(model)
}
```

Manual binding blocks reads during asynchronous preparation and revokes access immediately on session reset. Keep the returned `ScopedValue` for the duration of use. Construct objects inside `make`. Returning a prebuilt instance does not automatically bind its properties. `isValid` describes the scope only. Modora does not scan object graphs. Use `@OptionalInjected` or `try $orders.value()` when access can expire. An object owned by a window cannot be transferred to another window.

`withReadyInjection` still reads only warmed caches. Use `withServiceScope` for on-demand creation in a window.

## Installation

The examples use Modora 3.2.0. Both SwiftPM and CocoaPods support selective imports.

Modora targets iOS 15 and macOS 12 or later. Macros require a Swift 5.9 or newer compiler. The UIKit examples run on iOS. Choose one dependency manager per app.

### Swift Package Manager

In Xcode, open **File → Add Package Dependencies**, enter the repository URL below and select version `3.2.0`. For a local checkout, choose **Add Local** and select the directory containing `Package.swift`.

```text
https://github.com/zhangguozhong/Modora.git
```

Alternatively, add this dependency to `Package.swift`

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "3.2.0")
```

Add the product to the target that uses it, for example `.product(name: "ModoraUIKit", package: "Modora")`. On first resolution, SwiftPM may need to fetch the version of SwiftSyntax that matches your compiler.

### CocoaPods

Modora is distributed through the [Leo Specs index](https://github.com/zhangguozhong/leo-podspecs). Add it to your Podfile alongside the public sources you need. For a local checkout, see the [full Podfile](../Examples/CocoaPods/Podfile) or [UIKit Podfile](../Examples/UIKit/Podfile). Point the entry pod and its dependencies at the same checkout.

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora', '3.2.0'
end
```

Replace `MyApp` with your target name, run `pod install`, and open the generated `.xcworkspace` in Xcode. For UIKit only, use `pod 'Modora/UIKit', '3.2.0'`.

**For apps, prefer Modora subspecs.** For routing alone, choose one of these Podfile declarations.

| Option | Podfile declaration | When to use it |
| --- | --- | --- |
| Modora subspec (recommended) | `pod 'Modora/Router', '3.2.0'` | Apps can select features through one entry point and specify a single version when combining them. |
| Standalone pod | `pod 'ModoraRouter', '3.2.0'` | SDKs and libraries that only need routing can depend directly on the implementation. In a library podspec, use `s.dependency 'ModoraRouter', '~> 3.2.0'`. |

`Modora/Router` depends on the same version of `ModoraRouter` without compiling an extra wrapper module. For routing alone, both options use `import ModoraRouter` and omit `ModoraModule`, `ModoraService`, and the UI adapters. When selecting several standalone pods, their version constraints must still satisfy shared dependencies.

For modules, routing and services, replace `pod 'Modora', '3.2.0'` above with a single declaration. Keep any combination of the listed subspecs to omit the UIKit and SwiftUI adapters.

```ruby
pod 'Modora', '3.2.0', :subspecs => %w[Module Router Service]
```

Import the modules you use in each Swift file.

```swift
import ModoraModule
import ModoraRouter
import ModoraService
```

- The official CDN alone cannot resolve Modora. If your cached index is out of date, run `pod repo list` to find the local name of the Leo source, then run `pod repo update <local-name>`.
- To upgrade an existing installation, refresh the index, run `pod update Modora --no-repo-update`, and check the version in `Podfile.lock`.
- When migrating from Git or a local path, remove `:git`, `:tag`, or `:path` from the old declaration. Check that the selected pods appear under the Leo source in the `SPEC REPOS` section of `Podfile.lock`.

The pod builds the macro plugin on your Mac using the Xcode command-line tools and the Python 3 standard library. Preserve `$(inherited)` in both `OTHER_SWIFT_FLAGS` and `OTHER_LDFLAGS`. The plugin runs only at compile time. Do not embed it in your app.

For service injection alone, use the following declarations inside the app target. Adjust the path relative to your Podfile. Import `ModoraService` in Swift.

```ruby
modora_path = '../Modora'
%w[ModoraRegistry ModoraCore ModoraService].each do |name|
  pod name, :path => modora_path
end
pod 'Modora/Service', :path => modora_path
```

| Use case | SwiftPM product and import | CocoaPods subspec | Pod import |
| --- | --- | --- | --- |
| SwiftUI and UIKit | Modora | Modora | Modora |
| SwiftUI | ModoraSwiftUI | Modora/SwiftUI | Modora |
| UIKit only | ModoraUIKit | Modora/UIKit | Modora |
| Module lifecycle | ModoraModule | Modora/Module | ModoraModule |
| Routing | ModoraRouter | Modora/Router | ModoraRouter |
| Service injection | ModoraService | Modora/Service | ModoraService |
| Shared manager and contracts | ModoraCore | Modora/Core | ModoraCore |

## Standalone services and composition

**Migrating from 0.7.x** — `ModoraCore` now provides the shared manager and contracts. If you previously used only `ModoraCore` or `Modora/Core`, add the products or subspecs for the features you use and import their Swift modules. For example, select `ModoraRouter` and `ModoraService` in SwiftPM or `Modora/Router` and `Modora/Service` in CocoaPods. Both use the same imports.

```swift
import ModoraRouter
import ModoraService
```

For all three features without UI, add and import `ModoraModule` as well. The full and UI entries already export all three features. Keep their existing imports. Rebuild all clients after upgrading. Each window still uses one `ModoraManager` and one command queue.

| Capabilities | Minimal declaration |
| --- | --- |
| Modules | `@BizModule` or `@SubApp` |
| Routes | `@RouteProvider` and `@Route` |
| Services | `@Service` or `ServiceFactory`, with property wrappers |
| Modules and routes | A sub-application’s route methods or a group bound to that sub-application |
| Modules and services | Inject services into a module or provide services from it |
| Routes and services | Return an injectable object or call `RouteContext.resolve` |
| All three | Activate the route owner and prepare dependencies before committing the result |

The [seven combination examples](../Tests/Combination.swift) use one manager to verify module dependencies, cleanup after failed routes, and session service reuse. The test harness uses conditional compilation to select features. Application code can import the selected modules directly.

Declarations install the features they use. Manual types and macro discovery share registration identities, so there is no feature list to maintain. Each window owns its route index and resource scopes. On failure, Modora releases candidate resources, rolls back modules, then restores service caches. Application code must compensate for external effects such as requests already sent.

For selective imports, use lifecycle and event protocols from `ModoraModule`, `TypedRoute`, `ActionRoute` and `RouteContext` from `ModoraRouter`, and `ServiceScope` and injection wrappers from `ModoraService`. Update imports and explicit `ModoraCore.` qualifications for these types. The full entry point keeps its existing syntax.

For a top-level final class with a no-argument initializer, use `@Service(UserProviding.self, scope: .application)`. To register the concrete class itself, omit the contract and write `@Service(scope: .scene)`. The default scope is `.session`. Constructing a standalone service does not trigger module lifecycle callbacks.

```swift
import ModoraService

protocol UserProviding: AnyObject {}

@Service(UserProviding.self, scope: .application)
final class UserService: UserProviding {}

@MainActor
final class ProfileModel {
    @Injected var user: any UserProviding
}

@MainActor
func makeProfile(in modora: ModoraManager) throws -> ProfileModel {
    try modora.installApplicationServices()
    return ProfileModel()
}
```

Use a factory for initializer arguments. Resolve dependencies through its parameter so Modora can detect cycles and scope conflicts. Avoid capturing shorter-lived objects from outside the factory. Those references are invisible to the dependency tracker. Register each contract once.

```swift
@MainActor
func makeManager() -> ModoraManager {
    let factory = ServiceFactory(ProfileStore.self, scope: .session) { dependencies in
        ProfileStore(user: try dependencies.resolve(UserProviding.self))
    }
    return ModoraManager(services: [factory])
}

final class ProfileStore {
    let user: any UserProviding

    init(user: any UserProviding) {
        self.user = user
    }
}
```

- Call asynchronous APIs on the main actor. Avoid reading injected properties in `init` or waiting on the same manager’s queue inside `prepare`. Fetching a module instance through `service` retains it like an explicit start.
- `.application` shares within one ApplicationContext. Reuse the same manual factory value to share it across windows. `.scene` ends on disconnection, `.session` on session reset, and `.transient` creates a new value each time. `.module` requires a real module. `.page` requires a page, binding or route result context. Use `.page` for per-request caching in standalone routes.
- Create window objects inside `withServiceScope`. Use `resolveScoped` and retain the returned `ScopedValue` when a value result needs cleanup.
- When migrating from 0.6.x, `modules` still includes route group descriptors. `instances` contains only real module instances. Standalone services stay outside the module list. Avoid deriving instance counts from descriptor counts. Return Void from handwritten actions. Legacy Any-erased handlers validate results after execution. Modora never retries external actions automatically.

### Initialization, rollback and destruction

1. Modules activate in dependency order. If Orders depends on User, User completes `prepare()`, `moduleDidCreate()`, lifecycle synchronization and its creation event before Orders enters `prepare()`. The sub-application is created before `home` or a bound route runs. Use construction and injection only to assemble dependencies.
2. Dependencies requested by the screen finish preparing before presentation. On failure, Modora keeps the previous screen and cache, cleans up new instances in reverse dependency order and drops startup and navigation commands issued by the failed callbacks. Independent user requests still run. Created modules can receive compensating destruction callbacks. Business code owns external effects such as network requests and persistent writes.
3. Failed `@LazyInjected` lookups can be retried. Concurrent readers of one property share a load. Cancelling one waiter preserves other valid requests. When the last waiter leaves, the load loses permission to commit. A factory that injects an object into its own strong property triggers `circularDependency`, including through protocol aliases.
4. Application factories shared within an `ApplicationContext` must use consistent transitive dependencies. Reuse manual factory values. Give windows separate `ApplicationContext` instances when their configurations differ. Inconsistent lookups throw `incompatibleServiceConfiguration`. Handle this new case in exhaustive switches over `ModoraError`.
5. `service` reads committed standalone cache entries on the window queue. Waiting for services or routes on the same window during preparation or creating a cross-window wait cycle triggers `serviceInitializing`. Once preparation finishes, child tasks that inherited the context can access a valid window. The host owns cancellation and origin tracking for detached work.
6. Standalone actions taking only a request and requiring no services skip screen allocation while retaining access and cancellation checks. Only direct action lookups consume prefetched values. Calling `destroyInstance` on a visible standalone route exits the screen and clears history. Separately resolved components retain their own scopes. Call `unload` to disable registration.
7. `startupMetrics[id]?.totalDuration` reports seconds from preparation through the end of the creation event. Look up the same module ID in `startupMetrics` for preparation, creation, lifecycle synchronization and total durations. These exclude screen rendering.

### Sub-application entry validation

The Module product in SwiftPM and CocoaPods provides the optional `SubApplicationEntryValidating` protocol. Existing sub-applications need no empty implementation. The [Notes example](../App/Features/Notes.swift) checks an injected dependency.

```swift
import ModoraModule

@SubApp
final class Orders: SubApplication, SubApplicationEntryValidating {
    enum AccessError: Error {
        case signedOut
    }

    var isSignedIn = false

    func validateEntry() async throws {
        try Task.checkCancellation()
        guard isSignedIn else {
            throw AccessError.signedOut
        }
    }
}
```

The example represents sign-in state with a Boolean. In a real project, read it from an injected session service. Validation runs after page construction and dependency preparation. To prevent construction and its side effects, use `shouldOpenModule` or `shouldOpenRoute`.

- Validation runs on first presentation, entry from another sub-application and back navigation. It skips page changes within the same sub-application, prewarming, standalone routes, `resolve` and `perform`. Throw to reject entry and preserve the current page and history. Modora preserves `ModoraError` and reports other business errors and timeouts as `navigationRejected`.
- When A exits for the last time and B enters for the first time, the sequence is A.`subAppWillExit()` → B.`subAppWillEnter()` → A.`subAppDidExit()` → publish B → B.`subAppDidEnter()`. These callbacks describe logical presentation. Use them to hand off shared application state. A retained page can become hidden earlier. Manage page resources according to [visibility](#page-tasks-and-resource-lifetime).
- If you previously unloaded an application in `subAppWillEnter()` to prevent entry, move the check to `validateEntry()` and throw. Navigation and unload requests from committed callbacks are queued. Sign-out and window disconnection immediately invalidate further presentation. Delivered callbacks cannot be undone.
- Set `ModoraConfiguration.timeout.entryValidation` in seconds per window. The default `nil` sets no deadline. Nonpositive or nonfinite values reject immediately. A timeout, disconnection or external unload of an affected dependency revokes write access and requests cancellation. Once business code yields the main actor, the queue can proceed without waiting for that task to return.
- `await modora.waitUntilIdle()` waits for the queue to drain. From the host, use `await modora.waitForCleanup()` to wait for physical cleanup. Resources stay alive until the task exits. Reentering the same cached instance can report `.busy`. Honor cancellation and avoid waiting for this window’s services, routes or cleanup during validation. Your code must manage synchronous blocking, tasks that never return, `Task.detached` and external side effects.
- The optional `modora.onEntryValidationFailure` receives the module descriptor and `.timedOut`, `.busy`, `.cancelled` or `.rejected(underlying:)` after logical rollback. Cancellation here means that the validator threw `CancellationError`. Invalidated transactions do not report errors to a new session. The existing error channel remains compatible. Avoid logging raw business errors in production.

### Sessions, unloading and recovery

- With or without a Scene, `resetSession()` prevents tasks from the old session from submitting business operations to the same manager. Call `startSession()` from the host after authentication. To wait for event handlers and deferred destruction, call `await modora.waitForCleanup()` outside the container.
- A regular `Task` created inside a module callback inherits the instance identity. Re-enabling the same type does not restore permissions to the old instance. Reserve destruction and release callbacks for cleanup. Cancel your own detached tasks, network requests and third-party callbacks in `context.onRelease`.
- Within one manager, a failed transaction discards derived pause, enable, unload, destroy, start and navigation requests. Event completions still run once, without restoring permission to restart failed work. A host may submit an independent recovery request from `onDiagnostic` after activation fails. This callback also receives ordinary logs, so distinguish errors and avoid retry loops.
- `ApplicationContext.releaseUnusedServices()` preserves application services leased by active windows and their transitive dependencies resolved through factories. Call it again after the last window releases its leases to remove unused entries.

## Resolving services on demand

```swift
@MainActor
final class OrderViewModel {
    @Injected var orders: any OrderReading
    @OptionalInjected var preview: (any OrderReading)?
    @LazyInjected(OrderReading.self) var deferred

    func load() async throws -> any OrderReading {
        try await deferred.value
    }
}
```

- Retain the manager in the host and call `try modora.installApplicationServices()` once at startup. Create an ordinary `OrderViewModel()`, controller or view. Only standalone `.application` services are visible by default. Calling `modora.removeApplicationServices()` revokes access for existing objects even after reinstallation.
- For a specific window, use `let model = try modora.withServiceScope { OrderViewModel() }` at the host window boundary. This synchronous closure also permits standalone `.scene` and `.session` services. Creation fixes the source. Child tasks do not inherit the window. Recreate these objects after session reset or disconnection. SwiftUI hosts can pair `.modoraInjection(modora)` with `ModoraInjectedView { OrderCard() }`. UIKit hosts can create screens inside the scene adapter’s `make` closure.
- For ordinary objects, `@Injected` resolves synchronously on first read. Reserve it for guaranteed services. Reading without a valid source or available service triggers a precondition failure. Use `@OptionalInjected` for fallible access. It returns nil on failure. For diagnostics use `try $orders.value()` or `try $preview.value()`.
- Concurrent reads of `try await deferred.value` on one property share a load. Cancelling the last waiter withdraws the request. Synchronous reads never wait for asynchronous preparation or take over an active transaction.
- To prevent service creation during page construction, warm up a standalone service with `try await modora.service(OrderReading.self)` and use `try modora.withReadyInjection { CachedOrdersModel() }` for a model with **only synchronous properties**. A registered but cold dependency causes construction to throw `InjectionError.notReady` even for an optional property. An unregistered optional service returns `nil`. The model above contains `@LazyInjected`, so use `withServiceScope` to allow loading on first access.
- Declare constructor dependencies using `ServiceFactory.typed(ProfileStore.self, scope: .session, constructor: ProfileStore.init)`. Run `try modora.validateServiceGraph()` to check declared edges for missing services, cycles and invalid lifetimes. Application installation also runs this check. Dynamic dependencies inside ordinary factory closures are checked during resolution. Use constructor parameters or `ServiceDependencies` for shared services. Wrappers created inside shared factories do not inherit the requesting page’s source.
- Modules, routes and `make` still prepare synchronous dependencies during construction and roll back on failure. Committing a route cannot guarantee future reads by new objects. Release any strong references you keep after a page closes.

### Session changes, cancellation and migration

| Scenario | Behavior and guidance for 3.2.0 |
| --- | --- |
| Account switch | `resetSession()` immediately hides the previous session cache from new models. Cleanup follows in queue order. Optional reads can return nil during this interval. If the next operation needs the new service, wait for `await modora.waitUntilIdle()` in the host before reading from the new model. |
| Cancellation | Cleanup in a cancelled task can still synchronously read committed entries from a valid source. Creating a service or loading asynchronously requires an active task. Use optional properties or throwing projections across cancellation and sign-out boundaries. |
| Multiple windows | Create and return a fresh object inside the owning window’s closure. Do not pass prebuilt objects through `make`. Modora checks direct reference roots. It cannot establish the origin of arbitrary value types, nested fields or externally constructed objects. Registered application services can still be shared across windows. |
| Manual injection | Delivering the same reference more than once within a synchronous transaction runs its manual hook once. Nested binding errors roll back the transaction. Cyclic bindings are rejected. Keep an explicit `ServiceInjectable` implementation to bind prebuilt objects. |
| Actions | Declare indirect required dependencies in `ActionRoute.requiredServices` or call `context.resolve` directly in the route method for macro discovery. Temporary objects inside actions use ordinary service sources. Do not rely on implicit page injection for undeclared window services. Keep external operations such as payments and network writes idempotent. |

The host installs and removes the application service source. Ordinary tasks inherited from a rolled-back transaction, retired module or expired session cannot revoke the new source. Do not delegate removal to `Task.detached`, which does not inherit the framework’s task-local identity.

Service preparation finishes after screen construction and before presentation. You can assemble dependencies during synchronous construction. Run operations that need asynchronous preparation results after presentation. If a module needs a lazy dependency in `prepare()`, declare it as required to avoid waiting on the same queue. The synchronous injection context is valid only during construction.

The `.page` scope of `ServiceFactory` lets a screen and its models share an instance. Reopening the same route creates a fresh instance. When the screen exits, construction rolls back, a module unloads, or the session resets, Modora clears the screen’s bindings and runs `context.onRelease`. Modules cannot inject page-scoped factories directly. The existing `.application`, `.scene`, `.session`, `.module`, and `.transient` scopes retain their behavior. Release strong references held by your own code. If your project switches exhaustively over `ServiceScope` or `ModoraError`, add cases for `.page` or `.alreadyBound` as appropriate.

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

@MainActor
final class OrderModel {
    @Injected private var service: any OrderReading

    func title(for id: String) -> String {
        service.title(for: id)
    }
}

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
        let model = OrderModel()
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

- Use the built-in container or a custom `ModuleNavigator`. Create the page and its model inside the route factory.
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

`canOpen` returns `false` for actions, invalidated routers, and background or paused windows. It cannot predict authorization decisions, factory errors, or whether the host can present the returned UI type. Opening a screen and resolving a result both run access checks. Asynchronous resolution and action failures propagate to the caller. Avoid awaiting a request on the same queue inside a module’s `prepare()`. Check `configurationIssues` for registration conflicts and inspect the actual request error for execution failures. A negative lookup cannot distinguish a never-registered route from an unloaded one.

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

**SwiftUI** contracts can use `Output = AnyView`. Create the view inside the route factory with `try context.view(OrderBadge())`. Import `ModoraSwiftUI` or `Modora`.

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

See the runnable three-module example in [Contracts](../Tests/RouteModules/Contracts.swift), [Caller](../Tests/RouteModules/Caller.swift), and [Implementation](../Tests/RouteModules/Feature.swift).

## Requests, navigation results and optional products

Existing `open`, `perform`, `resolve`, injection and registration declarations continue to work. Run these examples on the main actor with your own order and address types. All budgets are optional and measured in seconds.

```swift
import ModoraRouter

var options = ModoraConfiguration()
options.maximumPendingRequests = 64
options.timeout.queueWait = 3
options.timeout.navigationDeferral = 30
options.timeout.operation = 10
options.timeout.total = 35
let modora = ModoraManager(configuration: options)
try modora.validateOrThrow()

let request = modora.submit(OrderDetailRoute(orderID: "123"))
let token = try await request.value()
```

- Use `router.open(route)` for fire-and-forget navigation. Use `router.submit(route)` to keep a handle and `try await request.value()` to read its receipt. Use `try await router.openAndWait(route)` for a single wait. These page APIs preserve the source across review and suspension. Host code can continue using `modora.submit` and `modora.openAndWait`.
- The token confirms logical presentation and delivery to the configured navigator. It does not wait for animation or a business result. Report completed native dismissals with `modora.presentationDidDismiss(token)`. Skip cancelled gestures. Stale tokens are ignored.
- All readers of one handle share a terminal result. Cancelling a wait before commit can cancel the request for everyone. Once the destination commits, automatic cancellation of the originating `router.task` preserves the receipt and callback subscription. A background window can still delay delivery. Configure `timeout.navigationDeferral` to bound this wait. Replacement, timeout and disconnection can still fail it.
- To withdraw a pending request, call `request.cancel()`. After delivery this explicitly unsubscribes callbacks without popping the page. Keep the handle when cancellation matters. Awaiting a receipt does not renew the previous page’s permission to update its UI.
- New budgets and capacity default to `nil`. `queueWait` measures queue time, `navigationDeferral` limits activation waits and `total` runs from submission through the transaction. The earliest deadline wins. Capacity never blocks lifecycle, system completions or cleanup. Synchronous blocking work cannot be preempted. Observe `onRequestEvent` for request IDs and queue, construction, preparation and rollback durations. Service work may overlap those phases.
- `configurationIssues` and `validateOrThrow()` inspect known catalog issues without creating business objects. Dynamic factories and conditional dependencies are still checked at resolution.

```swift
struct PickAddress: ResultRoute {
    typealias Result = Address
}

let address = try await modora.openForResult(PickAddress())
```

Register `PickAddress` as a page. The destination uses its own `router.finish(PickAddress.self, returning: selectedAddress)` or `router.cancelResult()`. The host decides how to return. The one-shot result waits outside the navigation transaction. Replacement, unload, reset and disconnection cancel outstanding results. The request budget does not limit user interaction time.

### Page callbacks

Define `Callbacks` on the route and keep the existing `@Route` registration. A single value or enum event uses a trailing closure. A struct with key paths supports independent handlers. The examples show the contract, caller and destination. Open and emit on the main actor.

```swift
struct CityPicker: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

struct EditOrder: CallbackRoute {
    let id: String

    struct Callbacks {
        var onSaved: ((String) -> Void)?
        var onRefresh: (() -> Void)?
    }
}

struct TrackOrder: CallbackRoute {
    enum Event {
        case paid(String)
        case cancelled
    }

    typealias Callbacks = (Event) -> Void
}
```

Choose one call at the originating page. A page can use its own `router.open` in place of `modora.open`.

```swift
modora.open(CityPicker()) { city in
    print(city)
}

let request = modora.open(
    EditOrder(id: orderID),
    callbacks: .init(onSaved: { [weak self] id in
        self?.refreshOrder(id)
    })
)

modora.open(TrackOrder()) { event in
    switch event {
    case .paid(let id):
        print(id)
    case .cancelled:
        break
    }
}
```

Each destination emits only its own contract using its page router.

```swift
router.emit(CityPicker.self, value: city)
router.emit(EditOrder.self, callback: \.onSaved, value: orderID)
router.emit(EditOrder.self, callback: \.onRefresh)
router.emit(TrackOrder.self, value: .paid(orderID))
```

- Use ordinary synchronous closures returning Void with zero or one argument. Group related values in a struct. Export the contract, members and explicit public initializers across modules.
- Delivery starts after successful navigation settlement. Construction, interception, rollback, stale windows, recursive emission and absent handlers return false without buffering. Delivery does not wait for a UI animation to finish.
- Keeping the request is optional. Before delivery, `request.cancel()` cancels the pending request where possible. After success it unsubscribes without dismissing the page or changing the receipt. Replacement, unload, reset and disconnection end delivery. Back navigation creates a fresh page without the old subscription.
- Subscribed requests bypass coalescing and reject redirects. Suspend and resume the original request for login. Use `openForResult` for one result. Actions and independently resolved components have no page subscription. Keep closures out of route fields because history retains the request. Capture owners weakly and manage any tasks started by a handler.
- Each SwiftUI preview can retain a separate test manager at its root. Pass it into the preview view and create window-bound models inside `withServiceScope`. A manual configuration uses `ModoraManager(types: [], services: [...])` without registration attributes. The build still includes the macro plugin.

```swift
import ModoraService
import ModoraTesting

final class PreviewTitle {
    let text = "Preview"
}

@MainActor
func previewManager() -> ModoraManager {
    ModoraManager.testing(types: []) {
        $0.override(ServiceFactory(PreviewTitle.self, scope: .application) {
            PreviewTitle()
        })
    }
}
```


### External links

Select `ModoraDeepLink` in SPM or `Modora/DeepLink` in CocoaPods. Links construct requests. Register the page for the same `OrderRequest` with your usual `@RouteProvider`. Existing `@Registered + DeepLinkMapping` declarations and explicit mapping allowlists remain supported.

```swift
import Foundation
import ModoraDeepLink

enum OrderSource: String { case message, web }

struct OrderRequest: ModuleRoute {
    let id: Int
    let source: OrderSource?
}

@DeepLinkProvider
enum OrderLinks {
    @DeepLink("/order/detail", "/orders/:orderID", aliases: ["id": "orderID"])
    static func detail(id: Int, source: OrderSource? = nil) throws -> OrderRequest {
        guard id > 0 else { throw DeepLinkError.invalidParameter }
        return OrderRequest(id: id, source: source)
    }
}

let links = try DeepLinkResolver(origins: ["myapp://app"])
try await modora.open(url, using: links)
```

Both URLs below produce the same request. Configure URL Types or Associated Domains in the host and send each URL to the receiving window. The demo accepts `modora-demo://notes/draft/Hello` and `modora-demo://notes/draft?title=Hello`.

- `myapp://app/order/detail?orderID=10086&source=message`
- `myapp://app/orders/10086?source=message`

For simple requests, annotate a non-generic route struct with `@DeepLink("/orders/:id")`. Use the static method above for custom conversion. Choose one form per mapping. Overlapping paths fail resolver initialization. Macros require static paths and literal defaults. Missing fields may use optionals or defaults. Malformed values fail. Supported types include integers, finite floats, Bool, UUID, String, raw-value enums and custom `DeepLinkDecodable` values.

Origins match scheme, host and port. Cache separate resolvers for different permissions and filter declarations with `DeepLinkPolicy.includes`. Paths and queries decode once and preserve literal `+`. Duplicate keys, traversal and oversized input fail. Macros reject unknown fields by default. Use `route(forString:)` to catch invalid percent escapes in raw text. Submitting the output of `route(for:)` manually creates an internal request. Always use `open(_:using:)` for external navigation and avoid logging raw URLs or credentials.

### Asynchronous route interception

Only Router is required. Install checks per window in array order. The host supplies `showLogin` and invokes its completion on the main actor. Capture the host weakly if it owns the manager.

```swift
@MainActor
final class Access: RouteInterceptor {
    var authenticated = false

    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard context.route is OrderRequest, !authenticated else { return .allow }
        return context.intent == .open ? .suspend(RouteRequirement("login")) : .reject
    }
}

let access = Access()
modora.setRouteInterceptors([access]) { ticket in
    showLogin { success in
        if success { access.authenticated = true }
        if success { ticket.resume() } else { ticket.cancel() }
    }
}
```

- Checks run before transactions and release the window queue while waiting. Return a decision without submitting nested navigation. Existing synchronous checks still run. `canOpen` only reports reachability.
- Normal pages support `.redirect(route)` and suspension. Redirects restart checks and reject repeated types and excessive hops. External redirects require explicit approval at each hop via `RouteReviewOptions.permitsExternalRedirect`. `openForResult` can suspend but cannot redirect. Back, sub-application home, `resolve` and `perform` accept allow or reject only.
- By default, the latest suspended request wins for the same window, source page, resolver and requirement. Tickets are single-use. Resume restarts all checks. Reset, disconnection, affected module unload and policy replacement revoke pending checks. Configurable defaults are 15 seconds for review and 120 seconds for suspension. The original total deadline still applies. Business tasks must cooperate with cancellation.
- `waitUntilIdle()` waits for active checks and skips suspensions. Await the request for its final outcome. `RouteReviewOptions.observe` emits parameter-free events. Tests can use `ModoraTesting.EventRecorder<RouteReviewEvent>`.
- Opt into `CoalescingRoute` to share pending internal page navigation within one window and session before execution. Include all presentation and authorization fields in `coalescingKey`. Cancelling one subscriber leaves the others intact. External URLs, page routers, interactions and actions never coalesce.

### Share sign-in across requests

Only Router is required. Reuse `Access` above and replace its installation with the following code. The host provides a main-actor `signIn() async throws -> Bool` function to present the UI, authenticate and update its session. The host defines the requirement name, here `login`.

```swift
let access = Access()
var options = RouteReviewOptions()
options.order = .submissionOrder
options.requirementRecovery = .waitUntilActive
options.coordinate(RouteRequirement("login")) { [weak access] in
    let success = try await signIn()
    try Task.checkCancellation()
    if success { access?.authenticated = true }
    return success
}
modora.setRouteInterceptors([access], options: options)
```

- Overlapping suspensions share one handler within the same manager, session, source page, resolver and requirement. Internal navigation and external links stay separate. Use distinct requirements or resolvers for different permission domains.
- Returning `true` restarts all checks for each request. Repeating the same requirement on that request fails with `RouteAccessError.denied` to avoid a sign-in loop. Returning `false` denies all remaining requests. Thrown errors propagate to each waiter.
- Each request keeps its own deadline, cancellation and result. When the final waiter leaves, the framework requests cancellation of the host task. Respond to cancellation, dismiss the UI and check the session before updating authentication state. Avoid navigation from the handler and strong captures of the host or manager.
- Use `.submissionOrder` for ordered admission or `.completionOrder` for independent admission. Suspended requests yield their position. `.latestOnly` replaces older ordinary navigation. Unconfigured requirements still use `onSuspend`. Each admitted route gets its own transaction. If one page fails to build, it rolls back independently.
- If a check started before a matching sign-in completed and later requests that same sign-in, Router runs the checks again. It does not cache credentials. Register distinct conditions for sequential steps such as sign-in and identity verification. The same request cannot initiate a completed step again.
- Keep authentication state in the host's session service. Only commit success for the current session. A cancelled prompt must not sign out an already authenticated user. A window has separate limits for checks and shared handlers, each using `taskLimits.perWindow`. Replacing a policy cancels pending requests. A handler continues to occupy its slot until it exits. A full budget fails with `RequestFailure.capacity`.
- Select “共享登录示例” in the SwiftUI demo or “会员” in the UIKit demo. Each uses two independent routes and simulated sign-in.

#### Restoring a shared request

`RouteReviewOptions.requirementRecovery` applies after a coordinated requirement succeeds. Ordinary navigation and manual tickets retain their existing behavior.

| Policy | Window inactive at recovery |
|---|---|
| `.followNavigation` (default) | Use the existing navigation policy. Under `.whenActive`, only the last deferred navigation survives. |
| `.waitUntilActive` | Keep each request separately until activation, then validate the source and rerun all checks. The original total deadline and the activation wait budget apply. |
| `.cancel` | End the request with `CancellationError`. |

Plain Swift without an attached scene needs no activation notification. Disconnecting, resetting the session, replacing the policy or unloading an affected module revokes pending requests. A handler completing successfully does not guarantee presentation.

#### Diagnostics and testing

Use `options.observeRequirement` to observe group creation, joins, departures and completion. Each `RequirementEvent` carries a random group ID, member count, elapsed seconds and optional failure category. No URL, credential, condition name or raw error is included. Use `options.observe` for individual request outcomes.

Tests can import the optional `ModoraTesting` product and use `RequirementTestGate` without a login screen. Install the handler before submitting a protected route. The following test uses the same `Access` and an existing protected `order` route.

```swift
let gate = RequirementTestGate()
let access = Access()
var options = RouteReviewOptions()
options.coordinate(RouteRequirement("login")) {
    try await gate.wait()
}
modora.setRouteInterceptors([access], options: options)
let request = modora.submit(order)
try await gate.waitUntilStarted()
access.authenticated = true
gate.succeed()
_ = try await request.value()
```

### Review order and timing

Choose an admission policy per window for rapid navigation. The example below keeps only the latest selection. Present login from the host. Opening another ordinary page through the same manager also replaces the original request.

```swift
var options = RouteReviewOptions()
options.order = .latestOnly
modora.setRouteInterceptors([access], options: options) { ticket in
    showLogin { success in
        if success { access.authenticated = true }
        if success { ticket.resume() } else { ticket.cancel() }
    }
}
```

| `order` | Behavior |
| --- | --- |
| `.completionOrder` | Default. Each request rejoins the queue as soon as it passes review. |
| `.submissionOrder` | Review concurrently and admit in submission order. Suspended or inactive requests yield their place and restart checks on resume. Cancelling or failing the head releases the next request. |
| `.latestOnly` | A new navigation entering review replaces older pending or suspended navigation in this window. Replaced requests throw `RequestFailure.replaced`. |

These policies apply before transactions to ordinary pages, sub-application home and back navigation with interceptors installed. Interactions, `resolve` and `perform` remain independent. Committed pages are preserved. Waiting for admission uses the queue budget. Foreground deferral retains the existing single slot.

Correlate `RouteReviewEvent.failure` with `onRequestEvent` by request ID. Review failures expose categories only, including denial, replacement, cancellation, check timeout and suspension timeout. `queueDuration` measures queueing alone. `reviewDuration`, `suspensionDuration`, `activationDuration` and `executionDuration` measure review, suspension, activation or delivery wait, and command execution in seconds. Transaction details in `timings` overlap execution and should not be added again.

### Tests and previews

Add `ModoraTesting` to the SPM test target or use `Modora/Testing` with CocoaPods. It only depends on Core. Select Service separately to replace factories. Use `ModoraManager.testing()` for an isolated preview, `disable` to filter declarations, `NavigationRecorder` for tokens, `TestRecorder` for lifecycle and transactions, and `TestClock` to advance time in injected fakes. Test environments leave the global discovery snapshot unchanged.

```swift
import ModoraTesting
import ModoraService

try await ModoraManager.withTestManager(configure: {
    $0.override(ServiceFactory(OrderReading.self, scope: .session, make: { FakeOrders() }))
}) { manager in
    let reader = try await manager.service(OrderReading.self)
    // ...
}
```

The default `Modora` entry point excludes both products. For full UI with links, explicitly use `pod 'Modora', :subspecs => %w[SwiftUI UIKit DeepLink]`. Add testing support only to test targets.

Run the following inside an async, throwing test on the main actor. The [complete example](../ModoraTests/Composition/TestRecorderTests.swift) replaces the profile service, opens a route and verifies the page token. For a SwiftUI preview, see [ServiceExample](../App/ServiceExample.swift), which uses an isolated manager and a local factory without adding Testing to the app.

```swift
import ModoraTesting
import ModoraRouter
import ModoraService
import XCTest

let navigation = NavigationRecorder()
let manager = ModoraManager.testing(types: [ProfileRoutes.self], navigator: navigation) {
    $0.override(ServiceFactory(ProfileName.self, scope: .scene) { ProfileName("Preview") })
}
let recorder = TestRecorder(manager)
defer { recorder.stop() }
let token = try await manager.openAndWait(ShowProfile())
let event = try await recorder.waitForRequest(timeout: 3) {
    $0.destinationPresentationID == token
}
XCTAssertTrue(event.succeeded)
XCTAssertEqual(navigation.tokens, [token])
XCTAssertEqual(recorder.transactions.last, .committed)
```

`waitForRequest` checks recorded events first, then waits without consuming the event. The timeout is in seconds and throws `TestRecorder.WaitError.timedOut`. Cancellation or stopping a pending wait throws `CancellationError`. Match a specific identity when requests overlap. To start a separate phase, stop the recorder and create another one. For release assertions, close the page, await the appropriate completion and check a weak reference after dropping test-owned references. An event alone does not prove release.

Match the token from `openAndWait` or `NavigationRequest.value()` against `destinationPresentationID`, never the request ID. Merged requests can share a presentation, and an older request can finish later.

Multiple recorders can share a manager without replacing host callbacks. Each starts with a lifecycle snapshot. Request recipients are selected at termination. A recorder created inside completion receives no earlier request. Delivery is asynchronous, so wait for a request event when asserting requests. Calling `stop()` repeatedly is safe and preserves history. Stopping or releasing a recorder suppresses pending delivery. Release long-lived recorders when done to bound history.

### Build checks

Run these commands from the framework source tree with the files in your build. Scan each target separately to preserve module identities. Generate a manifest per module, then combine them and compare against newline-separated `ModoraTypeRegistry.snapshot.registrationNames` from the same test host build. Check `snapshot.issues` first. Private types may include compiler context in reflected names.

```bash
Tools/modora validate Sources/*.swift
Tools/modora graph Sources/*.swift --output graph.json
Tools/modora manifest --module "$PRODUCT_MODULE_NAME" Sources/*.swift --output expected.txt
Tools/modora verify expected.txt actual.txt --baseline reviewed.txt --report identity.json
Tools/modora graph --module "$PRODUCT_MODULE_NAME" Sources/*.swift --report checks.json
```

Keep an independently reviewed manifest per configuration and architecture. Generate it from a known complete build and review changes separately. Omit `--baseline` for a two-way comparison. The optional JSON report distinguishes failed, incomplete and passed checks. Fail CI on a nonzero exit or a missing, unfinished or unexpected report. Explicit local constructors and typed closures expose dependencies. Dynamic factories and unresolved external types require runtime checks. Use `--partial --report checks.json` when scanning only part of a service catalog. Required injection failures report the type and a safe category. Use `try $property.value()` to handle the original error.

Match the target SDK, architecture, search paths and compilation conditions when evaluating branches. Dynamic types, helpers and aliases may exceed syntax analysis. Offline binary checks verify record counts per architecture and cannot establish identity on their own.

### Multi-target injection checks

The [four-target example](../Examples/Targets) compiles Contracts, Provider, Caller and App independently. Run this offline from the repository root with Xcode installed. The script checks a complete product and a second one missing Provider.

```bash
bash Tests/TargetCatalog.sh
```

Run `catalog` once per target, including targets with no registrations. Supply the actual Swift files, `CONFIGURATION`, `SWIFT_TARGET` (the compiler target triple), SDK, search paths and compilation conditions for that target. Use an empty catalog directory per product and build. Then run `audit` once for the linked product. After checking that the registry snapshot has no issues, export its registration names to `actual.txt`, one per line. Keep the final report outside the input directory.

```bash
Tools/modora catalog --module "$PRODUCT_MODULE_NAME" Sources/*.swift \
    --report "$CATALOG_DIR/$PRODUCT_MODULE_NAME.json"

Tools/modora audit "$CATALOG_DIR"/*.json --actual actual.txt \
    --complete --strict --report audit.json
```

[Xcode example](../Examples/Targets/check.sh). Choose an absolute directory shared by the participating targets and unique to this product build. Set `PRODUCT_CHECK_DIR` to that directory. Before each target runs the following phase, write its ordered, absolute Swift inputs to `$PRODUCT_CHECK_DIR/lists/$PRODUCT_MODULE_NAME.txt` and export its Swift target triple as `SWIFT_TARGET`. Keep Xcode’s configuration and compilation conditions.

```sh
export MODORA_CHECK_DIR="$PRODUCT_CHECK_DIR"
Examples/Targets/check.sh catalog
```

After linking, export registration names from the same product. Run the following in a separate integration step from the repository root. Both commands assume a local checkout.

```sh
MODORA_CHECK_DIR="$PRODUCT_CHECK_DIR" Examples/Targets/check.sh audit --actual "$MANIFEST" --complete
```

#### Upgrading from 2.6

Regenerate every catalog with the same tool. The outer JSON schema remains at 1. Graph version 3 adds one binding per explicitly bound route group and distinguishes unknown service providers from other unresolved declarations. Older catalogs still support identity checks but leave the audit incomplete. Keep unrelated JSON outside the catalog directory.

For automatic discovery, `--combined` reports a missing `@RouteProvider(Shop.self)` owner if the product identifies the target but does not register it. Omitted and explicit `nil` owners are independent. For manual installation or filtered route sets, use `--complete` and check `configurationIssues` on the configured manager. An unresolved target remains unverified. Registration alone does not prove a route is enabled in a particular window.

A dynamic URL pattern or unknown constructor arguments no longer hide an unrelated missing required service. Unknown providers can still supply a missing contract. A confirmed error returns 1 even when other facts remain unresolved. Invalid inputs return 2. Strict mode returns 3 for incomplete checks without confirmed errors.

The tool follows explicit `ServiceFactory.typed` parameters, propagates lifetime restrictions through transient factories and checks module ownership. Use module-qualified contract names for cross-target references. Swift aliases, dynamic factories, conditional registration and runtime-only mappings need runtime tests. Keep `try manager.validateServiceGraph()` in the integration host.

Use `--combined` **only** when the static service catalog is complete and all declared routes and URL templates are active together. It implies `--complete`. For separate resolvers or filters, use `--complete` alone. Possible route or URL overlaps then remain unverified. A product manifest cannot establish resolver policy.

For Xcode, reuse one local UTF-8 list per module, one absolute Swift path per line in compiler input order. Keep lists separate from JSON output. Missing lists or mismatched counts are rejected. Paths are printed locally and omitted from reports.

```sh
Tools/modora catalog --module "$PRODUCT_MODULE_NAME" "@$LISTS/$PRODUCT_MODULE_NAME.txt" \
    --report "$CATALOG_DIR/$PRODUCT_MODULE_NAME.json"
Tools/modora audit "$CATALOG_DIR"/*.json --actual actual.txt \
    --combined --strict --source-lists "$LISTS" --report audit.json
```

Targets may use different flags. Duplicate modules and mixed configurations, architectures or platforms are rejected. Locations use a zero-based file index in input order and one-based lines and UTF-8 columns. Only local diagnostics include source paths. A catalog records scan success. Only an audit checks the linked identities.

Use `--complete` only when all statically supplied services and participating modules are present and the unqualified wrappers are Modora’s. A confirmed missing required service fails the audit. Optional and lazy uses are reported separately. Uncertain short names, dynamic registrations and generic required contracts remain unverified. Without `--complete`, results stay incomplete. Strict mode returns 3 for incomplete checks. Use sites never create factory edges. A match cannot prove a factory will succeed or a scope will still be valid when accessed. Exercise those cases at runtime.

### Registration checks and diagnostics

Run these commands from a source checkout with the files compiled into one target. The tool uses the selected Xcode and does not install packages or launch your app. Export one name per line from `ModoraTypeRegistry.snapshot.registrationNames` in the matching test host after checking that `snapshot.issues` is empty. For multiple modules generate a manifest per target, combine them and run `verify`.

```bash
Tools/modora doctor --module "$PRODUCT_MODULE_NAME" Sources/*.swift
Tools/modora doctor --strict --module "$PRODUCT_MODULE_NAME" Sources/*.swift \
  --actual actual.txt --report checks.json
Tools/modora verify --strict expected.txt actual.txt --report identity.json
```

Without `--actual`, doctor reports incomplete runtime coverage. Strict mode returns 3 for incomplete checks, including partial catalogs and unresolved dynamic dependencies. A successful check returns 0. Reject any other exit, missing report or status other than `passed` in a release check. Existing commands retain their default exit behavior. Strict verification rejects aliases of the same input file. Independent files alone cannot prove their provenance. Regenerate both inputs from the same build and use an independently reviewed `--baseline` to catch omissions common to both.

Run static checks on declarations enabled together. If a runtime allowlist separates overlapping DeepLinks, test each policy independently. Dynamic factories require runtime tests. For macro failures compare `xcode-select -p` and `xcrun swiftc --version` with the build environment before rebuilding.

The Demo only logs diagnostics in Debug. Group events by window, match review and request events by request ID and join `onRequestEvent` to `onDiagnosticEvent` by `operationID` when present. Rejection before a transaction begins can leave this ID empty. Do not infer order from log delivery or log raw URLs, errors or payloads. Compare `diagnosticSnapshot()` with the same window’s baseline after cleanup. Shared services may remain live.

## Scene state and navigation timing

Give each window its own `ModoraManager`. In SwiftUI, apply `.modoraLifecycle(modora)` to the stable root of each `WindowGroup` window. In UIKit, keep one `ModoraSceneAdapter` per `SceneDelegate`. Use one lifecycle source per window.

| `sceneConnectionState` | `sceneActivationState` | Default `.automatic` | `.whenActive` |
| --- | --- | --- | --- |
| `.unconnected` | `.unattached` | Open | Open |
| `.connected` | `.unattached` or `.foregroundInactive` | Open | Wait for activation |
| `.connected` | `.foregroundActive` | Open | Open |
| `.connected` | `.background` | Ignore | Wait for activation |
| `.disconnected` | `.unattached` | Ignore | Ignore |

Plain Swift clients can stay unconnected. Hosts that require an active window can select the policy at initialization. Business code keeps using `open` and `goBack`.

```swift
let modora = ModoraManager(
    configuration: .init(navigation: .init(timing: .whenActive))
)
```

- `lifecycleSnapshot.connectionState` and `sceneState` represent committed state. `canOpen` reports immediate eligibility and tightens as soon as backgrounding or disconnection is requested. Call `open` directly to defer a request. Filtering with `canOpen` would discard it.
- Only the latest eligible navigation request waits. Modora validates it again on activation. Use lightweight route parameters. Reset, pause, disconnection and window replacement cancel the wait. Connected windows can still use `resolve` and `perform` in the background.
- For custom bridges, create a fresh `SceneContext` on each real connection and pass it to `attachScene`. Keep that value, check `isCurrentScene` for delayed callbacks and use `disconnect(ifCurrent:)` for cleanup. A session ID may span multiple connections. The existing `connect` method deduplicates by session ID.

## Integrating existing navigation

Both `ModuleHostController` and `ModuleHostView` are optional containers. An existing app can create its own `ModuleNavigator` for each window and let the host decide how to present screens. Business code can continue using `@BizModule`, `@SubApp`, `home`, `ModuleDestination`, and `modora.open(...)`. Keep using the existing adapters for application and scene lifecycle events.

The navigation protocol ships with Core. The SwiftUI example below stores presentation state in the window. See the [SwiftUI demo](../Examples/Shared/ModoraExampleApp.swift) for the complete view.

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

Keep the session in the window’s root view and observe the navigator with `@ObservedObject`. Use `current?.token` as the view identity so reopening a route does not reuse stale state. The [UIKit demo](../Examples/Native/NativeApp.swift) works directly with an existing `UINavigationController`. It replaces only the entry it manages and restores a placeholder on unload. Give each screen a single presenter to avoid mounting one controller in two containers.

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
| [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) | [ModoraPackageExample.xcodeproj](../Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraPackageExample` | [Examples/CocoaPods](../Examples/CocoaPods) |
| [UIKit](../Examples/Native/NativeApp.swift) | [Same project](../Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraNativePackageExample` | [Examples/UIKit](../Examples/UIKit) |

- Both examples use standalone routes without sub-applications and default to custom navigation. Add `--default-container` to the scheme’s launch arguments to switch to the built-in container.
- The SwiftUI demo shows automatic injection in a view and its view model, screen mounting, and instance counts. Tap **卸载页面和服务** (Unload screen and services), then **通过路由打开** (Open via route).
- The UIKit demo uses `UIApplicationDelegate`, `SceneDelegate`, and `UINavigationController`. Tap **卸载** (Unload) and **打开** (Open) in the navigation bar to see the screen removed and rebuilt. SwiftUI is optional.
- For the CocoaPods examples, run `pod install` in the corresponding directory above, then open the generated `.xcworkspace` in that directory.
- To explore routing, dependencies, and lifecycles across multiple sub-applications, open [ModoraDemo.xcodeproj](../ModoraDemo.xcodeproj) and run `ModoraDemo`.

## Timeouts and diagnostics

Configure timeouts and diagnostic callbacks separately for each window.

```swift
import ModoraModule

// Adjust these example values to your needs. Each window can use its own policy.
var configuration = ModoraConfiguration()
configuration.timeout.modulePreparation = 15
configuration.timeout.entryValidation = 10
configuration.timeout.operation = 30
configuration.taskLimits.perModule = 1
configuration.taskLimits.perWindow = 32
let modora = ModoraManager(configuration: configuration)

modora.onDiagnosticEvent = { event in
    if let reason = event.cancellationReason {
        print(event.operationID, event.operation, event.phase, reason)
    }
}
let snapshot = modora.diagnosticSnapshot()
```

- **Budgets** are in seconds. Preparation, entry validation and overall transaction budgets default to `nil`. Set them explicitly if third-party callbacks could block the queue. The transaction budget `timeout.operation` excludes queue time. Since 1.1, `timeout.total` starts at request submission. Each module preparation or validation uses the earlier of the stage and transaction deadlines. Nonpositive or nonfinite values expire immediately. System events have a separate `timeout.systemEvent` budget of 25 seconds by default. Synchronous work on the main actor cannot be preempted. Business code must compensate external side effects.
- **Retry limits** default to 1 cancelled task still running per module and 32 per window, with a minimum of 1. Requests that hit the limit are rejected. Existing tasks keep their resources. Inspect the underlying `ModuleWorkError` in `initializationFailed` for preparation failures. Capacity returns when callbacks exit. Support cooperative cancellation.
- **Cross-window requests** retain their origin. Rollback, unload or session invalidation stops associated work before commit. Committed effects remain in place. For an explicitly independent synchronous command, use `target.submitIndependently { target.open(route) }` while the caller is authorized. System notification handoff preserves each window’s independent identity.
- **Diagnostics** are available through `onDiagnosticEvent` after a transaction ends. A new session does not receive diagnostics for invalidated generations. Cache hits and early rejections may have no transaction. The value-only snapshot includes module dependencies, window cache entry count, page and component scope counts, queued commands and elapsed time for draining tasks. Avoid logging raw errors or route payloads.
- **Configuration compatibility** keeps `navigation`, `diagnostics` and `timeout` synchronized with existing flat properties. Disabling ordinary logging leaves explicitly installed diagnostic callbacks active.

## Integration notes and best practices

[Business integration recipes](../Examples/Recipes/README.en.md) cover checkout retries, callbacks, account changes, window isolation, UIKit stack changes and SwiftUI resources.

### Check asynchronous navigation at the point of mutation

A login hook can resume after logout or a window switch. A delayed pop may now remove a different screen. Prefer a route interceptor for asynchronous authorization. If a hook must stay, capture the initiating visit and window, check that both are still current when it resumes, then run the gate immediately before the native call. Drop stale work. A gate cannot infer which screen a delayed pop originally meant to remove.

```swift
guard modora.navigation.shouldPush(page, in: navigationController) else { return }
navigationController.pushViewController(page, animated: true)
modora.navigation.didChangeStack(in: navigationController)
```

For a pop, use `shouldPop(in:)` or `shouldPop(to:in:)` with the actual target. Use `modora.goBack()` for a return requiring review. A hook that calls the original implementation directly may bypass the gate. Reconciliation can revoke access and release resources, but cannot undo a network request, an analytics event or content already shown.

### Notify the host after silent stack changes

Removing a middle screen with `setViewControllers` can leave the top screen unchanged. Without a signal, the removed visit may keep its model, services and callbacks alive. Attach once with `modora.attach(navigationController, synchronization: .hostEvents)` and call `modora.navigation.didChangeStack(in: navigationController)` at the central mutation point after each actual change, including array replacement. Report changes on the affected stack only. Individual screens need no synchronization code.

The one-line `attach` mode checks the stack when the main run loop is about to sleep. Foreground entry, activation and memory warnings provide further opportunities to check. If no event occurs and the loop stays asleep, cleanup can be delayed. For account changes or payment completion, send the host event explicitly. Call `await modora.detach()` when permanently removing all stacks owned by the manager.

### Keep editable data outside transient SwiftUI state

If a back policy tightens after SwiftUI has started removing a destination, restoring the approved visit may remount the view. View-local `@State`, focus and scroll position may reset. Declare `.requiresReview` for editors or `.protected` for sensitive pages at route creation. Use a controlled back action from the start and decide whether to allow departure when it is requested.

Create the model in the route factory and pass it to the view as an `@ObservedObject`. With ModoraService, resolve an `@Service(scope: .page)` model using `try context.resolve(DraftModel.self)`. A retained visit reuses its model. A rebuilt visit, another window or a new opening has its own model. Keep temporary UI flags in `@State`. Persist drafts separately if they must survive exit or process termination. See the [SwiftUI example](../Examples/Shared/ModoraExampleApp.swift).

## Multi-level navigation

Create a manager per window. The default `.rebuild` policy keeps return requests. To restore editor models, page services or pending interactions, opt in before creating the manager. This example reuses the host's history limit.

```swift
var configuration = ModoraConfiguration()
configuration.navigation.retention = .retained(maximumDepth: configuration.navigation.maximumHistoryCount)
let modora = ModoraManager(configuration: configuration)
```

- Keep using `open`, `openForResult` and `goBack()`. Save a `presentationID` for an exact `popTo(id)`, call `popToRoot()` for the oldest valid entry or `replace(route)` for the top alone. Only the final return target is reviewed. Construction or authorization failures preserve the original stack. A push at capacity fails to avoid silently dropping pending results.
- Covered callbacks pause and results stay pending until restoration. Replacement, removal, reset and disconnection end the affected interactions. Avoid strong reference cycles in closures.
- Start `router.task { … }` at the user action to bind work to this activation. Leaving cancels the task and prevents stale submissions after restoration. Ordinary tasks created inside framework-bound callbacks can inherit their origin. External tasks, third-party callbacks and `Task.detached` cannot recover their original activation automatically. Network and database operations still need cooperative cancellation.
- Existing projects can use the adapters below. Supply a safe public host page. Store edit state in a model because local `@State` may be rebuilt when protected views are detached.
- Custom hosts must isolate covered content first. Capture `navigationReceipt` before the native transition and call `confirmNavigationDismissal(receipt, returningTo: id)` only on a completed pop. Ignore cancelled gestures. A failed review after a native pop clears that window's chain and displays safe content. If isolation is unavailable, disable direct native back gestures and call `goBack()` for review before presentation. Lightweight mode still supports `presentationDidDismiss`.

### Existing navigation

Use one manager per window. Each navigation controller has a separate history. Bind after the root appears and before opening the first route. A failed attachment returns `false`. Existing single-page hosts and custom navigators still work.

#### Cross-application navigation

Set the option before creating each window’s manager. Keep the existing adapter and pass this configuration to the manager. The switch defaults to `false` so existing applications retain their entry and exit order. Independent route providers can share a retained stack without this switch.

```swift
var configuration = ModoraConfiguration()
configuration.navigation.retention = .retained(
    maximumDepth: configuration.navigation.maximumHistoryCount
)
configuration.navigation.retainsSubApplications = true
```

- On a supported stack, `open(route)` pushes a page. With ordinary pages, an order screen A can push a native detail X and open a payment route B. Returning from B reveals X. A regains input only after X leaves. Use `.standard` only for content safe to preview. Protected content and review requirements still apply.
- `open(descriptor)` requests a home switch. If it would overwrite native history the adapter cannot safely preserve, it fails without replacing the stack. Single-page hosts and custom navigators keep their original behavior.
- Each window counts committed visits per application, including parked tabs. The first visit enters and the last visit exits. Multiple applications can be active. `activeModuleID` identifies the logical entry, not proof of visibility. Pause camera, audio or other exclusive work when the page becomes hidden. Check this before opting in if older code relies on `subAppWillExit()`.
- Returning to a retained application rechecks entry permissions. Use `goBack()` for an asynchronous review. A denied request preserves history for retry. An already changed hidden stack that cannot be validated is closed independently. Cascading unload of the current route group can close the managed segment and cancel pending results.
- In UIKit, send `didChangeStack(in:)` from every actual mutation path, including `setViewControllers` when only middle pages change. For SwiftUI, bind the typed path through the adapter. No page-level synchronization is required.

#### Page tasks and resource lifetime

Start `router.task` when the user taps Submit. A late response can arrive after the user has left and returned to the same controller. Checking a weak reference or the current top controller alone misses that case. Binding a new task **inside the completion callback** can accidentally authorize an old result under a new activation.

```swift
router.task {
    do {
        let order = try await orders.submit()
        try Task.checkCancellation()
        _ = try await router.openAndWait(PaymentRoute(orderID: order.id))
    } catch {
        guard !Task.isCancelled else { return }
        showError(error)
    }
}
```

In a loading flow, cancel unfinished network work when the page disappears. UIKit can call `viewWillDisappear` during a provisional push, before delivery. Once the page starts its own navigation, let the router settle it. Unconditionally cancelling the waiting task in the disappearance callback can roll back that push. Keep explicit user cancellation separate.

For automated SwiftUI flows that push, pop, unload and reopen a page in succession, wait until the host actually displays the next screen. A receipt or an empty path alone cannot confirm that the native transition has ended. The example checks appearance only in its verification mode. Normal button handling needs no extra observer.

The order service and route above illustrate application code. A rejected start returns `nil`. After Modora observes the page leaving, it cancels bound work and rejects stale route submissions even on return. Ordinary child tasks may inherit origin without inheriting cancellation. Check cancellation before direct UI writes. Avoid retaining the controller across a long wait. Handle repeated taps within the same activation separately. Keep durable order reconciliation and idempotency in a service. Cancellation cannot undo a server commit.

Keep the draft while pausing the scanner. In UIKit, start on `viewDidAppear`, pause on `viewWillDisappear` and reassess after a cancelled gesture. In SwiftUI, combine appearance with `scenePhase`. Check the owning scene and account for sheets that leave underlying views visible. Recheck permissions on resume. Make start and stop idempotent. Close page resources on scope release. Waiting for `subAppWillExit()` can leave a hidden camera running. Pause only the page's own playback. Coordinate shared audio and hardware across windows in the owning service.

##### Loading, cancellation and retry

Run the [UIKit](../Examples/Native/NativeApp.swift) or [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) demo with `--navigation-adapter`. Each welcome page owns a [DemoRequest](../Examples/Shared/DemoRequest.swift). The delay and capture indicator are simulated locally. No network or camera access is needed.

1. Tap “模拟请求后打开新页”. While the request runs, the progress indicator appears and both submission buttons are disabled. A second call cannot replace the active task. On success the demo submits one navigation request.
2. Tap “取消请求” and immediately try again. Cancellation clears progress without an error. Completion of the cancelled task cannot clear the new task’s progress.
3. Tap “模拟失败”. The current page stays visible and shows a retry message. Tap “重试” to run the success path.
4. Leave before completion and return. The page cancels the request and clears progress and errors. A late response must not push a page.

Loading covers the simulated request through route submission. It does not lock the window or wait for a transition. No task means no loading. If cancellation happens before the task body starts, a separate completion observer clears only the matching task. In production, handle navigation decisions separately from request failures.

#### UIKit

Prefer host events. Attach again when selecting another tab. The adapter keeps the original delegate and uses the actual view controllers. The history limit also bounds retained pages across stacks.

```swift
let modora = ModoraManager()
let attached = modora.attach(navigationController, synchronization: .hostEvents)
```

In the existing delegate or coordinator, call `modora.navigation.didChangeStack(in: navigationController)` after a stack change, including silent replacements. Ordinary screens still use `modora.open(route)`. For guarded pop operations, check `modora.navigation.shouldPop(in: navigationController)` or `shouldPop(to:in:)` before changing the stack. On denial, use `modora.goBack()` or `popTo` for review. The framework cannot veto a change that has already occurred.

Alternatively, `modora.attach(navigationController)` compares stack identities before the main run loop sleeps while managed pages are present. It does not replace methods or schedule a recurring timer. If there is no event or wakeup, cleanup waits for the next effective check. Third-party delayed operations remain the host’s responsibility. Use `await modora.detach()` when removing all stacks for this window.

For an asynchronous push, check `modora.navigation.shouldPush(page, in: navigationController)` at the actual write. After changing the stack, call `didChangeStack(in:)` at the host boundary. This protects the current stack and rejects a known revoked candidate even after detach. It cannot infer the original intent of a delayed pop or undo third-party side effects. Foreground, activation and memory warnings trigger coalesced checks. These checks do not replace preflight review. A scene disconnect only closes its own bindings.

#### SwiftUI

On iOS 16 or macOS 13 and later, retain the adapter as a state object or observe it in the host. Use the same configuration as above. Map a distinct enum case to a visit ID. Supply your own home and settings screens.

```swift
enum Destination: Hashable {
    case settings
    case visit(UUID)
}

@MainActor
final class WindowPath {
    var values: [Destination] = []
}

let store = WindowPath()
let adapter = SwiftUINavigationAdapter<Destination>(
    read: { store.values },
    write: { store.values = $0 },
    embed: Destination.visit,
    extract: { item in
        guard case let .visit(id) = item else { return nil }
        return id
    }
)
let modora = ModoraManager(configuration: configuration, navigator: adapter.session)
adapter.attach(modora)
```

```swift
NavigationStack(path: adapter.binding) {
    HomeView()
        .navigationDestination(for: Destination.self) { item in
            switch item {
            case .settings:
                SettingsView()
            case .visit(let id):
                ModoraPageView(modora, id: id)
                    .navigationBarBackButtonHidden(adapter.controlled)
            }
        }
}
```

Read and write the same live store. Observe the adapter with `@StateObject` or `@ObservedObject` in the view that owns the `NavigationStack`. Read `adapter.binding` in `body` and avoid storing it separately. The adapter reuses the binding for the current presentation and rejects stale writes after a path or activation change. If a coordinator also writes the underlying store directly, call `adapter.observedChange()` from that write location. Do not infer identities from the count of a type-erased `NavigationPath`. Use a dedicated typed segment or controlled navigation. On a protected page provide an explicit button calling `modora.goBack()`. Custom gestures must respect the same policy before leaving the segment. The setter must synchronously update the store. The adapter reads it back before committing. A swallowed write leaves the old visit eligible for retry. A foreign cover suspends authorization.

#### Segment lifetime

During review, the current binding or central writer may still exit to the full host prefix.

- Popping the entire segment cancels its tasks, callbacks and pending results and releases its page scopes. The next `open` uses the same binding. Scene services remain alive.
- Use `close()` for permanent removal of the adapter. On UIKit, prefer `await modora.detach()` before changing host windows.
- A page created independently with `resolve` is still owned by the caller. Never mount it twice. Avoid capturing the adapter or manager strongly in callbacks.
- Run the iOS demo with `--navigation-adapter`. The [UIKit](../Examples/Native/NativeApp.swift) and [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) integration samples support the same option.

### Back policies and safe fallback

Content sensitivity and departure review are separate. UIKit keeps real controllers in the stack. Use managed back actions for sensitive destinations. Only custom hosts that isolate content can approve a return after the native transition.

| Policy | Covered content | Back behavior |
| --- | --- | --- |
| `.standard` | Public content | Automatic |
| `.protected` | Private content | Review first |
| `.requiresReview` | Public content | Review first |
| `NavigationPolicy()` | Private content | Automatic |

```swift
struct EditDraft: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .protected }
}

struct PublicHome: ModuleRoute { }

modora.setBackHandler { context in
    !(context.route is EditDraft) || canLeaveDraft()
}
modora.setNavigationFallback { _ in PublicHome() }
```

Register both routes and supply the synchronous predicate `canLeaveDraft()`. Use `navigationPolicyForModule` for module entry points. When route and host both declare a policy, the stricter option wins for each field. Restoring the same visit preserves its prior restrictions.

- Installing a back handler enables controlled back navigation. Checks run from the top down, excluding the destination. Keep them synchronous and free of side effects because they can run before async review and again before commit. Deny first, then retry after UI confirmation. Pass `nil` to remove the handler. Capture long-lived owners weakly.
- Never reuse private snapshots. The adapter cannot undo side effects from a native lifecycle callback. Perform sensitive work only with an active router.
- Keep a dedicated segment in custom stacks. Capture `navigationPathSnapshot` before transition and check `allowsNativeBack(to:protectingContent:)`. Pass `true` only if content is shielded in advance. Call `confirmReturn(to:in:)` on the captured snapshot after UIKit’s final didShow or a confirmed SwiftUI path reduction. Never infer a pop count from cancellations, duplicates or unknown targets. Refresh receipts even when IDs match. If isolation is unavailable, disable direct pops and use `goBack()` or `popToRoot()`.
- Denying a controlled return preserves the page. If native navigation already finished and review fails, the window clears its chain and may try one registered safe route. Fallback requires approval and cannot redirect or suspend for login. Failure leaves a safe placeholder. New navigation or a reset can invalidate late recovery.
- Leaving revokes activation privileges. Child tasks can inherit origin from framework-managed callbacks. Use `router.task` for external work. Cancellation cannot undo completed external writes. Inspect `cancelledPageTaskCount`, `rejectedPageInputCount` and `isRecoveringNavigation` in `diagnosticSnapshot()`.

### Sharing and testing

Choose one outbound path explicitly when several incoming URLs share a route. Return only public external keys in `linkParameters`. The [order example](../ModoraTests/Routing/LinkFlowTests.swift) maps `id` to `orderID`, omits absent values and keeps local tokens private. Round trips compare public parameters only.

Adopt `DeepLinkExportable` explicitly. Choose a registered template as `canonicalPath` and list only public string fields in `linkParameters`. For multiple origins, choose an allowed origin explicitly in `try resolver.url(for: route, origin: origin)`. Export reuses inbound parsing and verifies fields, so keep mappings pure. Exclude credentials, callbacks and local state.

Use `diagnosticSnapshot()` to inspect retained pages, subscriptions, results, tasks and pending review. ModoraTesting provides `CallbackRecorder` for events. Pass the same `applicationContext` explicitly to share application services in multi-window tests.

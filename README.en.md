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
| Existing app | [Incremental adoption](#existing-projects) · [UINavigationController](#existing-uinavigationcontroller) · [NavigationStack](#existing-navigationstack) | Migrate one cross-module link and verify existing navigation |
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

**Check the compiler first.** The UI examples use `nonisolated enum OrderRoutes` with Swift 6.2 or later, including targets with Default Actor Isolation set to MainActor. Only the declaration type opts out of default isolation. Page factories still run on the main actor. With Swift 5.9 through 6.1 compilers, remove `nonisolated` and keep `enum OrderRoutes`. Choose by compiler version without changing project-wide isolation.

## SwiftUI

Add `OrdersRoot.swift` to the app target with the following destination and window root.

```swift
import SwiftUI
import Modora

@RouteProvider
nonisolated enum OrderRoutes {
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
nonisolated enum OrderRoutes {
    @Route
    static func detail(_ route: OrderDetailRoute, context: RouteContext) throws -> UIViewController {
        OrderDetailController(orderID: route.orderID)
    }
}

final class OrderDetailController: UIViewController {
    private let orderID: String

    init(orderID: String) {
        self.orderID = orderID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Order"
        view.backgroundColor = .systemBackground
        let label = UILabel()
        label.text = "Order " + orderID
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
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

Tap **Open** in the navigation bar. A page displaying `Order 10086` should be pushed onto the native stack. Use Back to return home. Attaching on tap lets the navigation controller reach its window first. Return your own detail controller and configure its view in `viewDidLoad()`. For app-level events, retain `ModoraApplicationAdapter` in the existing `AppDelegate` and call `adapter.didFinishLaunching(application)` at launch. See the [complete UIKit example](Examples/Native/NativeApp.swift).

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
| Profile | UIKit or SwiftUI | Native pages receive an action from the host. The sample settings page only needs UIKit |
| App | `Modora`, OrderContracts, Orders, Profile | Own the manager, ProfileCoordinator or ProfileStack, compose the pages and attach the UI |

With multiple targets, move `OrderRoutes` and the detail page to Orders. Keep the root view and scene delegate in App. Add `import OrderContracts` in every file referencing `OrderDetailRoute` and `import Profile` in the App file that builds Settings. Link Orders so its registration code reaches the app. Skip these additional imports for a single target.

Native controllers and SwiftUI views do not automatically receive a `ModuleRouter`. If Modora presents Profile and Profile builds its own requests, add OrderContracts and `ModoraRouter` to Profile, import both and use that page’s router.

#### Automatic registration in a static feature library

When `OrderRoutes` is packaged in `libOrders.a` and the app only references OrderContracts, the linker can skip the archive member containing the registration record. Compilation and `import Orders` may succeed while the app reports `routeNotFound`. Sources compiled directly into the app normally need no extra flags.

1. Check that the final app target links Orders. In a Release build, run `try await modora.openAndWait(OrderDetailRoute(orderID: "10086"))` from the real entry point and verify the displayed page. Compilation and validation of known registry entries alone cannot detect an absent provider.
2. For a missing route, check provider target membership, contract identity and the link command. Inspect the link map for the object containing `OrderRoutes`. Preserve `$(inherited)` and existing CocoaPods flags.
3. If the linker skipped the archive member, target that archive under **App Target → Build Settings → Other Linker Flags**. This example assumes the archive is in the build products directory. Adjust the path and keep it separate from the flag.

```text
$(inherited) -force_load "$(BUILT_PRODUCTS_DIR)/libOrders.a"
```

Rebuild and verify the same route. `-ObjC` also retains some archive members depending on their contents, but it cannot guarantee inclusion for every Swift archive. Avoid global `-all_load` by default. For a static framework use its actual static binary. For a dynamic framework verify it loads before manager creation. Change linker flags only for a confirmed archive extraction issue.

### Existing UINavigationController

**Goal.** From Profile, push Settings with UIKit, then open an order from Settings across modules. Back should take you to Settings, then Profile. All three pages use the same `UINavigationController`. Keep your root controller, storyboard and navigation delegate.

#### 1. Choose the owner and stack

Reuse `OrderDetailRoute` and the `OrderRoutes` provider returning `UIViewController` from the [UIKit example](#uikit). Merge the manager, scene adapter and event forwarding into your existing `SceneDelegate`. Keep your window setup.

| When | Host action |
| --- | --- |
| Scene connects | Create one `ModoraManager` per window, retain its `ModoraSceneAdapter` and call `adapter.connect(scene, options: options)`. |
| Foreground, active, inactive, background | Forward the matching events to `willEnterForeground()`, `didBecomeActive()`, `willResignActive()` and `didEnterBackground()`. |
| First appearance or tab switch | Attach the selected stack after it reaches the window and finishes transitioning. Tabs in one window share its manager. |
| Scene disconnects | Call `adapter.disconnect()`. To permanently remove all managed stacks while keeping the window, first call `await modora.detach()`. Ordinary pops do not require detaching. |

Automatic attachment supports standard navigation stacks, tabs and recognizable modal hierarchies. Split views and custom containers may have no uniquely identifiable visible page. Keep the host navigator and integrate via `ModuleNavigator` in that case. Never fall back to another window.

#### 2. Open an order from the existing coordinator

This example uses automatic synchronization. Merge the methods into the window coordinator and pass it the scene delegate’s manager. Pass the initiating controller from the button handler to identify the correct stack.

```swift
import UIKit
import Modora

@MainActor
final class ProfileCoordinator {
    let modora: ModoraManager

    init(modora: ModoraManager) {
        self.modora = modora
    }

    func showSettings(_ settings: UIViewController, from page: UIViewController) {
        page.navigationController?.pushViewController(settings, animated: true)
    }

    @discardableResult
    func select(_ nav: UINavigationController) -> Bool {
        guard nav.viewIfLoaded?.window != nil, nav.transitionCoordinator == nil else {
            return false
        }
        return modora.attach(nav)
    }

    func showOrder(_ orderID: String, from page: UIViewController) async throws {
        guard let nav = page.navigationController,
              nav.visibleViewController === page, select(nav) else {
            throw NavigationError.stackUnavailable
        }
        _ = try await modora.openAndWait(OrderDetailRoute(orderID: orderID))
    }

    enum NavigationError: Error {
        case stackUnavailable
    }
}
```

**Wiring.** Place this settings page in Profile. Supply the order ID from the selected item.

```swift
import UIKit

public final class SettingsController: UIViewController {
    public var openOrder: ((SettingsController) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Open order", style: .plain, target: self, action: #selector(open)
        )
    }

    @objc private func open() { openOrder?(self) }
}
```

Add this extension in App alongside `ProfileCoordinator`.

```swift
extension ProfileCoordinator {
    func showSettings(orderID: String, from source: UIViewController) {
        let page = SettingsController()
        page.openOrder = { [weak self] sender in
            Task { @MainActor [weak sender] in
                guard let self, let sender else { return }
                do {
                    try await self.showOrder(orderID, from: sender)
                } catch {
                    guard !Task.isCancelled, sender.navigationController?.visibleViewController === sender
                    else { return }
                    sender.navigationItem.prompt = "Unable to open order"
                }
            }
        }
        showSettings(page, from: source)
    }
}
```

In your existing `SceneDelegate`, retain `private lazy var coordinator = ProfileCoordinator(modora: modora)` for the window lifetime. Wire the Profile settings button to a host closure calling `coordinator.showSettings(orderID: order.id, from: profileVC)`. Pass the visible Profile controller and recheck the source for delayed operations.

The closure above handles the tap and any error. `openAndWait` waits only for navigation delivery. For fire-and-forget navigation, replace the last line of that method with `modora.open(OrderDetailRoute(orderID: orderID))`. Do not push the order page a second time.

**Repeated taps.** Each tap starts a task in this example. For a single navigation, disable the button synchronously before creating the task and use `defer` to restore it after delivery or failure. For checkout followed by navigation, see [Checkout](Examples/Recipes/Checkout.swift) for cancellation, duplicate prevention and idempotency.

If the order disappears immediately or never appears, check scene activation, modal presentation and provider linkage. If order services remain after a pop, check stack notifications and external references to the page.

For multiple tabs, also call `coordinator.select(selectedNav)` after each completed switch, including switches back. On `false`, stop this attempt. Recheck the visible page and selected stack on the next `viewDidAppear` or transition completion. Avoid global window lookups and fixed-delay retries.

#### 3. Choose one synchronization mode

| Mode | Use when | Host responsibility |
| --- | --- | --- |
| `modora.attach(nav)` | An existing app has no common stack mutation point | Modora checks managed stacks before the main run loop sleeps. Cleanup may be delayed after a silent change with no subsequent wake-up. |
| `modora.attach(nav, synchronization: .hostEvents)` | A navigation subclass, coordinator or hook owns stack mutations | Replace the attachment in `select` with this call. Notify after every actual mutation. Relying on `didShow` alone may miss changes below the top page. |

For host events, merge these overrides into the existing navigation subclass. The window supplies the weak manager reference. See [HostNavigation.swift](Examples/Recipes/HostNavigation.swift) for push, multi-level pops, detachment and delayed requests.

```swift
import UIKit
import Modora

@MainActor
final class AppNavigationController: UINavigationController {
    weak var modora: ModoraManager?

    override func popViewController(animated: Bool) -> UIViewController? {
        guard modora?.navigation.shouldPop(in: self) != false else { return nil }
        let removed = super.popViewController(animated: animated)
        modora?.navigation.didChangeStack(in: self)
        return removed
    }

    override func setViewControllers(_ pages: [UIViewController], animated: Bool) {
        super.setViewControllers(pages, animated: animated)
        modora?.navigation.didChangeStack(in: self)
    }
}
```

Set `nav.modora = modora` for each stack first. In asynchronous hooks, check `shouldPush` or `shouldPop` immediately before the actual write, then notify. The `setViewControllers` example only reports changes. For protected pages, route back through `modora.goBack()` or `popTo` for prior review instead of directly removing pages. Keep the page and services alive if an interactive pop is cancelled.

Keep existing delegate animations and merge the injection and forwarding below into that delegate. If the stack has no delegate you can use this class.

```swift
import UIKit
import Modora

@MainActor
final class WindowNavigationDelegate: NSObject, UINavigationControllerDelegate {
    private let modora: ModoraManager

    init(modora: ModoraManager) {
        self.modora = modora
        super.init()
    }

    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        modora.navigation.didChangeStack(in: navigationController)
    }
}
```

Retain the delegate in the window coordinator with `private lazy var observer = WindowNavigationDelegate(modora: modora)`. Set `nav.delegate = observer` only if the stack has no delegate. Pass the very same manager used for `attach` so events reach the owning window. Silent mutations still require notification at the write site.

**AppDelegate-only apps** can start with standalone services and non-UI routes. `attach` requires a navigation controller in a window with a `UIWindowScene`. Keep existing UI navigation until scenes are enabled.

### Existing NavigationStack

Requires iOS 16 or macOS 13 or later. On iOS 15 use `ModuleHostView` or UIKit as shown above. Keep Settings and its native `NavigationLink` and let Modora handle order details. Reuse `OrderDetailRoute` and `OrderRoutes` from the [SwiftUI example](#swiftui). Replace `OrdersRoot()` in `WindowGroup` with `ProfileStack()`. Reuse the current tab’s outer stack. Preserve other tabs and avoid nesting another stack inside the detail page.

**Multiple tabs.** This example manages one segment. Start with one tab and keep the other stacks native. Each `ProfileStack` creates a manager and forwards lifecycle events, so copying it into each tab creates independent services and histories. An adapter requires a manager using its own `session`. UIKit stack switching does not apply. If the window root already forwards lifecycle events, keep a single forwarding point independent of tab visibility.

If your deployment target includes iOS 15 or macOS 12, select the root view in `WindowGroup` based on availability.

```swift
WindowGroup {
    if #available(iOS 16, macOS 13, *) {
        ProfileStack()
    } else {
        OrdersRoot()
    }
}
```

#### 1. Keep the existing path type

Assume the existing path is `[ProfileDestination]`. Keep cases such as `.settings` and add `.visit(UUID)` for a single presentation. Keep the order ID in `OrderDetailRoute`. Two visits to the same order have distinct presentation IDs.

```swift
import SwiftUI
import Modora

enum ProfileDestination: Hashable {
    case settings
    case visit(UUID)
}

@MainActor
final class ProfilePath {
    var items: [ProfileDestination] = []
}
```

`ProfilePath` stands in for the app’s path storage. If a coordinator already owns the array, read and write that property directly in the next step. Avoid keeping a second copy in `@State`.

#### 2. Share one stack across native and cross-module pages

Add the following code in the same file. The window root owns both the adapter and manager. `read` and `write` must access the same array synchronously. `embed` wraps a generated ID in the enum. `extract` recognizes only `.visit` and returns `nil` for native pages.

```swift
@available(iOS 16, macOS 13, *)
@MainActor
struct ProfileStack: View {
    @StateObject private var adapter: SwiftUINavigationAdapter<ProfileDestination>
    @StateObject private var modora: ModoraManager
    @State private var attached = false
    @State private var attempted = false

    init(initialPath: [ProfileDestination] = []) {
        let store = ProfilePath()
        store.items = initialPath
        let path = SwiftUINavigationAdapter<ProfileDestination>(
            read: { store.items },
            write: { store.items = $0 },
            embed: ProfileDestination.visit,
            extract: { item in
                guard case let .visit(id) = item else { return nil }
                return id
            }
        )
        var config = ModoraConfiguration()
        config.navigation.retention = .retained(
            maximumDepth: config.navigation.maximumHistoryCount
        )
        _adapter = StateObject(wrappedValue: path)
        _modora = StateObject(wrappedValue: ModoraManager(
            configuration: config, navigator: path.session
        ))
    }

    var body: some View {
        Group {
            if attached {
                content
            } else if attempted {
                Button("Retry navigation", action: attach)
            } else {
                ProgressView().onAppear(perform: attach)
            }
        }
        .modoraLifecycle(modora)
    }

    private func attach() {
        attached = adapter.attach(modora)
        attempted = true
    }

    private var content: some View {
        NavigationStack(path: adapter.binding) {
            NavigationLink("Settings", value: ProfileDestination.settings)
                .navigationTitle("Profile")
                .navigationDestination(for: ProfileDestination.self) { item in
                    switch item {
                    case .settings:
                        Button("Open order") {
                            modora.open(OrderDetailRoute(orderID: "10086"))
                        }
                    case .visit(let id):
                        ModoraPageView(modora, id: id)
                            .id(id)
                            .navigationBarBackButtonHidden(adapter.controlled)
                            .toolbar {
                                if adapter.controlled {
                                    Button("Back") { modora.goBack() }
                                }
                            }
                    }
                }
        }
    }
}
```

The example enables bounded retention for multi-level back navigation. Keep the default policy if rebuilding is enough. In an existing `NavigationStack`, change its `path` to `adapter.binding` and merge `.visit` into the existing `navigationDestination`. `ModoraPageView` renders by ID so the current page is not mounted at multiple history entries.

**Restore the path.** Test a nonempty launch with `ProfileStack(initialPath: [.settings])`. Prepare native items, attach, then build the stack on success. A failed attachment offers retry. Existing apps can also show a native fallback. Never restore a previous process’s `.visit(UUID)`. Persist the order ID and reopen the route after the new window becomes active and the native path appears.

**Avoid retain cycles.** The example’s `ProfilePath` does not own the adapter. If a coordinator owns the adapter, capture only separate storage or capture the coordinator weakly in the read and write closures so the window can release both.

#### 3. Check path changes and back behavior

| Action | Example path | Handled by |
| --- | --- | --- |
| Launch Profile | `[]` | Root view |
| Tap Settings | `[.settings]` | Native `NavigationLink` |
| Tap Open order | `[.settings, .visit(id)]` | Modora builds the page and updates the path |
| Return from the order | `[.settings]` | The adapter ends the visit and keeps Settings |
| Return from Settings | `[]` | Native navigation |

- Native `NavigationLink` and `adapter.binding` need no manual notification. Read the binding in `body` and avoid caching it. Never append a second `.visit` after calling `open`.
- If a coordinator mutates the array outside the binding, call `adapter.observedChange()` after the actual write at that shared entry point. Avoid repeating the notification inside the adapter’s own `write`. For controlled back navigation use `modora.goBack()` before removing any path items.
- For type-erased `NavigationPath`, migrate the managed path to a recognizable enum array or isolate a typed segment. Path length alone cannot identify the visit that ended.
- If Retry navigation appears, check the result of `adapter.attach(modora)`, verify that the manager uses the same `adapter.session` as its navigator and check that the root retains both objects. See the [complete SwiftUI example](Examples/Shared/ModoraExampleApp.swift).

**Run the adapter demo.** The [SwiftUI example](Examples/Shared/ModoraExampleApp.swift) defaults to `WindowNavigator`. In Xcode, open Product → Scheme → Edit Scheme → Run → Arguments → Arguments Passed On Launch. Enable `--navigation-adapter` and disable `--default-container`. Run on iOS 16 or later and verify opening and returning.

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

**Verify the snippets.** Run [`python3 Tests/Readme/check.py`](Tests/Readme/check.py) from the repository root with local SwiftPM and CocoaPods products from `Examples/verify.sh`. The check installs no dependencies. It checks dependency declarations, Podfile syntax, bilingual examples, separate targets and mixed Swift 6 MainActor isolation on supported compilers.

Add `--simulator <booted-device-UDID>` to test optimized linking and actual route delivery from an independent static library. The script compares omitted, default, `-ObjC` and targeted loading, and cleans temporary outputs on exit. The full iOS verification path (`MODORA_RELEASE_CHECKS=1`) runs this check on tags and manual CI runs. Ordinary pushes and pull requests skip it by default.

[Business integration recipes](Examples/Recipes/README.en.md) cover checkout retries, callbacks, account changes, window isolation, UIKit stack changes and SwiftUI resources.

[Integration guide](Documentation/Guide.en.md) · [Standalone routes and automatic injection](Documentation/Guide.en.md#standalone-routes-and-automatic-injection) · [External links](Documentation/Guide.en.md#external-links) · [Asynchronous route interception](Documentation/Guide.en.md#asynchronous-route-interception) · [Scene state and navigation timing](Documentation/Guide.en.md#scene-state-and-navigation-timing) · [Running the demos](Documentation/Guide.en.md#running-the-demos)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

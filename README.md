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

3.2 支持在页面内用 `router.submit(route)` 获取请求句柄，或用 `try await router.openAndWait(route)` 等待导航交付。原有 `router.open(route)` 可继续使用。

3.0 统一了分组配置、启动指标与注册校验入口，并明确 UIKit 同步策略。结果路由改用 `openForResult`。导航校验、变更通知及后台会话的迁移见[迁移到 3.0](Documentation/Guide.md#迁移到-30)。

Modora 支持接入[已有 UIKit 和 SwiftUI 导航](Documentation/Guide.md#uikit)，每个窗口独立管理访问。异步 Hook、静默改栈和 SwiftUI 编辑状态的处理方式见[接入注意事项与最佳实践](Documentation/Guide.md#接入注意事项与最佳实践)。

## 选择接入方式

最低要求为 Swift 5.9、iOS 15 或 macOS 12。本文以 3.2.0 为例。先完成[安装](#安装)，再按项目选择一条路径。

| 项目 | 从哪里开始 | 首次验证 |
| --- | --- | --- |
| 新 SwiftUI 应用 | [SwiftUI 接入](#swiftui) | 点击按钮后显示订单号 |
| 新 UIKit 应用 | [UIKit 接入](#uikit) | 进入详情页后可以原生返回 |
| 已有应用 | [渐进接入](#已有项目) · [UINavigationController](#已有-uinavigationcontroller) · [NavigationStack](#已有-navigationstack) | 只替换一条跨模块跳转，验证旧导航仍正常 |
| 纯 Swift、SDK 或只需依赖注入 | [独立服务](#按需注入服务) | 普通模型可读取服务，无需窗口和路由 |

同一个应用内选用一种依赖管理方式。首次接入 UI 建议选择完整产品 `Modora`。下面的两个 UI 示例任选一个，二者都使用同一个[订单路由](#定义第一条路由)。

## 安装

### Swift Package Manager

在 Xcode 中选择 **File → Add Package Dependencies…**，粘贴以下仓库地址，版本规则选 **Exact Version** 并填入 `3.2.0`。把所需产品添加到实际编译业务代码的 Target。

```text
https://github.com/zhangguozhong/Modora.git
```

维护 `Package.swift` 时，在包的 `dependencies` 中添加以下声明。

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "3.2.0")
```

在对应 `.target` 的 `dependencies` 数组中加入 `.product(name: "Modora", package: "Modora")`。只接入服务时把产品名改成 `ModoraService`。首次解析可能获取与编译器匹配的 SwiftSyntax。若 Xcode 提示信任宏插件，先核对来源。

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

将 `MyApp` 换成实际 Target 名。在已有 Podfile 中合并源与依赖，保留满足最低版本要求的平台配置和兼容的链接设置。Modora 发布在 [Leo Specs](https://github.com/zhangguozhong/leo-podspecs)，只配置官方 CDN 无法解析。

```sh
pod install
```

在 Podfile 所在目录执行，使用 Bundler 时改用 `bundle exec pod install`。随后打开生成的 `.xcworkspace`。保留 `OTHER_SWIFT_FLAGS` 和 `OTHER_LDFLAGS` 中的 `$(inherited)`，让宏插件和链接参数生效。

应用推荐使用统一入口。仅依赖路由的 SDK 可直接引入 `ModoraRouter`，与 `Modora/Router` 使用同一份实现。

只需三项功能时，将上面的 Pod 声明换成

```ruby
pod 'Modora', '3.2.0', :subspecs => %w[Module Router Service]
```

只选择功能子规格时，按需 `import ModoraModule`、`import ModoraRouter` 或 `import ModoraService`。例如 `Modora/Router` 只引入 `ModoraRouter`，不包含 UI 适配层。使用完整入口时写 `import Modora`。更多组合见[产品与导入名对照](Documentation/Guide.md#cocoapods)。

## 定义第一条路由

创建 `OrderDetailRoute.swift`，加入应用 Target。单 Target 项目先把契约和实现放在同一工程即可。多 Target 项目把这个文件放入共享契约库，调用方和订单模块都导入它。

```swift
import ModoraRouter

public struct OrderDetailRoute: ModuleRoute {
    public let orderID: String

    public init(orderID: String) {
        self.orderID = orderID
    }
}
```

独立契约库只需依赖 `ModoraRouter`。若只给单个 Target 添加了完整产品，可将上面的导入换为 `import Modora`。下面任选一种页面实现。`@RouteProvider` 和 `@Route` 生成注册信息，宿主必须链接提供方。每个管理器中同一请求只注册一次，无需手写路由表或创建子应用。

**先确认编译器版本。** 以下两个 UI 示例使用 Swift 6.2 及以上的 `nonisolated enum OrderRoutes`，兼容 Target 的 Default Actor Isolation 设为 MainActor。仅路由声明类型退出默认隔离，页面工厂仍在主执行器上运行。使用 Swift 5.9 至 6.1 编译器时删掉 `nonisolated`，保留 `enum OrderRoutes`。按编译器版本选择写法，无需切换整个项目的隔离设置。

## SwiftUI

新建 `OrdersRoot.swift`，将下面的路由实现和窗口根视图加入应用 Target。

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

把现有 `@main` 应用的 `body` 改为下面的内容。每个窗口创建自己的管理器，根视图负责场景事件。

```swift
var body: some Scene {
    WindowGroup {
        OrdersRoot()
    }
}
```

运行后点击 **Open order**，按钮下方应显示 `Order 10086`。这里用 `ModuleHostView` 显示当前内容。需要保留已有导航栈和返回交互时，按[已有项目](#已有项目)接入路径适配器。

## UIKit

下面使用启用 Scene 的 iOS 项目。新项目可在现有 `SceneDelegate` 中使用这段代码。确认场景配置指向该类。若改用代码创建窗口，请移除该场景的 Storyboard 名称。已有 Storyboard 或 Coordinator 的项目保留原来的窗口与根控制器，直接看[渐进接入](#已有项目) · [UINavigationController](#已有-uinavigationcontroller) · [NavigationStack](#已有-navigationstack)。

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

点击右上角 **Open**，原生导航栈应推入显示 `Order 10086` 的详情页，点击返回可回到首页。这里在用户点击时绑定，保证导航控制器已挂窗。正式项目可返回自己的详情控制器，在 `viewDidLoad()` 中配置视图。需要分发应用级事件时，在现有 `AppDelegate` 持有 `ModoraApplicationAdapter`，在启动回调中调用 `adapter.didFinishLaunching(application)`。参考[完整 UIKit 示例](Examples/Native/NativeApp.swift)。

## 已有项目

1. **选一条跨模块入口。** 例如个人中心打开订单详情。原有首页、Tab、内部 push 和弹窗保持原样。只需注入服务时可直接跳到[独立服务](#按需注入服务)。
2. **拆分契约和实现。** 共享 Target 放 `OrderDetailRoute`，订单 Target 放 `OrderRoutes` 和详情页。调用方只导入契约与所需的 Modora 产品。宿主链接两者，避免同一个提供方源文件同时加入应用和业务库。
3. **复用窗口宿主。** 每个窗口由自己的 SceneDelegate、根视图或 Coordinator 强持有一个管理器。不要在按钮点击、页面重绘或路由工厂中重新创建它。按下方对应平台绑定。
4. **替换调用点。** 将原来直接创建订单 VC 或 View 的代码替换为 `modora.open(OrderDetailRoute(orderID: order.id))`。从 Modora 创建的页面继续跳转时，优先使用该页的 `router.open(...)`。同一次点击只走一条导航路径。
5. **验证后扩展。** 先测试进入、原生返回、连续点击、切换 Tab 和窗口断开，再迁移下一条入口。需要统一生命周期时再引入 `@BizModule` 或 `@SubApp`。

### 多 Target 依赖示例

| Target | 依赖 | 放置内容 |
| --- | --- | --- |
| OrderContracts | `ModoraRouter` | 公开的请求类型和参数 |
| Orders | OrderContracts、`Modora` | 导入契约，声明路由提供方并创建详情页 |
| Profile | UIKit 或 SwiftUI | 现有原生页面接收宿主提供的跳转闭包，示例中的设置页只依赖 UIKit |
| App | `Modora`、OrderContracts、Orders、Profile | 持有管理器、ProfileCoordinator 或 ProfileStack，组装业务页面并绑定 UI |

多 Target 时，把 `OrderRoutes` 和详情页单独放进 Orders，根视图和场景代理留在 App。每个引用 `OrderDetailRoute` 的文件都要 `import OrderContracts`，App 组装设置页的文件还要 `import Profile`。链接 Orders，确保注册代码进入最终应用。单 Target 跳过这些额外导入。

普通 VC 和原生 SwiftUI 页面没有自动分配的 `ModuleRouter`。若 Profile 本身由 Modora 展示，且需要自行构造请求，才给它添加 OrderContracts 和 `ModoraRouter`，导入两者并使用该页的路由器。

#### 静态业务库的自动注册

当 `OrderRoutes` 单独编入 `libOrders.a`，App 只引用 OrderContracts 时，链接器可能按需跳过包含注册记录的目标文件。即使 `import Orders` 和编译都成功，运行时也可能收到 `routeNotFound`。直接编入 App 的源码通常无需额外链接参数。

1. 在最终 App Target 检查 Orders 是否参与链接。用 Release 配置从真实入口执行 `try await modora.openAndWait(OrderDetailRoute(orderID: "10086"))`，确认订单页已展示。只检查编译结果或注册表内已有条目无法发现缺失的提供方。
2. 如果缺少路由，先核对提供方的 Target Membership、契约类型和链接命令。查看 Link Map，确认包含 `OrderRoutes` 的目标文件被抽取。使用 CocoaPods 时保留 `$(inherited)`，不要覆盖已有的链接参数。
3. 若确认是静态归档未抽取，在**最终 App Target** 的 Build Settings → Other Linker Flags 对该归档定向加载。下面假设产物就在构建产品目录，按实际路径调整，保持参数与路径分开。

```text
$(inherited) -force_load "$(BUILT_PRODUCTS_DIR)/libOrders.a"
```

重新构建并验证同一路由。`-ObjC` 在部分归档上也能保留记录，效果取决于目标文件内容，不能保证所有纯 Swift 归档都生效。不要默认全局添加 `-all_load`。静态 Framework 应指向其中的实际静态二进制，动态 Framework 则确认它在创建管理器前已经加载。只有遇到归档抽取问题时才调整参数。

### 已有 UINavigationController

**目标**　从「个人中心」用原生 `push` 打开设置，再从设置跨模块打开订单。返回时先回到设置，再回到个人中心。三个页面使用同一个 `UINavigationController`，无需替换根控制器、Storyboard 或已有导航代理。

#### 1. 确定管理器和导航栈的归属

沿用[上面的 UIKit 示例](#uikit)中的 `OrderDetailRoute` 和返回 `UIViewController` 的 `OrderRoutes`。只把 `modora`、`adapter` 和场景事件转发合入已有 `SceneDelegate`。保留原有窗口创建逻辑。

| 时机 | 宿主操作 |
| --- | --- |
| 场景连接 | 每个窗口创建一个 `ModoraManager`，强持有对应的 `ModoraSceneAdapter`，调用 `adapter.connect(scene, options: options)`。 |
| 进入前台、激活、失活、进入后台 | 在对应回调中转发 `willEnterForeground()`、`didBecomeActive()`、`willResignActive()`、`didEnterBackground()`。 |
| 首次展示、切换 Tab | 在目标栈挂窗且转场完成后绑定当前选中的栈。一个窗口内多个 Tab 复用该窗口管理器。 |
| 场景断开 | 调用 `adapter.disconnect()`。窗口仍在但要永久移除其所有受管栈时，先执行 `await modora.detach()`。普通出栈无需解绑。 |

自动绑定适用于标准导航栈、Tab 和可识别的模态层级。分栏控制器或自定义外层容器可能无法确定唯一可见页。此时保留原项目导航器，通过 `ModuleNavigator` 对接，勿强行选择其他窗口。

#### 2. 在已有 Coordinator 中打开订单

下面是便捷模式。把方法合入当前窗口的 Coordinator，构造时传入场景代理持有的管理器。从按钮传入发起操作的 VC，由它确定导航栈。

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

**接线示例。** 以下设置页放在 Profile。实际订单号由列表选中项传入。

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

以下扩展放在 App，和 `ProfileCoordinator` 同一文件。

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

在原有 `SceneDelegate` 声明 `private lazy var coordinator = ProfileCoordinator(modora: modora)`，让它与窗口同寿命。个人中心的“设置”按钮通过宿主传入的闭包调用 `coordinator.showSettings(orderID: order.id, from: profileVC)`。传入已挂窗的个人中心 VC，延迟操作需再次确认来源仍有效。

上面的闭包已处理按钮点击和错误。`openAndWait` 仅等待导航交付。只发起跳转时可以把方法中的最后一行替换为 `modora.open(OrderDetailRoute(orderID: orderID))`。不要再手动 push 订单页。

**连续点击。** 示例中的每次点击都会创建任务。只允许一次导航时，在创建任务前同步禁用按钮，等待交付或失败后用 `defer` 恢复。涉及先下单再跳转时，参考 [Checkout](Examples/Recipes/Checkout.swift) 的任务取消、请求去重和幂等处理。

如果打开后立刻返回或页面没有出现，先检查场景是否已激活、当前是否有模态页遮挡、订单提供方是否已链接。若原生返回后订单服务没有释放，再核对栈变更通知和页面外部的强引用。

多 Tab 项目在切换完成后也调用 `coordinator.select(selectedNav)`，包括切回之前的栈。若返回 `false`，停止本次跳转，等下一次 `viewDidAppear` 或转场完成事件重新确认页面和选中栈。不要从全局窗口列表猜测目标，也不要用固定延时重试。

#### 3. 选择一种同步方式

| 方式 | 适用场景 | 宿主需要做什么 |
| --- | --- | --- |
| `modora.attach(nav)` | 没有统一改栈入口的旧项目 | 框架在主循环休眠前核对受管栈。完全静默改栈且没有后续唤醒时，回收可能延迟。 |
| `modora.attach(nav, synchronization: .hostEvents)` | 已有导航子类、统一 Coordinator 或 Hook | 将上例 `select` 中的绑定改为此调用，并在所有实际改栈出口通知。只有 `didShow` 可能漏掉栈顶未变化的替换。 |

宿主事件模式可将下面两个方法合入已有导航子类。`modora` 是当前窗口传入的弱引用。完整的 push、批量返回、解绑及迟到请求校验见 [HostNavigation.swift](Examples/Recipes/HostNavigation.swift)。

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

先给每个栈设置 `nav.modora = modora`。异步 Hook 在真正写入时检查 `shouldPush` 或 `shouldPop`，写入后再通知。`setViewControllers` 示例只同步已发生的变化。涉及受保护页面时，禁止直接删页，改由 `modora.goBack()` 或 `popTo` 先审核。交互返回取消时保留原页，不要提前销毁服务。

已有代理时保留原有动画逻辑，将下面的管理器注入和转发合入原代理。没有代理时可以使用这个类。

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

在窗口 Coordinator 中用 `private lazy var observer = WindowNavigationDelegate(modora: modora)` 强持有代理。仅当原栈没有代理时设置 `nav.delegate = observer`。传入的管理器必须与 `attach` 使用的实例相同，否则通知无法同步目标窗口。静默改栈仍需在写入处通知。

**只有 AppDelegate 的旧项目**可先使用独立服务和非 UI 路由。`attach` 要求导航控制器已挂在有 `UIWindowScene` 的窗口上。尚未启用场景时继续沿用项目自己的 UI 导航。

### 已有 NavigationStack

适用于 iOS 16 或 macOS 13 及以上。iOS 15 可使用前面的 `ModuleHostView` 或 UIKit 方案。下面保留原有设置页和 `NavigationLink`，仅把订单详情交给 Modora。请复用[前面 SwiftUI 示例](#swiftui)的 `OrderDetailRoute` 和 `OrderRoutes`，用 `ProfileStack()` 替换 `WindowGroup` 中的 `OrdersRoot()`。本示例复用当前 Tab 的外层栈。多 Tab 项目保留已有各栈，不在详情页再嵌套一层。

**多 Tab 边界。** 本例展示一个受管区段。建议先只接入一个 Tab，其他栈保持原生。每个 `ProfileStack` 都会创建管理器并转发生命周期，逐 Tab 复制会产生独立服务和历史。一个适配器只能绑定使用其 `session` 的管理器，不能直接套用 UIKit 的切栈方法。若窗口根已经转发生命周期，请保留单一转发入口，避免把同一管理器的生命周期跟随 Tab 显隐反复切换。

若应用最低支持 iOS 15 或 macOS 12，在 `WindowGroup` 中按系统版本选择根视图。

```swift
WindowGroup {
    if #available(iOS 16, macOS 13, *) {
        ProfileStack()
    } else {
        OrdersRoot()
    }
}
```

#### 1. 保留原来的路径类型

假设原来使用 `[ProfileDestination]`。保留 `.settings` 等原有分支，新增 `.visit(UUID)` 存放一次展示的标识。订单号属于 `OrderDetailRoute`。即使两次打开同一张订单，两个页面也有各自的展示标识。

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

`ProfilePath` 代表原项目的路径存储。如果已有 Coordinator 管理数组，下一步直接读写它的属性，不要再维护一份 `@State` 路径副本。

#### 2. 让原生页面和跨模块页面共用一个栈

将以下代码放在同一文件。适配器和管理器由窗口根视图持有。`read`、`write` 必须同步访问同一个数组。`embed` 把框架生成的 ID 放进枚举，`extract` 只识别 `.visit`，对普通页面返回 `nil`。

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

上例为多级返回启用了有限保留。只需重建页面时可使用默认策略。若项目已有 `NavigationStack`，把它的 `path` 改成 `adapter.binding`，把 `.visit` 合入已有 `navigationDestination`。该分支使用 `ModoraPageView` 按 ID 展示，避免把同一个当前页挂载到多个历史节点。

**恢复路径。** 用 `ProfileStack(initialPath: [.settings])` 验证非空启动。先准备原生路径，再绑定，成功后才创建栈。若失败会显示重试按钮。已有项目也可以保留原生入口作为降级页。不要把旧进程的 `.visit(UUID)` 传入初始路径。持久化订单号，在新窗口激活且原生路径显示后重新打开订单，生成新的访问标识。

**避免循环引用。** 示例中的 `ProfilePath` 不持有适配器。若 Coordinator 持有适配器，读写闭包应只捕获独立路径存储，或弱捕获 Coordinator，避免窗口关闭后两者无法释放。

#### 3. 核对路径变化和返回行为

| 操作 | 路径示意 | 谁处理 |
| --- | --- | --- |
| 启动个人中心 | `[]` | 根视图 |
| 点击 Settings | `[.settings]` | 原生 `NavigationLink` |
| 点击 Open order | `[.settings, .visit(id)]` | Modora 创建订单页并更新路径 |
| 从订单页返回 | `[.settings]` | 适配器同步访问结束，保留设置页 |
| 从设置页返回 | `[]` | 原生导航 |

- 正常使用 `NavigationLink` 和 `adapter.binding` 时无需手动通知。每次在 `body` 中读取绑定，避免长期缓存旧绑定。调用 `open` 后不要手动追加 `.visit`。
- 若已有 Coordinator 绕过绑定直接修改数组，在实际写入后从统一入口调用 `adapter.observedChange()`。不要在适配器自己的 `write` 闭包里重复通知。受控返回使用 `modora.goBack()`，不要先删路径再审核。
- 如果原来使用类型擦除的 `NavigationPath`，先把要接管的路径改成可识别的枚举数组，或隔离为独立的类型化区段。仅凭路径长度无法判断哪次访问结束。
- 若看到 Retry navigation，检查 `adapter.attach(modora)` 的返回值、管理器的 `navigator` 是否为同一 `adapter.session`，以及根视图是否持有这对对象。参见[完整 SwiftUI 示例](Examples/Shared/ModoraExampleApp.swift)。

**运行适配器 Demo。** [SwiftUI 示例](Examples/Shared/ModoraExampleApp.swift)默认使用 `WindowNavigator`。在 Xcode 的 Product → Scheme → Edit Scheme → Run → Arguments → Arguments Passed On Launch 添加并勾选 `--navigation-adapter`，取消勾选 `--default-container`。使用 iOS 16 或更高版本运行，验证进入和返回。

## 按需注入服务

仅接入服务时选择 SwiftPM 产品 `ModoraService` 或使用 `pod 'Modora/Service', '3.2.0'`。已使用完整产品时，也可以写 `import Modora`。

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

将以下代码与上面的 `GreetingService`、`ProfileModel` 放在同一个使用 `ModoraService` 的 Target。宿主在启动时创建并持有一个 `ApplicationServices` 实例，在主执行器调用 `try services.start()`，成功后读取 `ProfileModel().title` 应得到 `Hello, Modora!`。安装失败时先处理错误，再决定是否进入依赖该服务的界面。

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

普通对象通过该入口只读取独立的 `.application` 服务。在应用级服务宿主真正退出时调用 `stop()`，不要在每个窗口重复安装或随页面消失移除。会话、窗口和页面服务使用所属管理器的作用域，详见[多窗口服务示例](Examples/Recipes/WindowServices.swift)。

## 接入自查

| 现象 | 优先检查 |
| --- | --- |
| 找不到模块或宏实现 | 确认 Target 已添加对应产品、导入名正确。Pod 项目用 workspace 打开并保留继承参数。 |
| 注册失败或找不到路由 | 确认提供方已链接、宏声明位于顶层、同一请求只有一个目标。在启动检查中执行 `try modora.validateOrThrow()`，查看 `modora.configurationIssues`。 |
| 点击后没有展示 | 检查窗口是否活跃、导航绑定是否成功、页面类型与宿主是否匹配。调试时用 `try await modora.openAndWait(route)` 替换原调用并处理抛错。 |
| 登录切换后仍使用旧数据 | 让业务账号管理器失效旧回调，重置相关窗口并重建会话模型。参考[业务接入模板](Examples/Recipes/README.md)。 |

## 跨子应用导航

模块内部沿用原生导航。使用 UIKit 或 SwiftUI 类型化路径适配器时，在创建管理器前设置 `configuration.navigation.retainsSubApplications = true`，让 `open(route)` 保留来源子应用。默认关闭。正式切换子应用仍使用 `open(descriptor)`。[生命周期与宿主接入](Documentation/Guide.md#跨子应用导航)

在点击时用 `router.task` 绑定延迟跳转。两个示例均支持加载提示、取消与重试，页面隐藏时暂停本页采集。[页面任务与资源启停](Documentation/Guide.md#页面任务与资源启停)

## 文档与示例

**验证示例。** 在仓库根目录运行 [`python3 Tests/Readme/check.py`](Tests/Readme/check.py)。需要 `Examples/verify.sh` 生成的本地 SwiftPM 和 CocoaPods 产物。检查本身不安装依赖，校验安装声明、Podfile 语法、中英文示例、分 Target 编译和受支持编译器下的 Swift 6 MainActor 混合隔离。

额外传入 `--simulator <已启动模拟器的UDID>`，可验证独立静态业务库的优化链接和实际路由交付。脚本比较未链接、普通链接、`-ObjC` 和定向加载。临时产物退出时清理。该检查集成于 `MODORA_RELEASE_CHECKS=1` 的完整 iOS 验证，当前 CI 在标签和手动发布检查中执行，普通推送与 PR 默认不执行。

[业务接入模板](Examples/Recipes/README.md)涵盖下单重试、回调退订、账号切换、窗口隔离、UIKit 改栈和 SwiftUI 资源管理。

[接入指南](Documentation/Guide.md) · [独立路由和自动注入](Documentation/Guide.md#独立路由和自动注入) · [外部链接](Documentation/Guide.md#外部链接) · [异步路由拦截](Documentation/Guide.md#异步路由拦截) · [场景状态与导航时机](Documentation/Guide.md#场景状态与导航时机) · [运行 Demo](Documentation/Guide.md#运行-demo)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

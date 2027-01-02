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
| 已有应用 | [渐进接入](#已有项目) | 只替换一条跨模块跳转，验证旧导航仍正常 |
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

## SwiftUI

新建 `OrdersRoot.swift`，将下面的路由实现和窗口根视图加入应用 Target。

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

下面使用启用 Scene 的 iOS 项目。新项目可在现有 `SceneDelegate` 中使用这段代码。确认场景配置指向该类。若改用代码创建窗口，请移除该场景的 Storyboard 名称。已有 Storyboard 或 Coordinator 的项目保留原来的窗口与根控制器，直接看[渐进接入](#已有项目)。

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

点击右上角 **Open**，原生导航栈应推入标题为 `Order 10086` 的页面，点击返回可回到首页。这里在用户点击时绑定，保证导航控制器已挂窗。正式项目可返回自己的详情控制器，在 `viewDidLoad()` 中配置视图。需要分发应用级事件时，在现有 `AppDelegate` 持有 `ModoraApplicationAdapter`，在启动回调中调用 `adapter.didFinishLaunching(application)`。参考[完整 UIKit 示例](Examples/Native/NativeApp.swift)。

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
| Profile | OrderContracts、`ModoraRouter` | 接收页面的 `ModuleRouter`，只使用请求类型发起跳转 |
| App | `Modora`、Orders、Profile | 链接实现，持有窗口管理器，绑定 UI |

Profile 无需依赖 Orders。若项目已有同等职责的契约库，可直接复用。只有一个应用 Target 时不必为此拆包。

### 已有 UINavigationController

把上例的 `adapter.connect` 和四个前后台事件、断开事件合入现有场景代理。已有代理方法只追加转发，保留原逻辑。在导航栈首次可见或切换 Tab 的转场结束后执行以下操作。

```swift
guard modora.attach(navigationController) else { return }
```

绑定失败先检查当前窗口、选中的 Tab 和转场状态，等下次可见事件再试。已有统一改栈出口的项目推荐改用 `synchronization: .hostEvents`，在实际写入后调用 `modora.navigation.didChangeStack(in: navigationController)`，包括替换中间页。返回权限要在改栈前检查。参考[已有导航模板](Examples/Recipes/HostNavigation.swift)和[场景接入](Documentation/Guide.md#场景状态与导航时机)。

**只有 AppDelegate 的旧项目**可以先接入独立服务和非 UI 路由，原有页面继续走项目自己的导航。`attach` 要求导航控制器已经挂在有 `UIWindowScene` 的窗口上。若尚未启用场景，先保留现有宿主，等启用场景后再采用上面的原生栈绑定方式。

### 已有 NavigationStack

iOS 16 或 macOS 13 及以上可继续使用已有的类型化路径。按以下顺序接入[完整路径示例](Documentation/Guide.md#swiftui)。

1. 保留现有路径枚举的业务分支，新增 `case visit(UUID)`。用 `SwiftUINavigationAdapter` 的读写闭包访问同一份路径，`embed` 和 `extract` 负责访问标识与枚举的双向转换。
2. 每个窗口持有并观察适配器，用 `ModoraManager(navigator: adapter.session)` 创建管理器，确认 `adapter.attach(modora)` 成功。根视图保留 `.modoraLifecycle(modora)`。
3. 将原有栈绑定改为 `NavigationStack(path: adapter.binding)`。在已有 `navigationDestination` 中用 `ModoraPageView(modora, id: id)` 展示 `.visit(let id)`，其余分支保持不变。
4. 若 Coordinator 直接写底层数组，在统一写入后调用 `adapter.observedChange()`。使用类型擦除的 `NavigationPath` 时为受管页面保留独立的类型化区段。iOS 15 可使用上面的 `ModuleHostView` 或 UIKit 方案。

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

[业务接入模板](Examples/Recipes/README.md)涵盖下单重试、回调退订、账号切换、窗口隔离、UIKit 改栈和 SwiftUI 资源管理。

[接入指南](Documentation/Guide.md) · [独立路由和自动注入](Documentation/Guide.md#独立路由和自动注入) · [外部链接](Documentation/Guide.md#外部链接) · [异步路由拦截](Documentation/Guide.md#异步路由拦截) · [场景状态与导航时机](Documentation/Guide.md#场景状态与导航时机) · [运行 Demo](Documentation/Guide.md#运行-demo)

[SwiftUI](Examples/Shared/ModoraExampleApp.swift) · [UIKit](Examples/Native/NativeApp.swift) · [ModoraDemo](ModoraDemo.xcodeproj) · [MIT](LICENSE)

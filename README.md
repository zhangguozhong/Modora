# Modora

**简体中文** · [English](README.en.md)

[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-F05138)](Package.swift)
[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-007AFF)](#安装)
[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-555555)](#安装)
[![Swift Package Manager](https://img.shields.io/badge/SPM-supported-2E7D32)](#swift-package-manager)
[![CocoaPods via Leo Specs](https://img.shields.io/badge/CocoaPods-Leo%20Specs-CC0000)](#cocoapods)
[![MIT License](https://img.shields.io/badge/License-MIT-2563EB)](LICENSE)

Modora 是面向 SwiftUI 和 UIKit 的 Swift 模块化架构框架。你可以从一个独立路由或服务开始，也可以将一组页面和业务逻辑组织成有独立生命周期的子应用。纯 Swift 项目可单独引入 `ModoraCore`。

## 框架能力概览

| 能力 | 使用方式 |
| --- | --- |
| 自动注册 | 通过 Swift 宏和 Mach-O 元数据发现模块与路由，无需手写注册列表。 |
| 类型安全路由 | 用 `TypedRoute` 声明返回类型，用 `ActionRoute` 声明操作。调用方可分别通过 `open`、`resolve` 和 `perform` 展示页面、获取组件或执行操作。 |
| 自动依赖注入 | 在页面、组件和 ViewModel 中使用 `@Injected`、`@OptionalInjected` 或 `@LazyInjected`，按需获取服务。 |
| 模块与子应用 | 用 `@BizModule` 提供服务，用 `@SubApp` 管理子应用的页面入口和生命周期。独立路由只需 `@RouteProvider` 和 `@Route`。 |
| 多窗口隔离 | 每个 Scene 使用独立的 `ModoraManager`，分别管理导航历史、模块实例和组件作用域。 |
| 动态卸载 | 按依赖关系安全卸载或级联卸载模块，之后可重新启用。卸载释放受管理的实例，已编译的代码仍保留在应用中。 |
| 自动资源回收 | 独立组件的最后一个外部引用释放后，框架清理对应作用域，并按保留策略回收闲置模块。 |
| SwiftUI 与 UIKit | 使用内置容器，或通过 [ModuleNavigator](#接入已有导航) 接入已有导航。参见 [SwiftUI 与 UIKit 示例](#运行-demo)。 |

## 安装

最低部署目标为 iOS 15、macOS 12。宏需要 Swift 5.9 或更新的编译器。UIKit 示例运行在 iOS 上。请在同一应用中选择一种依赖管理方式。

### Swift Package Manager

在 Xcode 中选择 **File → Add Package Dependencies**，输入仓库地址，选择版本 `0.6.0`。

```text
https://github.com/zhangguozhong/Modora.git
```

也可以在 `Package.swift` 的 `dependencies` 中添加

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "0.6.0")
```

在使用框架的 target 中添加产品，例如 `.product(name: "ModoraUIKit", package: "Modora")`。首次解析依赖时 SwiftPM 可能需要获取与编译器匹配的 SwiftSyntax。

### CocoaPods

Modora 通过 [Leo 公共 Specs 索引](https://github.com/zhangguozhong/leo-podspecs) 分发。首次接入时在 Podfile 顶部添加该源，保留官方 CDN 以解析其他依赖。在应用 target 内直接声明 `pod 'Modora'`。

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora'
end
```

将 `MyApp` 换成应用的 target 名，执行 `pod install`，用 Xcode 打开生成的 `.xcworkspace`。只需原生 UIKit 时改为 `pod 'Modora/UIKit'`，固定版本可写 `pod 'Modora', '0.6.0'`。

- 仅配置官方 CDN 无法解析 Modora。若本机已缓存旧索引，请用 `pod repo list` 查看 Leo 源的本地名称，再执行 `pod repo update <本地名称>` 同步该源。
- 已安装旧版本的项目可在同步索引后执行 `pod update Modora --no-repo-update`，并核对 `Podfile.lock` 中的版本。
- 从 Git 或本地路径迁移时，移除旧声明中的 `:git`、`:tag` 或 `:path`，确认 Podfile.lock 中的 Modora 位于 Leo 源的 `SPEC REPOS` 下。

Pod 通过 Xcode 命令行工具和 Python 3 标准库在 Mac 上构建宏插件。请保留 `OTHER_SWIFT_FLAGS` 与 `OTHER_LDFLAGS` 的 `$(inherited)` 设置。插件仅用于编译，不需要嵌入 App。

| 用途 | SwiftPM 产品及 import | CocoaPods 子规格 | Pod import |
| --- | --- | --- | --- |
| SwiftUI 和 UIKit | Modora | Modora | Modora |
| SwiftUI | ModoraSwiftUI | Modora/SwiftUI | Modora |
| 纯 UIKit | ModoraUIKit | Modora/UIKit | Modora |
| 无 UI 业务 | ModoraCore | Modora/Core | Modora |

## SwiftUI 快速开始

将业务类型声明为文件顶层的非泛型 `final class`。以下示例使用完整的 `Modora` 产品，宿主按路由打开页面，并在首次打开时解析服务。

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

    let text = "你好，Modora"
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

在 `WindowGroup` 中显示 `RootView()`。每个窗口持有自己的管理器。UIKit 中可以使用 `ModuleHostController(modora)` 挂载页面，并由应用和场景代理转发生命周期。完整接入见下方示例。

## 独立路由和自动注入

文件顶层的 `@RouteProvider` 枚举或结构体可以管理多个页面，不需要声明子应用。框架为每组生成一条注册记录，通过请求类型查找目标，调用方无需引用具体页面。纯路由项目也可以不声明任何服务。

下例在同一个窗口中让 SwiftUI 页面和 ViewModel 共享订单服务。将 `OrdersRoot()` 放入 `WindowGroup`，也可以直接使用已有的窗口管理器。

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
        "订单 " + id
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
        // 转场可能延迟移除旧视图。退出后不再访问失效的页面模型。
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
            TextField("订单号", text: $orderID)
            Button("打开订单") {
                modora.open(OrderDetailRoute(orderID: orderID))
            }
            .disabled(orderID.isEmpty)
            ModuleHostView(modora)
        }
        .modoraLifecycle(modora)
    }
}
```

### UIKit 和现有项目

在 UIKit 项目中，把上例路由方法的返回类型换成控制器，直接返回 `OrderController()`。每种请求在一个管理器中只能有一个目标，勿同时注册两个相同的订单请求。控制器和模型使用同样的注入语法。

```swift
import UIKit
import Modora

@Injectable
final class OrderController: UIViewController {
    @Injected private var service: any OrderReading
    @Injected private var router: ModuleRouter

    override func viewDidLoad() {
        super.viewDidLoad()
        // 此处已完成注入。路由工厂不应提前读取 view 或调用 loadViewIfNeeded()。
        view.backgroundColor = .systemBackground
    }
}
```

- 使用内置容器或现有 `ModuleNavigator` 均可。框架自动绑定路由直接返回的 `@Injectable` 对象。自行创建的模型、嵌套视图或被 `AnyView` 包装的对象需要在包装前调用 `try context.bind(value)`，不要重复绑定。属性包装器不会自动搜索窗口或全局容器。
- SwiftUI 子视图通过 `@Environment(\.modoraRouter)` 读取页面路由器。内置容器自动传递，自定义容器可使用 `.environment(\.modoraRouter, presentation.router)`。页面退出后旧路由器忽略跳转。
- 子应用可直接声明 `@Route` 方法，或用 `@RouteProvider(OrderApplication.self)` 将一组路由挂入已注册的子应用。需要访问所属实例时使用 `try context.application(OrderApplication.self)`。旧的 `destinations` 继续生效，冲突会被拒绝。
- 推荐在 `enum` 的同步静态方法上声明 `@Route`，无需构造提供者。也支持 `struct` 静态方法、原有无参结构体实例方法和子应用实例方法。首个参数为具体请求，后续可以接收 `RouteContext` 或 `ModuleRouter`。提供者内部的条件编译分支随目标平台展开。
- 通过 `modora.descriptor(for: OrderRoutes.self)` 查询路由组，使用 `unload`、`enable` 管理可用性。入口全集 `modules` 包含路由组，`routeProviders`、`subApps` 和 `bizModules` 分别列出各类入口。

### UIKit 业务协议的类型约束

在对外契约中，视图协议继承 `UIViewContract`，控制器协议继承 `UIViewControllerContract`。SwiftPM 使用 `import ModoraUIKit`，CocoaPods 使用 `import Modora` 并启用 UIKit 子库。两者都需要导入 UIKit。

```swift
public protocol OrderCardDisplaying: UIViewContract {
    func refresh()
}

public protocol OrderDetailDisplaying: UIViewControllerContract {
    func refresh()
}
```

持有 `any OrderCardDisplaying` 的调用方可以直接把卡片传给 `addSubview(_:)`。持有 `any OrderDetailDisplaying` 时可直接调用 `pushViewController(_:animated:)`。两者都在主执行器上使用。声明业务协议无需注册；要通过 `resolve` 获取实例，仍需为对应请求提供路由实现。

### 跨模块取组件或执行操作

两个入口 `modora`（窗口管理器）和 `router`（当前页面或组件的路由器）均支持下列调用。

| 调用 | 适用场景 | 对当前页面的影响 |
| --- | --- | --- |
| `open(request)` | 将页面交给内置容器或自定义导航器 | 提交展示和历史 |
| `try await resolve(request)` | 根据 `TypedRoute.Output` 取得实例或数据 | 保持当前页面 |
| `try await resolve(request, as: UIView.self)` | 显式指定旧 `ModuleRoute` 的目标类型 | 保持当前页面 |
| `try await perform(request)` | 执行 `ActionRoute` 的同步操作 | 不发布页面，结束即清理 |
| `canOpen(request)` | 查询当前窗口能否导航到唯一、已启用的入口 | 不创建服务，不执行拦截器 |

`canOpen` 对操作路由、已失效的路由器、后台或暂停的窗口返回 `false`。它无法预测权限、工厂错误或宿主是否支持返回的 UI 类型。实际的打开与获取都会执行访问拦截。异步获取和操作的失败直接抛给调用方。请勿在模块 `prepare()` 中等待同一队列的请求。

**契约模块**只公开请求和能力协议。下面使用前文的 `OrderCardDisplaying`。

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

**实现模块**引用契约，页面类和服务实现可以保持内部可见。宏在编译期校验返回类型。每个提供者生成一条注册记录，不需要维护名称表。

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

**调用模块**只导入契约和框架。在主执行器的异步方法中可以直接把结果交给 UIKit。宿主需要链接实现模块。

```swift
let card = try await router.resolve(OrderCardRoute(orderID: order.id))
card.refresh()
stackView.addArrangedSubview(card)
try await router.perform(ClearOrderCache())
```

如需控制器，将 `Output` 设为 `UIViewController` 或 `any OrderDetailDisplaying`。普通数据也可以作为结果，`Output = Order?` 的 `nil` 是正常结果。没有结果的操作使用 `ActionRoute`，通过 `perform` 等待执行完成。同步工厂可以抛错，外部写入等业务副作用无法自动撤销。

**SwiftUI** 的跨模块契约可以声明 `Output = AnyView`。在静态工厂内使用 `try context.view(OrderBadge())`，它会先绑定具体 View，再擦除类型。直接包装成 `AnyView(OrderBadge())` 会隐藏内部注入点。若 ViewModel 由工厂创建，先调用 `try context.bind(model)`。SwiftPM 请链接并导入 `ModoraSwiftUI` 或 `Modora`，UIKit 同理使用 `ModoraUIKit` 或 `Modora`。

**生命周期**由获取结果的窗口管理。每次获取都有独立的 `.page` 缓存，同一访问内模型与页面共享。UIKit 对象和 SwiftUI 包装视图持有各自的作用域令牌。移出父视图、切换当前页面都不会使外部仍在持有的组件失效。最后一份引用释放后，清理操作进入窗口队列。请勿在 `onRelease` 闭包里强引用组件，工厂应每次创建新的 UI 实例。普通值不自动延长作用域，如需绑定自定义值对象可遵循 `RouteScopeRetaining`。自定义引用对象可遵循 `RouteScopeObject`。

安全卸载会拒绝移除仍被组件使用的入口和服务。级联卸载使受影响组件失效，会话重置或断开窗口会清理全部独立作用域。宿主自行管理的 UI 仍需自行移除。延迟回调使用 `try $service.value()`，不要访问已经失效的必选属性。

### 操作依赖和窗口边界

执行 `perform` 时，框架先准备依赖，再检查取消并调用一次操作。准备失败不会进入操作。宏能识别同步操作方法体中直接写出的 `context.resolve(OrderReading.self)`。普通条件分支中的直接引用也可能提前准备。通过辅助函数、闭包、条件编译或动态类型访问服务时，可在操作契约中补充声明，例如

```swift
struct RefreshOrders: ActionRoute {
    @MainActor
    static var requiredServices: [Any.Type] {
        [OrderReading.self]
    }
}
```

未声明的间接依赖如果尚未准备好，同步访问会失败。框架不会重放操作。取消只作用于对应请求，正在执行的异步准备需要配合检查取消。进入同步业务代码后，已提交的写入仍由业务处理。

- 每个窗口使用自己的管理器。断开或替换窗口会让旧的必选和延迟注入失效，即使新窗口注册了同类型服务。重置后如需复用同一对象，先等待 `await modora.waitUntilIdle()`。同时将它绑定到另一个窗口会报 `alreadyBound`。
- 直接返回由 `.page` 工厂创建的组件时，作用域改用弱引用查找该根对象。内部缓存的子模型不会替根对象延长租期。不要将模块、会话、窗口或应用共享缓存中的引用对象作为独立组件根，这会触发 `lifetimeMismatch`。可以让新创建的组件注入共享服务。
- 页面临时使用的服务被级联卸载时，只移除相关页面和组件。同一路由组内不依赖该服务的独立组件仍然可用。模块本身声明的长期依赖仍按模块级联处理。最后一个引用释放后，框架合并清理请求，宿主可通过 `waitUntilIdle()` 等待队列结算。

可运行的三模块样例见 [契约](Tests/RouteModules/Contracts.swift)、[调用方](Tests/RouteModules/Caller.swift) 和 [实现](Tests/RouteModules/Feature.swift)。

### 服务访问和释放

| 声明 | 行为 |
| --- | --- |
| `@Injected private var service: any OrderReading` | 必选，缺失时本次激活失败。已成功绑定的属性直接读取缓存。 |
| `@OptionalInjected private var service: (any OrderReading)?` | 未注册时为 nil。重复注册、类型错误和准备失败仍会报错。 |
| `@LazyInjected(OrderReading.self) private var service` | 使用 `try await service.get()`，第一次请求才解析，同一属性的并发请求共享准备任务。 |

`@BizModule` 和 `@SubApp` 自动生成属性绑定，原有 `inject(_:)` 在自动绑定后执行。普通页面或模型需要 `@Injectable`。将注入属性直接写在类型主体内，单独声明每个实例属性。不要在初始化器、属性默认值或作用域结束后直接读取必选服务。未绑定时直接访问会触发前置条件失败，异步回调应使用 `try $service.value()` 检查有效性。

页面在构建后、展示前完成服务准备。同步构建期间可组合依赖，依赖异步准备结果的操作请放在展示后执行。不要在模块的 `prepare()` 中等待延迟依赖，应将其声明为必选依赖。同步注入上下文只在构建阶段有效。

`ServiceFactory` 新增 `.page` 作用域，同一页与其模型共享，重复打开同一路由也重新创建。页面离开、构建回滚、卸载或会话重置时，框架清除页面绑定并执行 `context.onRelease`。模块不能直接注入页面级工厂。原有 `.application`、`.scene`、`.session`、`.module` 和 `.transient` 语义保留。业务自行持有的强引用仍需自行释放。已有项目如果穷举匹配 `ServiceScope` 或 `ModoraError`，请补充 `.page` 或 `.alreadyBound` 分支。


## 接入已有导航

`ModuleHostController` 和 `ModuleHostView` 都是可选容器。已有项目可以在每个窗口创建自己的 `ModuleNavigator`，由宿主决定如何展示页面。业务继续使用 `@BizModule`、`@SubApp`、`home`、`ModuleDestination` 和 `modora.open(...)`。应用与场景生命周期仍通过原有适配器接入。

导航协议随 Core 一起提供。下面的 SwiftUI 示例将展示结果写入窗口自己的状态，完整视图见 [SwiftUI Demo](Examples/Shared/ModoraExampleApp.swift)。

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

在窗口根视图持有会话，使用 `@ObservedObject` 观察导航器。渲染当前页面时用 `current?.token` 作为视图标识，避免重复打开相同路由时复用旧状态。[UIKit Demo](Examples/Native/NativeApp.swift) 直接操作现有 `UINavigationController`，仅替换自己负责的位置，卸载时恢复占位页。每个页面只交给一个展示端，避免两个容器同时挂载一个控制器。

| 回调 | 宿主如何处理 |
| --- | --- |
| `.open(let target)` | 展示首页或路由结果。通过 `target.id` 识别模块，通过 `target.token` 区分同一模块的多次访问。 |
| `.back(let target)` | 使用管理器按历史记录重新构造的目标页面。若宿主维护导航栈，需要同步替换旧页面。 |
| `.clear(let previousID)` | 卸载、销毁、重置或窗口断开时释放对应页面。异步动画完成前再次比对令牌，避免移除新页面。 |

- 导航回调在主执行器上同步执行，每条命令最多通知一次。跨模块切换会合并中间空值。访问被拒绝且原页保留时没有回调。无页面的子应用仍会收到 `.open` 或 `.back`，此时 `target.page` 为 `nil`。
- `modora.goBack()` 管理逻辑返回。原生手势、导航栏返回按钮或 SwiftUI 路径修改由宿主接入，框架不会自动拦截。不要在处理 `.back` 时再次调用 `goBack()`。动画由宿主负责，`waitUntilIdle()` 只等待管理器队列。
- 管理器强持有导航器。导航器回引管理器或宿主控制器时请使用弱引用。只保存当前需要的页面，避免把包含页面的导航事件长期放入历史记录。
- 原有 `currentPage`、`presentationID` 和 `pageChanges` 均保留。只需服务的项目无需创建导航器。

## 运行 Demo

克隆仓库后，在 Xcode 中选择 iPhone 模拟器即可运行。示例引用仓库内的库源码，方便同时调试框架和业务代码。

| 示例 | SwiftPM 工程及 Scheme | CocoaPods 目录 |
| --- | --- | --- |
| [SwiftUI](Examples/Shared/ModoraExampleApp.swift) | [ModoraPackageExample.xcodeproj](Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraPackageExample` | [Examples/CocoaPods](Examples/CocoaPods) |
| [传统 UIKit](Examples/Native/NativeApp.swift) | [同一工程](Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraNativePackageExample` | [Examples/UIKit](Examples/UIKit) |

- 两个接入示例使用独立路由，无需子应用，默认使用自定义导航。在 Scheme 的启动参数中加入 `--default-container` 可切换至内置容器。
- SwiftUI 示例展示 View 与 ViewModel 自动注入、页面挂载和实例数量。点击「卸载页面和服务」，再点击「通过路由打开」。
- UIKit 示例使用 `UIApplicationDelegate`、`SceneDelegate` 和 `UINavigationController`。点击导航栏的「卸载」和「打开」，观察页面的移除和重建。无需 SwiftUI。
- 使用 CocoaPods 示例时，先在表中对应目录运行 `pod install`，再打开该目录下的 `.xcworkspace`。
- 要查看多个子应用之间的路由、依赖与生命周期，可直接打开 [ModoraDemo.xcodeproj](ModoraDemo.xcodeproj)，运行 `ModoraDemo`。

## 许可证

[MIT](LICENSE)

# Modora

Modora 是一个 Swift 模块管理框架。用 `@BizModule` 声明服务，用 `@SubApp` 声明带页面入口的子应用。框架通过 Swift 宏和 Mach-O 元数据自动发现类型，按需创建实例，并管理依赖、路由和生命周期。

- **SwiftUI 与 UIKit** 共用同一套业务协议。纯 UIKit 工程可只引入 UIKit 适配层。
- **类型安全的服务与路由** 通过协议解析依赖，通过 Swift 类型传递路由参数。
- **多窗口** 每个 Scene 持有独立管理器，分别管理页面、导航和模块实例。
- **资源释放** 支持按需预热、卸载和重新启用。卸载释放受管理的实例，已编译的代码仍保留在应用中。

## 安装

从 `0.5.0` 起，可以通过 [ModuleNavigator](#接入已有导航) 接入已有导航。使用内置容器的项目可继续沿用原有初始化方式。

最低部署目标为 iOS 15、macOS 12。宏需要 Swift 5.9 或更新的编译器。UIKit 示例运行在 iOS 上。请在同一应用中选择一种依赖管理方式。

### Swift Package Manager

在 Xcode 中选择 **File → Add Package Dependencies**，输入仓库地址，选择版本 `0.5.0`。

```text
https://github.com/zhangguozhong/Modora.git
```

也可以在 `Package.swift` 的 `dependencies` 中添加

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "0.5.0")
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

将 `MyApp` 换成应用的 target 名，执行 `pod install`，用 Xcode 打开生成的 `.xcworkspace`。只需原生 UIKit 时改为 `pod 'Modora/UIKit'`，固定版本可写 `pod 'Modora', '0.5.0'`。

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

- 两个示例默认使用自定义导航。在 Scheme 的启动参数中加入 `--default-container` 可切换至内置容器。
- SwiftUI 示例展示服务注入、页面挂载和实例数量。点击「卸载页面和服务」，再点击「通过路由打开」。
- UIKit 示例使用 `UIApplicationDelegate`、`SceneDelegate` 和 `UINavigationController`。点击导航栏的「卸载」和「打开」，观察页面的移除和重建。无需 SwiftUI。
- 使用 CocoaPods 示例时，先在表中对应目录运行 `pod install`，再打开该目录下的 `.xcworkspace`。
- 要查看多个子应用之间的路由、依赖与生命周期，可直接打开 [ModoraDemo.xcodeproj](ModoraDemo.xcodeproj)，运行 `ModoraDemo`。

## 许可证

[MIT](LICENSE)

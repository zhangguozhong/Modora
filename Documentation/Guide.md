# Modora 接入指南

[README](../README.md) · [English](Guide.en.md)

- [迁移到 3.0](#迁移到-30)
- [迁移到 2.0](#迁移到-20)
- [安装](#安装)
- [独立服务与能力组合](#独立服务与能力组合)
- [按需解析服务](#按需解析服务)
- [SwiftUI 快速开始](#swiftui-快速开始)
- [独立路由和自动注入](#独立路由和自动注入)
- [请求、导航结果和可选产品](#请求导航结果和可选产品)
- [场景状态与导航时机](#场景状态与导航时机)
- [接入已有导航](#接入已有导航)
- [运行 Demo](#运行-demo)
- [超时与诊断](#超时与诊断)

## 迁移到 3.0

SwiftPM 产品、Pod 名称和导入方式保持不变。迁移时同时检查初始化参数、属性访问和 KeyPath。在 2.7 中可以先用无参构造再写分组属性。3.0 也支持直接传入分组配置。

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

只修改 Modora 类型上的调用，保留 UIKit 的 `present(_:animated:completion:)`。需要一次性业务结果时用 `openForResult`，只等展示令牌时用 `openAndWait`。`ApplicationEntry`、`ModuleRoute`、`ModuleDestination` 和 `ModuleRouter` 不改名。

使用 `let gate = modora.navigation` 时，紧邻实际改栈操作校验目标。返回允许后仍由宿主执行原生操作，再上报变化。宿主事件模式下，直接替换导航栈也要上报。

可以忽略后台会话返回的 UUID。同一标识存在多批任务时，请保存令牌并传给 `finishBackgroundSession(_:batch:)`。原先保存返回 `Void` 的方法引用时，改用闭包 `{ id, done in _ = adapter.beginBackgroundSession(id, completion: done) }`。

```swift
let configuration = ModoraConfiguration(
    navigation: .init(maximumHistoryCount: 50, timing: .whenActive),
    diagnostics: .init(isEnabled: false),
    timeout: .init(entryValidation: 5, systemEvent: 15)
)
```

- 默认值保持不变。入口校验超时为 nil 表示不限时，零表示立即拒绝。关闭普通日志后错误诊断仍然有效。
- 仅在批量导出时使用 `modora.startupMetrics.mapValues(\.totalDuration)`。需要快照时一次性保存 `configurationIssues`。`validateOrThrow()` 抛出首个已知注册错误。服务依赖图仍需独立校验。
- 动态布尔参数改用 `synchronization: flag ? .hostEvents : .automatic`。宿主模式在实际改栈后继续调用 `modora.navigation.didChangeStack(in: nav)`，并检查绑定返回值。UIKit 适配器绑定单一会话，多栈切换请使用管理器，切回时指定所需的同步策略。

## 迁移到 2.0

1. 删除普通 View、VC 和 ViewModel 的 `@Injectable` 标记。已安装应用服务后可以直接初始化对象。路由内的 `context.bind(DetailModel())` 改为 `DetailModel()`，包装器在初始化时接入当前构造事务。
2. 将 `try await cache.get()` 改为 `try await cache.value`。仅涉及 `LazyInjected`，Swift 的 `Result.get()` 不变。
3. `ServiceInjectable` 不再提供默认实现，`LegacyBindingError` 已移除。需要补绑的预建对象必须手写钩子，并把绑定错误传给外层事务。以下示例假设宿主已注册 `OrderReading`。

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

手动绑定的对象在异步准备阶段不可读取，重置会话时立即失去访问权限。保留返回的 `ScopedValue` 直至使用结束。`make` 的闭包应就地创建对象。返回外部实例不会自动补绑其属性，`isValid` 仅描述作用域是否有效。框架不扫描对象树。对可能失效的来源使用 `@OptionalInjected` 或 `try $orders.value()`。已有窗口归属的实例不可转移给另一窗口。

`withReadyInjection` 仍只读已预热缓存。需要按需创建服务的窗口请使用 `withServiceScope`。

## 安装

以下示例使用 Modora 3.2.0。SwiftPM 和 CocoaPods 均支持按需导入。

最低部署目标为 iOS 15、macOS 12。宏需要 Swift 5.9 或更新的编译器。UIKit 示例运行在 iOS 上。请在同一应用中选择一种依赖管理方式。

### Swift Package Manager

在 Xcode 的 **File → Add Package Dependencies** 中输入下方仓库地址，选择版本 `3.2.0`。使用本地源码时选择 **Add Local**，选中包含 `Package.swift` 的目录。

```text
https://github.com/zhangguozhong/Modora.git
```

也可在 `Package.swift` 的 `dependencies` 中添加

```swift
.package(url: "https://github.com/zhangguozhong/Modora.git", exact: "3.2.0")
```

在使用框架的 target 中添加产品，例如 `.product(name: "ModoraUIKit", package: "Modora")`。首次解析依赖时 SwiftPM 可能需要获取与编译器匹配的 SwiftSyntax。

### CocoaPods

Modora 通过 [Leo Specs 索引](https://github.com/zhangguozhong/leo-podspecs) 分发。请在 Podfile 中保留所需的公共源，并添加 Leo Specs。使用本地源码时，参考[完整接入 Podfile](../Examples/CocoaPods/Podfile) 或 [UIKit Podfile](../Examples/UIKit/Podfile)，将入口和依赖的 `:path` 指向同一份源码。

```ruby
source 'https://github.com/zhangguozhong/leo-podspecs.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static
  pod 'Modora', '3.2.0'
end
```

将 `MyApp` 换成应用的 target 名，执行 `pod install`，用 Xcode 打开生成的 `.xcworkspace`。只需原生 UIKit 时改为 `pod 'Modora/UIKit', '3.2.0'`。

**应用项目优先使用统一入口。** 以只接入路由为例，下面两种 Podfile 写法任选其一。

| 接入方式 | Podfile 声明 | 推荐场景 |
| --- | --- | --- |
| 统一入口（推荐） | `pod 'Modora/Router', '3.2.0'` | 应用项目可用同一套子规格选择功能，组合多项时只需维护一个版本号。 |
| 独立 Pod | `pod 'ModoraRouter', '3.2.0'` | 只依赖路由的 SDK 或基础库可直接声明所需的实现包。在库的 podspec 中可写 `s.dependency 'ModoraRouter', '~> 3.2.0'`。 |

`Modora/Router` 只声明对同版本 `ModoraRouter` 的依赖，不额外编译包装模块。单独选择路由时，两种方式都使用 `import ModoraRouter`，都不会引入 `ModoraModule`、`ModoraService` 或 UI 适配层。直接引入多个独立 Pod 时，版本约束仍须满足共享依赖的要求。

如果只需要模块、路由和服务，可以把上面的 `pod 'Modora', '3.2.0'` 替换为一条组合声明。按需保留列表中的一项或多项即可，无需引入 UIKit 或 SwiftUI 适配层。

```ruby
pod 'Modora', '3.2.0', :subspecs => %w[Module Router Service]
```

在 Swift 文件中分别导入需要的模块。

```swift
import ModoraModule
import ModoraRouter
import ModoraService
```

- 仅配置官方 CDN 无法解析 Modora。若本机已缓存旧索引，请用 `pod repo list` 查看 Leo 源的本地名称，再执行 `pod repo update <本地名称>` 同步该源。
- 已安装旧版本的项目可在同步索引后执行 `pod update Modora --no-repo-update`，并核对 `Podfile.lock` 中的版本。
- 从 Git 或本地路径迁移时，移除旧声明中的 `:git`、`:tag` 或 `:path`，在 `Podfile.lock` 的 `SPEC REPOS` 中确认所选 Pod 来自 Leo 源。

Pod 通过 Xcode 命令行工具和 Python 3 标准库在 Mac 上构建宏插件。请保留 `OTHER_SWIFT_FLAGS` 与 `OTHER_LDFLAGS` 的 `$(inherited)` 设置。插件仅用于编译，不需要嵌入 App。

只接入服务时，在应用 target 中使用下面的本地声明。请按 Podfile 所在位置修改相对路径，Swift 代码中导入 `ModoraService`。

```ruby
modora_path = '../Modora'
%w[ModoraRegistry ModoraCore ModoraService].each do |name|
  pod name, :path => modora_path
end
pod 'Modora/Service', :path => modora_path
```

| 用途 | SwiftPM 产品及 import | CocoaPods 子规格 | Pod import |
| --- | --- | --- | --- |
| SwiftUI 和 UIKit | Modora | Modora | Modora |
| SwiftUI | ModoraSwiftUI | Modora/SwiftUI | Modora |
| 纯 UIKit | ModoraUIKit | Modora/UIKit | Modora |
| 模块生命周期 | ModoraModule | Modora/Module | ModoraModule |
| 路由 | ModoraRouter | Modora/Router | ModoraRouter |
| 服务注入 | ModoraService | Modora/Service | ModoraService |
| 管理器与共享契约 | ModoraCore | Modora/Core | ModoraCore |

## 独立服务与能力组合

**从 0.7.x 迁移**　`ModoraCore` 现在提供管理器与共享契约。原来只依赖 `ModoraCore` 或 `Modora/Core` 的项目，请按需添加功能产品或子规格，并改为导入对应的 Swift 模块。例如只需路由和服务时，SwiftPM 选择 `ModoraRouter` 和 `ModoraService`，CocoaPods 选择 `Modora/Router` 和 `Modora/Service`。两种方式都使用以下导入。

```swift
import ModoraRouter
import ModoraService
```

无 UI 项目若需全部三项功能，再添加并导入 `ModoraModule`。完整入口和两个 UI 入口已导出全部三项功能，原有导入保持不变。升级后请重新编译所有使用方。同一窗口的功能仍共用一个 `ModoraManager` 和一条命令队列。

| 需要的能力 | 最小声明 |
| --- | --- |
| 模块 | `@BizModule` 或 `@SubApp` |
| 路由 | `@RouteProvider` 和 `@Route` |
| 服务 | `@Service` 或 `ServiceFactory`，使用属性包装器按需解析 |
| 模块与路由 | 子应用的路由方法，或绑定子应用的路由组 |
| 模块与服务 | 在模块中注入服务，或让模块提供服务 |
| 路由与服务 | 返回可注入对象，或调用 `RouteContext.resolve` |
| 三者组合 | 按路由归属激活模块，准备依赖后提交结果 |

[七种组合的完整示例](../Tests/Combination.swift)使用同一个管理器验证模块依赖、路由失败后的清理和会话级服务复用。条件编译只用于让测试工程选择功能，业务项目直接导入选中的模块即可。

功能随声明自动装配。手动传入类型和宏发现使用相同的注册身份，无需配置功能列表。每个窗口各自维护路由索引和资源作用域。同一次操作失败时，框架依次释放候选资源、回滚模块和还原服务缓存。业务已发出的网络请求等外部操作需要自行补偿。

按需导入时，从 `ModoraModule` 使用生命周期和事件协议，从 `ModoraRouter` 使用 `TypedRoute`、`ActionRoute` 和 `RouteContext`，从 `ModoraService` 使用 `ServiceScope` 和注入包装器。原来直接限定为 `ModoraCore.` 的这些类型需要调整导入和限定名。完整入口保持原有写法。

无参的顶层 final class 可以使用 `@Service(UserProviding.self, scope: .application)`。直接按具体类注册时省略契约，写 `@Service(scope: .scene)`。默认作用域为 `.session`。构造独立服务不会自动执行模块生命周期。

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

需要构造参数时，使用工厂参数解析依赖。框架根据实际请求检测循环和作用域冲突。请勿让工厂从外部捕获更短命的对象，框架无法追踪这些隐式引用。相同契约只注册一次。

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

- 在主执行器调用异步入口。不要在 `init` 中读取注入属性，也不要在 `prepare` 内排队等待同一管理器。使用 `service` 直接获取模块提供的实例会像显式启动一样保留它。
- `.application` 在同一 ApplicationContext 内共享，手动工厂跨窗口共享时应复用同一工厂值。`.scene` 随窗口结束，`.session` 随会话重置，`.transient` 每次新建。`.module` 要求真实模块，`.page` 要求页面、绑定或路由结果上下文。独立路由需要按次缓存时请选择 `.page`。
- 在 `withServiceScope` 内创建窗口对象。普通值结果若需要保留清理动作，可用 `resolveScoped`，并在使用期间保留返回的 `ScopedValue`。已有 `resolve`、`open` 和 `perform` 调用保持不变。
- 从 0.6.x 迁移时，`modules` 仍包括路由组描述，`instances` 仅包含真实模块实例。独立服务不加入模块列表。请勿按描述数量推断实例数量。手写 Action 应返回 Void。旧 Any 擦除入口在执行后校验结果，框架不会自动重试外部操作。

### 初始化、回滚与销毁

1. 模块按依赖顺序逐个激活。若订单依赖用户，用户模块先完成 `prepare()`、`moduleDidCreate()`、生命周期同步和创建事件，订单模块再进入 `prepare()`。子应用完成创建后才执行 `home` 或所属路由。构造和注入阶段只适合组装依赖。
2. 页面新增依赖在展示前完成准备。失败时保留原页面及缓存，按依赖逆序清理本次新增的实例，并丢弃本次回调派生的启动和导航命令。独立用户请求仍会执行。已创建的模块可能收到补偿销毁，业务需要自行处理网络请求或持久化写入等外部副作用。
3. `@LazyInjected` 允许失败后重试。同一属性的并发访问共享一次加载。取消一个等待者不会取消其他有效请求，最后一个等待者退出时撤销提交权限。工厂不得把对象自身注入它的强持有属性，即使通过协议别名返回也会报 `circularDependency`。
4. 同一个 `ApplicationContext` 内共享的应用级工厂必须使用一致的传递依赖。手动注册时请复用工厂值。不同窗口若需要不同配置，应分别创建 `ApplicationContext`。不一致时获取服务会抛出 `incompatibleServiceConfiguration`。请在穷举 `ModoraError` 的代码中处理这个新分支。
5. `service` 在窗口队列内读取已提交的独立缓存。准备期间不能等待同一窗口的服务或路由，跨窗口形成循环等待也会报 `serviceInitializing`。准备结束后，继承任务上下文的子任务可以继续访问有效窗口。脱离原任务的操作需要宿主自行管理取消与来源。
6. 仅接收请求且没有服务依赖的独立操作会跳过页面分配，仍执行拦截和取消检查。只有操作的直接请求能使用预取值。对当前独立路由调用 `destroyInstance` 会退出该页并清空历史，另行 `resolve` 的组件仍持有各自作用域。禁用入口请调用 `unload`。
7. `startupMetrics[id]?.totalDuration` 记录从模块准备到创建事件结束的秒数。用相同的模块标识查询 `startupMetrics` 可以分别查看准备、创建、生命周期同步和总耗时，均不包含页面绘制。

### 子应用进入校验

通过 SwiftPM 或 CocoaPods 引入 Module 即可使用可选协议 `SubApplicationEntryValidating`。原有子应用无需新增空实现。[笔记示例](../App/Features/Notes.swift) 使用已注入的依赖校验进入条件。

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

示例用布尔值表示登录状态。实际项目可从已注入的会话服务读取。校验在页面构建和依赖准备完成后执行，不能拦截更早的构造副作用。需要提前拒绝构建时使用 `shouldOpenModule` 或 `shouldOpenRoute`。

- 首次展示、跨子应用打开和返回时校验。同一子应用内换页、预热、独立路由、`resolve` 和 `perform` 不触发。拒绝时抛错，原页与返回记录保持不变。框架保留 `ModoraError`，其他业务错误和超时报告为 `navigationRejected`。
- A 最后一次退出并且 B 首次进入时的正式顺序为 A.`subAppWillExit()` → B.`subAppWillEnter()` → A.`subAppDidExit()` → 发布 B → B.`subAppDidEnter()`。这些是逻辑展示通知。这些回调适合交接子应用共享状态。保活时页面可能先隐藏，页面独占资源应按[页面可见性](#页面任务与资源启停)启停。
- 以前在 `subAppWillEnter()` 内调用卸载来拒绝进入的代码，应迁至 `validateEntry()` 并抛错。正式通知中的导航和卸载排队执行。登出和断窗立即撤销后续展示权限，已发出的通知无法撤销。
- 每个窗口可通过 `ModoraConfiguration.timeout.entryValidation` 设置校验秒数。默认 `nil` 表示不限时，非正数或非有限值立即拒绝。超时、断窗或外部卸载相关依赖会撤销本次写入权限并请求取消。只要业务让出主执行器，窗口就能继续处理后续命令，无需等待旧任务返回。
- `await modora.waitUntilIdle()` 等待队列空闲。宿主需要等待实际销毁时使用 `await modora.waitForCleanup()`。旧任务退出前保留相关资源，再次进入同一缓存实例可能得到 `.busy`。请响应取消，勿在校验中等待本窗口的服务、路由或清理。同步阻塞、永不返回的任务、`Task.detached` 和外部副作用需由业务自行管理。
- 可选的 `modora.onEntryValidationFailure` 在逻辑回滚后提供模块描述和 `.timedOut`、`.busy`、`.cancelled` 或 `.rejected(underlying:)`。其中取消指校验器主动抛出 `CancellationError`。已失效的事务不会向新会话报告错误。原有错误通道保持兼容，生产日志请勿直接记录原始业务错误。

### 会话、卸载和失败恢复

- 无论是否连接 Scene，`resetSession()` 都会让旧会话派生的任务失去向当前管理器提交业务操作的权限。由宿主在新账号认证成功后调用 `startSession()`。需要等待事件处理者和延迟销毁完成时，在容器外部调用 `await modora.waitForCleanup()`。
- 模块回调中创建的普通 `Task` 继承实例身份。卸载再启用同一类型不会恢复旧实例的权限。销毁和资源清理回调只负责清理。框架无法自动取消 `Task.detached`、网络请求或第三方回调，请在 `context.onRelease` 中取消自己的工作。
- 同一管理器内，失败事务派生的暂停、启用、卸载、实例销毁、启动及导航请求会被丢弃。事件完成回调仍然结算一次，但不能借回调恢复失败操作。宿主可在激活失败后的 `onDiagnostic` 中发起独立恢复请求。该回调也接收普通日志，请先区分错误并避免无限重试。
- `ApplicationContext.releaseUnusedServices()` 保留活跃窗口直接使用的应用服务及它们通过工厂解析的传递依赖。最后一个窗口释放租约后再次调用，即可清理无人使用的条目。

## 按需解析服务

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

- 宿主持有管理器，启动时调用一次 `try modora.installApplicationServices()`。此后可直接创建 `OrderViewModel()`、VC 或 View。普通对象只访问独立的 `.application` 服务。调用 `modora.removeApplicationServices()` 后旧对象失效，重新安装不会恢复旧权限。
- 窗口服务由宿主在真实窗口入口使用 `let model = try modora.withServiceScope { OrderViewModel() }`。该同步闭包也允许访问独立的 `.scene` 和 `.session` 服务。来源在创建时确定，派生任务不继承窗口。会话重置或断连后需重新创建。SwiftUI 可在根视图使用 `.modoraInjection(modora)` 配合 `ModoraInjectedView { OrderCard() }`。UIKit 可在场景适配器的 `make` 闭包内创建页面。
- 普通对象的 `@Injected` 首次读取同步解析，仅适合始终可用的服务。缺少来源、服务不可用或失效时直接读取会触发前置条件失败。可能失效时使用 `@OptionalInjected`，读取失败返回 nil。需要诊断时调用 `try $orders.value()` 或 `try $preview.value()`。
- 同一属性的 `try await deferred.value` 并发读取共享一次加载。最后一个等待者取消时撤销请求。同步读取不会等待异步准备或接管正在执行的事务。
- 为避免构造页面时创建新服务，可先用 `try await modora.service(OrderReading.self)` 预热独立服务，再用 `try modora.withReadyInjection { CachedOrdersModel() }` 的形式构造**仅含同步属性**的模型。已注册但未预热的依赖会导致构造抛出 `InjectionError.notReady`，即使属性为可选。未注册的可选服务返回 `nil`。上例的模型含有 `@LazyInjected`，应使用 `withServiceScope`，允许在首次访问时加载。
- 注册时可用 `ServiceFactory.typed(ProfileStore.self, scope: .session, constructor: ProfileStore.init)` 声明构造依赖。`try modora.validateServiceGraph()` 检查声明的依赖是否缺失、成环或违反作用域。安装应用来源时也会校验。普通工厂闭包内的动态依赖在解析时检查。共享服务请通过构造参数或 `ServiceDependencies` 取依赖，工厂内部的属性包装器不会继承请求页面的来源。
- 模块、路由和 `make` 内创建的对象仍按构造事务准备同步依赖，失败时回滚。路由提交不担保后续新建对象的读取成功。页面退出后请释放自行保存的服务强引用。

### 会话切换、取消与旧代码迁移

| 场景 | 3.2.0 的行为和接入建议 |
| --- | --- |
| 切换账号 | `resetSession()` 立即使旧会话缓存对新模型不可见，资源随后按队列顺序清理。此时可选读取可能返回 nil。需要立即使用新服务时，在宿主等待 `await modora.waitUntilIdle()`，再通过新模型读取。 |
| 任务取消 | 取消后的清理代码仍可同步读取来源有效的已提交缓存。新建服务和异步加载需要有效任务。跨越取消或注销边界时用可选属性或抛错投影。 |
| 多窗口 | 在所属窗口的闭包中创建并返回新对象。不要用 `make` 转交已有实例。框架核对直接交付的引用根，无法证明任意值类型、嵌套字段或外部已创建对象的来源。已注册的应用共享服务仍可跨窗口使用。 |
| 手写注入 | 同一个同步事务内对同一引用对象重复交付只执行一次手写钩子。嵌套绑定发生错误时回滚，循环绑定会被拒绝。旧对象需补绑时请保留显式 `ServiceInjectable` 实现。 |
| 执行动作 | 在 `ActionRoute.requiredServices` 声明间接使用的必选依赖，或在路由方法中直接调用 `context.resolve` 供宏收集。动作中的临时对象采用普通对象的服务来源。未声明的窗口服务不能依赖隐式页面注入。网络和支付等外部写入仍需业务保证幂等。 |

应用服务来源由宿主安装和移除。已回滚的事务、已失效的模块或会话派生的普通任务不能撤销新的来源。不要将管理器的撤权操作交给 `Task.detached`，该任务不继承框架的任务局部身份。

页面在构建后、展示前完成服务准备。同步构建期间可组合依赖，依赖异步准备结果的操作请放在展示后执行。不要在模块的 `prepare()` 中等待延迟依赖，应将其声明为必选依赖。同步注入上下文只在构建阶段有效。

`ServiceFactory` 新增 `.page` 作用域，同一页与其模型共享，重复打开同一路由也重新创建。页面离开、构建回滚、卸载或会话重置时，框架清除页面绑定并执行 `context.onRelease`。模块不能直接注入页面级工厂。原有 `.application`、`.scene`、`.session`、`.module` 和 `.transient` 语义保留。业务自行持有的强引用仍需自行释放。已有项目如果穷举匹配 `ServiceScope` 或 `ModoraError`，请补充 `.page` 或 `.alreadyBound` 分支。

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

- 使用内置容器或现有 `ModuleNavigator` 均可。在路由工厂内直接创建页面及其模型。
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

`canOpen` 对操作路由、已失效的路由器、后台或暂停的窗口返回 `false`。它无法预测权限、工厂错误或宿主是否支持返回的 UI 类型。实际的打开与获取都会执行访问拦截。异步获取和操作的失败直接抛给调用方。请勿在模块 `prepare()` 中等待同一队列的请求。 注册冲突可查看 `configurationIssues`，执行失败请查看实际请求的错误。仅凭查询结果无法区分从未注册和已经卸载。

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

**SwiftUI** 的跨模块契约可以声明 `Output = AnyView`。在路由工厂内使用 `try context.view(OrderBadge())` 创建视图。请导入 `ModoraSwiftUI` 或 `Modora`。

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

可运行的三模块样例见 [契约](../Tests/RouteModules/Contracts.swift)、[调用方](../Tests/RouteModules/Caller.swift) 和 [实现](../Tests/RouteModules/Feature.swift)。

## 请求、导航结果和可选产品

已有的 `open`、`perform`、`resolve`、服务注入和注册声明继续有效。以下代码在主执行器执行，订单和地址类型由业务定义。超时单位为秒，示例配置均可省略。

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

- 页面只发起跳转可继续用 `router.open(route)`。需要主动取消时用 `router.submit(route)` 取得句柄，通过 `try await request.value()` 等待回执。只等一次可用 `try await router.openAndWait(route)`。审核和暂停恢复都会保留页面来源。宿主仍可用 `modora.submit` 和 `modora.openAndWait`。
- 令牌确认逻辑展示及已安装导航器的交付，不等待动画或业务结果。原生返回完成后调用 `modora.presentationDidDismiss(token)`，手势取消时跳过。旧令牌会被忽略。
- 同一句柄的所有等待者共享终态。提交前取消等待可能取消整个请求。目标页提交后，来源页的 `router.task` 自动取消仍会保留回执及回调订阅。窗口在后台时可能继续等待，可用 `timeout.navigationDeferral` 限时。页面被替换、超时或窗口断开仍可能使交付失败。
- 主动撤销请调用 `request.cancel()`。交付后显式取消会退订回调，页面仍在栈中。需要控制退订时请保存句柄。收到成功回执不会恢复旧页面的操作权限。
- 新增预算和容量默认均为 `nil`。`queueWait` 只计算普通排队，`navigationDeferral` 约束等待激活，`total` 从提交起算并覆盖事务，多个截止点取最早值。容量限制不阻止窗口生命周期、系统回调和资源清理。同步阻塞无法抢占。可在 `onRequestEvent` 按请求 ID 查看等待、构造、准备和回滚耗时，服务调用可能嵌套其中。
- `configurationIssues` 和 `validateOrThrow()` 读取当前目录已知问题，不创建业务对象。动态工厂和条件依赖在实际解析时继续校验。

```swift
struct PickAddress: ResultRoute {
    typealias Result = Address
}

let address = try await modora.openForResult(PickAddress())
```

按普通页面注册 `PickAddress`。目标页面使用本次展示的 `router.finish(PickAddress.self, returning: selectedAddress)` 或 `router.cancelResult()`，随后由宿主决定如何返回。业务结果脱离导航事务等待，单次交付。换页、卸载、重置和断开都会取消未完成的结果。请求总预算不限制用户选择时长。

### 页面回调

在路由契约中定义 `Callbacks`，沿用原有的 `@Route` 注册方式。单个通知或枚举事件可以直接用尾随闭包，多个独立通知使用结构体和 KeyPath。以下示例分别展示契约、调用方和目标页，调用与发送都在主执行器上完成。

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

发起方按需选择一种调用。页面内也可以用自己的 `router.open`。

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

各个目标页通过自己的页面路由器发送对应契约的通知。

```swift
router.emit(CityPicker.self, value: city)
router.emit(EditOrder.self, callback: \.onSaved, value: orderID)
router.emit(EditOrder.self, callback: \.onRefresh)
router.emit(TrackOrder.self, value: .paid(orderID))
```

- 使用普通同步闭包，返回 Void，接收零个或一个参数。多个相关字段可以组成结构体。跨模块时公开契约、回调成员及显式的 public 初始化方法。
- 导航请求成功结算后开始交付，无需等待 UI 动画结束。构建、拦截、回滚、窗口失效、同订阅递归发送或缺少回调时，`emit` 返回 false，不缓存事件。
- 无需保留请求句柄。交付前 `request.cancel()` 按原有规则取消待处理请求，成功后仅退订，不关闭页面或更改导航回执。换页、卸载、重置和断开都会结束订阅。返回历史页面时重新构建，不恢复旧订阅。
- 带订阅的请求不合并，拒绝重定向。登录场景请暂停并恢复原请求。一次性结果用 `openForResult`。动作和单独解析的组件没有页面订阅。历史记录会保存路由参数，请勿在参数中另存闭包。建议弱捕获持有者，回调启动的异步任务由业务管理。
- 每份 SwiftUI 预览都可在根视图独立持有测试管理器，将其传入预览视图，在 `withServiceScope` 内构造窗口模型。手动装配可用 `ModoraManager(types: [], services: [...])` 省去业务注册标记，构建仍包含宏插件。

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


### 外部链接

SPM 选择 `ModoraDeepLink`，Pod 使用 `Modora/DeepLink`。链接只负责构造请求。同一个 `OrderRequest` 仍由业务的 `@RouteProvider` 注册页面。已有的 `@Registered + DeepLinkMapping` 和显式映射白名单继续可用。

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

这两个地址生成相同的请求。宿主配置 URL Types 或 Associated Domains，将收到的 URL 交给对应窗口。Demo 支持 `modora-demo://notes/draft/Hello` 和 `modora-demo://notes/draft?title=Hello`。

- `myapp://app/order/detail?orderID=10086&source=message`
- `myapp://app/orders/10086?source=message`

简单请求可直接给非泛型路由结构体加 `@DeepLink("/orders/:id")`。复杂转换用上面的静态方法。两种写法任选一种，重叠路径会导致解析器初始化失败。宏只接受静态路径和字面量默认值。缺失字段可使用可选值或默认值，格式错误直接拒绝。支持整数、有限浮点数、Bool、UUID、String、原始值枚举及自定义 `DeepLinkDecodable`。

来源按 scheme、host、port 校验。为不同权限分别缓存解析器，用 `DeepLinkPolicy.includes` 筛选声明。路径与查询只解码一次，保留字面量 `+`，拒绝重名、路径穿越和超限输入。宏默认拒绝未知字段。原始文本可用 `route(forString:)` 检查非法百分号。`route(for:)` 只做转换，手动取出再提交会被当作应用内部请求。外部导航请始终用 `open(_:using:)`，不要记录原始 URL 或凭据。

### 异步路由拦截

只需 Router。按窗口安装，按数组顺序检查。下例的 `showLogin` 是宿主提供的登录界面，回调在主执行器执行。宿主持有管理器时，闭包应弱引用宿主。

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

- 审核在事务之前运行。等待不会占用窗口队列。拦截器只返回决策，不能递归提交导航。原有同步校验仍执行。`canOpen` 仅查询可达性。
- 普通页面支持 `.redirect(route)` 和暂停。重定向重新检查，拒绝重复类型和超出跳数预算的链。外部重定向默认拒绝，由 `RouteReviewOptions.permitsExternalRedirect` 逐跳授权。`openForResult` 可暂停，不能重定向。返回、子应用主页、`resolve` 和 `perform` 只接受允许或拒绝。
- 默认情况下，同窗口、同来源页面、同解析器、同条件的暂停请求只保留最新一项。凭证只能使用一次，恢复后从头审核。会话重置、断窗、相关模块卸载或替换策略会撤销等待。默认审核 15 秒，暂停 120 秒，可配置。原总截止时间不延长。业务异步任务须响应取消。
- `waitUntilIdle()` 等待正在审核的命令，跳过暂停项。需要最终结果时等待请求本身。`RouteReviewOptions.observe` 提供不含参数的审核事件，测试可用 `ModoraTesting.EventRecorder<RouteReviewEvent>`。
- 可选 `CoalescingRoute` 仅合并同窗口、同会话、执行前的内部普通页面请求。业务定义的 `coalescingKey` 应覆盖全部展示和授权字段。单个订阅者取消不影响其他订阅者。外部链接、页面路由器、交互结果和操作不合并。

### 多个请求共享登录

使用 Router 即可。沿用上面的 `Access`，将安装代码换成下面的写法。宿主提供主执行器上的 `signIn() async throws -> Bool`，负责展示界面、认证和更新会话。示例中的 `login` 为业务自定义条件。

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

- 同一管理器、会话、来源页面、解析器和条件下，重叠的暂停请求只执行一次处理。内部导航与外部链接分开。不同权限域应配置不同的条件或解析器。
- 返回 `true` 时，各请求重新执行完整审核。同一请求再次要求相同条件会收到 `RouteAccessError.denied`，避免循环登录。返回 `false` 时拒绝所有仍在等待的请求，抛错时分别传递原错误。
- 每个请求独立计时、取消和结算。最后一个等待者退出时框架请求取消宿主任务。宿主应响应取消、关闭界面，并在写入认证状态前核对会话。不要在处理闭包里向管理器发起导航，避免强引用宿主或管理器。
- 使用 `.submissionOrder` 按提交顺序放行，或使用 `.completionOrder` 按审核完成顺序放行。暂停项暂时让出位置。`.latestOnly` 继续替换旧的普通导航。未配置的条件仍交给 `onSuspend`。每条获准的路由独享事务，某个页面构建失败时仅回滚该次操作。
- 若审核开始后同来源登录已经成功，迟到的相同登录要求会触发复审。框架不缓存凭据。登录、实名验证等步骤分别注册条件，按拦截器顺序依次检查。同一请求不能再次发起已完成的步骤。
- 宿主的会话服务统一维护认证状态。仅在当前会话有效且认证成功时更新，某个弹窗取消不能让已登录用户退出。每个窗口的审核和条件处理独立计数，各自使用 `taskLimits.perWindow` 上限。替换策略会撤销等待请求，未退出的任务继续占用额度，额度耗尽时返回 `RequestFailure.capacity`。
- SwiftUI Demo 选择「共享登录示例」，UIKit Demo 选择「会员」，均使用两条独立路由和模拟登录。

#### 共享请求的恢复时机

`RouteReviewOptions.requirementRecovery` 在共享条件成功后生效，普通导航和手动凭证沿用既有行为。

| 策略 | 恢复时窗口未激活 |
|---|---|
| `.followNavigation`（默认） | 沿用原有导航策略。`.whenActive` 仅保留最后一条等待展示的导航。 |
| `.waitUntilActive` | 各请求独立等待窗口激活，随后校验来源并完整复审。受原始总截止时间和激活等待预算约束。 |
| `.cancel` | 以 `CancellationError` 结束请求。 |

未绑定窗口的普通 Swift 项目无需发送激活通知。断窗、会话重置、替换策略或卸载相关模块会撤销等待。条件成功后仍须审核通过才能展示。

#### 诊断与测试

通过 `options.observeRequirement` 观察分组创建、加入、退出和完成。`RequirementEvent` 携带随机分组 ID、成员数、耗时秒数和可选的失败分类，不含 URL、凭据、条件名或原始错误。单个请求的结果继续通过 `options.observe` 观察。

测试中可导入可选的 `ModoraTesting` 产品，用 `RequirementTestGate` 控制登录时机。先安装处理器再提交受保护的路由。下例沿用前面的 `Access` 和业务提供的受保护路由 `order`。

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

### 审核顺序与耗时

如果用户连续点开多个页面，可以为每个窗口选择普通导航的放行策略。下面的配置适用于只关心最后一次选择的页面。登录界面应由宿主展示，通过同一管理器再发起普通导航也会替换原请求。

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

| `order` | 行为 |
| --- | --- |
| `.completionOrder` | 默认按审核完成顺序回队。 |
| `.submissionOrder` | 并行审核，按提交顺序放行。等待登录或前台时让出位置，恢复后重新审核。队首取消或失败会唤醒下一项。 |
| `.latestOnly` | 新导航进入审核时，替换本窗口仍在审核或暂停的旧导航。被替换的请求抛出 `RequestFailure.replaced`。 |

策略仅用于安装拦截器后尚未进入事务的普通页面、子应用主页和返回请求。结果交互、`resolve` 和 `perform` 独立处理。已提交的页面不会回滚。等待放行计入队列预算，等待前台仍使用原有的单个等待位。

通过请求 ID 关联 `RouteReviewEvent.failure` 和 `onRequestEvent`。审核失败只报告类别，可区分拒绝、替换、取消、审核超时和暂停超时。`queueDuration` 只统计排队，`reviewDuration`、`suspensionDuration`、`activationDuration` 和 `executionDuration` 分别累计审核、暂停、激活或交付等待、命令执行时间。单位为秒。事务内部细分读取 `timings`，不要重复相加。

### 测试与预览

SPM 的测试 Target 选择 `ModoraTesting`，Pod 使用 `Modora/Testing`。它仅依赖 Core。替换工厂时另选 Service。可在 Preview 中用 `ModoraManager.testing()` 创建独立环境。用 `disable` 过滤声明，`NavigationRecorder` 记录令牌，`TestRecorder` 记录生命周期和事务，`TestClock` 可注入业务替身推进虚拟时间。测试环境不会修改全局发现快照。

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

默认 `Modora` 入口不包含上述两个产品。需要完整 UI 加链接时，CocoaPods 请显式写 `pod 'Modora', :subspecs => %w[SwiftUI UIKit DeepLink]`。测试辅助库只添加到测试 Target。

以下代码放在主执行器的异步抛错测试中。[完整示例](../ModoraTests/Composition/TestRecorderTests.swift)替换资料服务、打开路由并断言页面令牌。SwiftUI 预览见 [ServiceExample](../App/ServiceExample.swift)，使用独立管理器和本地工厂，应用无需依赖 Testing。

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

`waitForRequest` 先查历史，再等待新事件，不消耗已记录的请求。超时以秒计，抛出 `TestRecorder.WaitError.timedOut`。取消任务或停止尚在等待的记录器会抛出 `CancellationError`。并发请求请匹配具体身份。分阶段断言时先停止旧记录器，再创建新记录器。验证回收时应关闭页面，等待对应的完成信号，解除测试自身的强引用后检查弱引用。仅收到事件不能证明对象已经释放。

`openAndWait` 或 `NavigationRequest.value()` 返回的令牌对应 `destinationPresentationID`，不能当作请求 ID。合并请求可能共享展示身份，旧请求也可能晚于新请求结束。

同一管理器可以同时使用多个记录器，宿主回调保持独立。每个记录器先保存当前生命周期快照。请求进入终态时确定接收者，完成回调中新建的记录器不会收到旧请求。请求异步投递，断言请求时请等待对应事件。`stop()` 可重复调用并保留历史，停止或释放后不会收到排队中的事件。长期测试应及时释放记录器，避免历史持续增长。

### 构建检查

在框架源码目录运行以下命令，替换为实际参与编译的文件。多个 Target 请分别扫描，避免把同名声明混在一个命名空间。每个 Target 按模块名生成预期清单，合并后与同一构建测试宿主的 `ModoraTypeRegistry.snapshot.registrationNames` 逐行对比。请先检查 `snapshot.issues`，私有类型反射名称可能带编译器上下文。

```bash
Tools/modora validate Sources/*.swift
Tools/modora graph Sources/*.swift --output graph.json
Tools/modora manifest --module "$PRODUCT_MODULE_NAME" Sources/*.swift --output expected.txt
Tools/modora verify expected.txt actual.txt --baseline reviewed.txt --report identity.json
Tools/modora graph --module "$PRODUCT_MODULE_NAME" Sources/*.swift --report checks.json
```

按配置和架构保存独立审核的清单。用确认完整的构建生成基线，后续差异单独评审。省略 `--baseline` 可只做双向核对。可选 JSON 报告区分 failed、incomplete 与 passed。CI 应拒绝非零退出、缺失、未完成或不符合预期的报告。显式的本地构造签名和带类型的闭包可提供依赖边。动态工厂与无法确认的外部类型仍须运行时验证。仅检查部分服务目录时使用 `--partial --report checks.json`。必选注入失败仅提示类型与安全分类，需要处理原始错误时使用 `try $属性.value()`。

条件探针需要匹配目标的 SDK、架构、搜索路径与编译条件。动态类型、辅助函数和类型别名可能超出语法分析范围。离线二进制检查只验证每个架构的记录数量，不能单独证明身份一致。

### 多 Target 注入检查

[四 Target 示例](../Examples/Targets)分别编译 Contracts、Provider、Caller 和 App。在装有 Xcode 的机器上，从源码根目录离线运行下列脚本。脚本会对比完整产品和漏链 Provider 的产品。

```bash
bash Tests/TargetCatalog.sh
```

每个 Target 单独执行一次 `catalog`，没有注册项的接口库也应收集。传入实际编译的文件、`CONFIGURATION`、`SWIFT_TARGET`（编译器目标三元组）、SDK、搜索路径和编译条件。每个产品的每次构建使用独立空目录。最终链接完成后，确认注册快照无异常，将注册名逐行导出为 `actual.txt`，再执行一次 `audit`。最终报告应保存在输入目录之外。

```bash
Tools/modora catalog --module "$PRODUCT_MODULE_NAME" Sources/*.swift \
    --report "$CATALOG_DIR/$PRODUCT_MODULE_NAME.json"

Tools/modora audit "$CATALOG_DIR"/*.json --actual actual.txt \
    --complete --strict --report audit.json
```

[Xcode 示例脚本](../Examples/Targets/check.sh)需要各目标共享同一个绝对目录 `PRODUCT_CHECK_DIR`，按产品和本次构建隔离。每个 Target 执行以下阶段前，先将有序的 Swift 编译输入绝对路径写入 `$PRODUCT_CHECK_DIR/lists/$PRODUCT_MODULE_NAME.txt`，通过 `SWIFT_TARGET` 传入实际 Swift 目标三元组。保留 Xcode 的配置和编译条件。

```sh
export MODORA_CHECK_DIR="$PRODUCT_CHECK_DIR"
Examples/Targets/check.sh catalog
```

链接后使用同一产品导出的注册清单，在独立的集成步骤中执行下方命令。两步均以本地源码仓库根目录为工作目录。

```sh
MODORA_CHECK_DIR="$PRODUCT_CHECK_DIR" Examples/Targets/check.sh audit --actual "$MANIFEST" --complete
```

#### 从 2.6 升级

使用同一版工具重新生成各 Target 的目录。外层 JSON 版本仍为 1。图版本 3 为显式绑定的路由组记录归属，并单独标记未知服务提供者。旧目录仍可核对注册身份，但审计结果不完整。目录文件夹只存放本次检查的目录 JSON。

在自动发现的产品中，若 `@RouteProvider(Shop.self)` 的目标身份明确且没有注册，`--combined` 会报告归属缺失。省略参数和显式传入 `nil` 均表示独立路由。使用手动装配或过滤路由时，请选用 `--complete`，再读取实际管理器的 `configurationIssues`。无法确定的归属保留为待核实。注册成功也不能保证每个窗口都已启用该路由。

动态链接模板或无法推断的构造参数不再掩盖无关必选服务的缺失。未知提供者仍可能补齐缺失的契约。即使存在待核实项，已确认的错误仍返回 1。输入无效返回 2。仅有待核实项时，严格模式返回 3。

工具检查 `ServiceFactory.typed` 的显式构造参数，并沿瞬时工厂传播持有者寿命，检查可卸载模块归属。跨模块引用请写出契约所属模块。别名、动态工厂、条件注册和运行时映射仍需运行时测试。建议在集成宿主保留 `try manager.validateServiceGraph()`。

**仅当静态服务目录完整，所有路由与链接模板同时生效时**使用 `--combined`，它已包含 `--complete`。若有多个解析器或过滤策略，使用原有 `--complete`，潜在路由和链接冲突保留为待核实。注册清单无法证明解析器的选择策略。

Xcode 可复用每个模块的本地 UTF-8 清单，每行一个 Swift 文件绝对路径，顺序与实际编译输入一致。清单和目录 JSON 分开保存。缺少清单或文件数量不符会报错。路径仅在本机输出，不写入报告。

```sh
Tools/modora catalog --module "$PRODUCT_MODULE_NAME" "@$LISTS/$PRODUCT_MODULE_NAME.txt" \
    --report "$CATALOG_DIR/$PRODUCT_MODULE_NAME.json"
Tools/modora audit "$CATALOG_DIR"/*.json --actual actual.txt \
    --combined --strict --source-lists "$LISTS" --report audit.json
```

允许各 Target 使用不同编译条件。重复模块、混用配置、架构或平台会被拒绝。文件序号按输入顺序从 0 开始，行号和 UTF-8 列号从 1 开始。源码路径只在本地诊断中显示。单份目录成功只表示扫描完成，最终注册身份由汇总检查核对。

只有在静态服务目录和参与模块均齐全，且未限定的同名包装器确属 Modora 时，才使用 `--complete`。可确认缺失的必选服务会导致失败。可选和延迟使用点分别记录。无法确定的短名、动态注册和泛型必选服务保留为待核实。未声明完整目录时检查保持不完整，严格模式下不完整返回 3。使用点不会新增工厂依赖边。匹配成功也不能保证工厂执行成功或访问时作用域仍然有效，这些情况需要运行时测试。

### 注册检查与诊断

在框架源码目录运行，传入同一个目标实际编译的文件。工具使用当前 Xcode，不安装依赖，也不启动应用。由对应测试宿主确认 `snapshot.issues` 为空，再将 `ModoraTypeRegistry.snapshot.registrationNames` 每行一个写入 actual.txt。多个模块应按目标分别生成预期清单，合并后使用 `verify`。

```bash
Tools/modora doctor --module "$PRODUCT_MODULE_NAME" Sources/*.swift
Tools/modora doctor --strict --module "$PRODUCT_MODULE_NAME" Sources/*.swift \
  --actual actual.txt --report checks.json
Tools/modora verify --strict expected.txt actual.txt --report identity.json
```

未提供 `--actual` 时，doctor 会提示运行时注册尚未核对。严格模式下，局部目录、动态依赖未核实等不完整检查返回 3，成功返回 0。发布时只接受退出码为 0 且本次报告状态为 `passed` 的结果。原有命令默认退出行为不变。严格核对会拒绝指向同一文件的不同路径，无法证明两个独立文件的来源。请从同一次构建分别生成两份清单，用独立审核的 `--baseline` 发现两边同时遗漏的声明。

按实际一起启用的声明执行静态检查。若用运行时白名单隔离重叠的 DeepLink，请分别测试各策略。动态工厂仍需运行时测试。遇到宏加载错误，先核对 `xcode-select -p`、`xcrun swiftc --version` 和目标工程使用的 Xcode 是否一致。

Demo 仅在 Debug 记录诊断。先按窗口区分事件，再用请求 ID 关联审核与请求。若有 `operationID`，可关联 `onRequestEvent` 和 `onDiagnosticEvent`。创建事务前被拒绝的请求可能没有事务 ID。不要依赖回调到达顺序，也不要记录原始 URL、错误或业务参数。回收后将 `diagnosticSnapshot()` 与同一窗口的操作前基线比较，共享服务可能仍然存活。

## 场景状态与导航时机

每个窗口持有自己的 `ModoraManager`。SwiftUI 在 `WindowGroup` 的稳定根视图使用 `.modoraLifecycle(modora)`，UIKit 在每个 `SceneDelegate` 中持有一个 `ModoraSceneAdapter`。同一窗口只接入一套生命周期来源。

| `sceneConnectionState` | `sceneActivationState` | 默认 `.automatic` | `.whenActive` |
| --- | --- | --- | --- |
| `.unconnected` | `.unattached` | 可打开 | 可打开 |
| `.connected` | `.unattached` 或 `.foregroundInactive` | 可打开 | 等待激活 |
| `.connected` | `.foregroundActive` | 可打开 | 可打开 |
| `.connected` | `.background` | 忽略 | 等待激活 |
| `.disconnected` | `.unattached` | 忽略 | 忽略 |

普通 Swift 项目可以一直保持未连接。需要等到窗口活跃再展示的宿主可在创建管理器时选择策略，业务继续使用原有的 `open` 和 `goBack`。

```swift
let modora = ModoraManager(
    configuration: .init(navigation: .init(timing: .whenActive))
)
```

- `lifecycleSnapshot.connectionState` 和 `sceneState` 是队列已提交的状态。`canOpen` 表示当前能否尝试展示，退后台或断开时立即收紧。需要等待激活的请求可以直接调用 `open`，用 `canOpen` 提前过滤会丢掉请求。
- 等待期间只保留最后一个有效导航请求，恢复时重新校验。请使用轻量路由参数。重置、暂停、断开和窗口替换会取消等待。已连接时，后台仍可使用 `resolve` 和 `perform`。
- 自行桥接时，每次真实连接新建一个 `SceneContext` 并传入 `attachScene`，保存原值，在延迟回调中用 `isCurrentScene` 校验，销毁时调用 `disconnect(ifCurrent:)`。相同会话 ID 可对应多次连接。`connect` 保持按会话 ID 去重。

## 接入已有导航

`ModuleHostController` 和 `ModuleHostView` 都是可选容器。已有项目可以在每个窗口创建自己的 `ModuleNavigator`，由宿主决定如何展示页面。业务继续使用 `@BizModule`、`@SubApp`、`home`、`ModuleDestination` 和 `modora.open(...)`。应用与场景生命周期仍通过原有适配器接入。

导航协议随 Core 一起提供。下面的 SwiftUI 示例将展示结果写入窗口自己的状态，完整视图见 [SwiftUI Demo](../Examples/Shared/ModoraExampleApp.swift)。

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

在窗口根视图持有会话，使用 `@ObservedObject` 观察导航器。渲染当前页面时用 `current?.token` 作为视图标识，避免重复打开相同路由时复用旧状态。[UIKit Demo](../Examples/Native/NativeApp.swift) 直接操作现有 `UINavigationController`，仅替换自己负责的位置，卸载时恢复占位页。每个页面只交给一个展示端，避免两个容器同时挂载一个控制器。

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
| [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) | [ModoraPackageExample.xcodeproj](../Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraPackageExample` | [Examples/CocoaPods](../Examples/CocoaPods) |
| [传统 UIKit](../Examples/Native/NativeApp.swift) | [同一工程](../Examples/SwiftPM/ModoraPackageExample.xcodeproj) → `ModoraNativePackageExample` | [Examples/UIKit](../Examples/UIKit) |

- 两个接入示例使用独立路由，无需子应用，默认使用自定义导航。在 Scheme 的启动参数中加入 `--default-container` 可切换至内置容器。
- SwiftUI 示例展示 View 与 ViewModel 自动注入、页面挂载和实例数量。点击「卸载页面和服务」，再点击「通过路由打开」。
- UIKit 示例使用 `UIApplicationDelegate`、`SceneDelegate` 和 `UINavigationController`。点击导航栏的「卸载」和「打开」，观察页面的移除和重建。无需 SwiftUI。
- 使用 CocoaPods 示例时，先在表中对应目录运行 `pod install`，再打开该目录下的 `.xcworkspace`。
- 要查看多个子应用之间的路由、依赖与生命周期，可直接打开 [ModoraDemo.xcodeproj](../ModoraDemo.xcodeproj)，运行 `ModoraDemo`。

## 超时与诊断

每个窗口可单独配置时间预算与诊断回调。

```swift
import ModoraModule

// 示例值按业务需要调整。每个窗口可采用不同策略。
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

- **预算**。单位为秒。准备、进入校验和事务总预算默认均为 `nil`，需要防止等待第三方回调阻塞队列的项目应显式配置。事务预算 `timeout.operation` 从事务创建开始，不含排队时间。1.1 新增的 `timeout.total` 从请求提交开始计时。各模块准备和校验取阶段剩余时间与事务剩余时间的较小值。非正数或非有限值视为立即到期。系统事件另用 `timeout.systemEvent`，默认 25 秒。同步阻塞主执行器时无法抢占，外部副作用由业务补偿。
- **重试保护**。默认每模块 1 个、每窗口 32 个未退出的取消任务，最小值为 1。达到上限会拒绝新的相关工作，活动请求不会被强制销毁。模块准备失败可从 `initializationFailed` 的底层错误识别 `ModuleWorkError`。异步回调退出后自动恢复容量。请将有清理需求的任务设计为可取消。
- **跨窗口**。普通业务请求保留来源。来源回滚、卸载或会话失效会阻止尚未提交的关联工作。已提交的目标不会撤销。宿主确需独立发出同步命令时，可使用 `target.submitIndependently { target.open(route) }`。调用时仍需有效权限。系统通知接管按各窗口的独立身份结算。
- **诊断**。事务结束后可观察 `onDiagnosticEvent`，已切换代次的旧事务不会向新会话交付诊断。缓存直读和排队前的拒绝可能没有事务。快照提供模块依赖、窗口缓存条目数、页面和组件作用域数量、排队命令和待清理任务等待时间。快照只含值。请勿直接上报原始错误或路由参数。
- **配置兼容**。`navigation`、`diagnostics`、`timeout` 与原有平铺属性双向同步。关闭普通日志不会关闭显式安装的诊断回调。

## 接入注意事项与最佳实践

[业务接入模板](../Examples/Recipes/README.md)涵盖下单重试、回调退订、账号切换、窗口隔离、UIKit 改栈和 SwiftUI 资源管理。

### 异步导航在实际改栈前校验

登录 Hook 恢复执行时，用户可能已经退出账号或切换窗口。延迟执行的 pop 也可能误删新页面。异步鉴权优先使用路由拦截器。保留已有 Hook 时，发起操作时记录来源窗口与访问身份，恢复时先确认两者仍然有效，再紧挨着原生调用执行校验。过期操作直接丢弃。框架无法从一次延迟 pop 推断原本想关闭哪个页面。

```swift
guard modora.navigation.shouldPush(page, in: navigationController) else { return }
navigationController.pushViewController(page, animated: true)
modora.navigation.didChangeStack(in: navigationController)
```

单层返回使用 `shouldPop(in:)`，多层返回用 `shouldPop(to:in:)` 校验实际目标。需要审核时从 `modora.goBack()` 发起返回。第三方 Hook 直接调用原始实现可能绕过校验。事后核对可以撤销访问权限并清理资源，已经发出的网络请求、埋点及已展示的内容无法撤回。

### 静默改栈后由宿主统一通知

使用 `setViewControllers` 删除中间页时，栈顶可能没有变化。缺少通知时，已移除页面的模型、服务和闭包可能继续占用内存。建议宿主调用一次 `modora.attach(navigationController, synchronization: .hostEvents)`，在统一改栈出口完成实际变更后调用 `modora.navigation.didChangeStack(in: navigationController)`，包括直接替换控制器数组。只通知发生变化的栈，业务页面无需手动同步。

便捷模式只需一行 `attach`，框架在主循环即将休眠时核对栈，回到前台、场景激活和内存警告时也会补查。完全没有事件且主循环不再唤醒时，回收可能延迟。切换账号、支付完成等需要及时清理的流程应明确发送宿主事件。永久移除该管理器下的所有栈时调用 `await modora.detach()`。

### SwiftUI 编辑数据由访问模型持有

如果 SwiftUI 已开始拆除目标页，返回策略才收紧，恢复原访问时可能重新挂载视图。视图内的 `@State`、焦点和滚动位置可能重置。编辑页在路由声明中提前指定 `.requiresReview`，敏感页指定 `.protected`，从首次展示起使用受控返回，真正请求离开时再判断是否放行。

在路由工厂创建模型，通过 `@ObservedObject` 传给视图。组合 ModoraService 时，可用 `try context.resolve(DraftModel.self)` 获取标记为 `@Service(scope: .page)` 的模型。同一次保留访问复用模型，重建访问、重新打开和其他窗口各自创建模型。临时 UI 标记仍可使用 `@State`。需要跨退出或进程终止保存的草稿请另行持久化。参见 [SwiftUI 示例](../Examples/Shared/ModoraExampleApp.swift)。

## 多级导航

每个窗口创建自己的管理器。默认策略 `.rebuild` 只记返回请求。需要恢复编辑模型、页面服务或等待中的交互时，在创建管理器前选择保留策略。以下示例使用现有的历史容量作为上限。

```swift
var configuration = ModoraConfiguration()
configuration.navigation.retention = .retained(maximumDepth: configuration.navigation.maximumHistoryCount)
let modora = ModoraManager(configuration: configuration)
```

- 继续用 `open`、`openForResult` 和 `goBack()`。保存 `presentationID` 后可用 `popTo(id)` 精确返回，`popToRoot()` 返回最早的有效记录，`replace(route)` 仅替换栈顶。返回只审核最终目标。构建或授权失败保留原栈。达到保留上限时新压栈失败，避免静默丢弃未完成的结果。
- 覆盖期间回调暂停、结果等待，恢复后继续。替换、移除、重置和断窗会结束相应交互。业务闭包仍应避免强引用循环。
- 在用户操作发生时调用 `router.task { … }` 绑定异步工作。离开本次展示会取消任务，恢复后旧任务也无权向新一轮展示提交。框架绑定的回调中创建的普通子任务可继承来源。外部普通任务、第三方回调和 `Task.detached` 无法自动还原创建时的来源。网络和数据库操作仍由业务协作取消。
- 已有项目可使用下面的适配器，宿主根页必须能安全公开展示。编辑状态请保存在模型里，受保护视图移除后局部 `@State` 可能重建。
- 自定义宿主先隔离旧内容，在原生转场开始前保存 `navigationReceipt`，仅成功离栈时调用 `confirmNavigationDismissal(receipt, returningTo: id)`。取消手势不发回执。已离栈后审核失败会清空该窗口导航链并显示安全内容。不能预先隔离的宿主应禁用直接返回手势，通过 `goBack()` 先审核再展示。轻量模式仍支持 `presentationDidDismiss`。

### 接入已有导航

每个窗口持有自己的管理器。不同导航栈分别保存历史。根页面挂窗后、首次打开前完成绑定。绑定失败返回 `false`。现有单页宿主和自定义导航器仍然可用。

#### 跨子应用导航

每个窗口在创建管理器前设置以下选项，沿用原有栈适配器，并把配置传给管理器。开关默认关闭，保留旧工程的子应用进出顺序。独立路由提供者之间的保活无需此开关。

```swift
var configuration = ModoraConfiguration()
configuration.navigation.retention = .retained(
    maximumDepth: configuration.navigation.maximumHistoryCount
)
configuration.navigation.retainsSubApplications = true
```

- 在支持的栈内，`open(route)` 打开页面。普通订单页 A 通过系统 API 推入详情 X，再从 X 打开支付路由 B。返回 B 的上一层先显示 X，X 离开后 A 才恢复操作权限。只有可公开预览的页面才使用 `.standard`，内容保护和审核策略始终生效。
- `open(descriptor)` 请求正式切换首页。如果必须覆盖无法安全保留的原生历史，拒绝本次切换并保留原栈。单页宿主和自定义导航器沿用原行为。
- 每个窗口按子应用统计已提交的访问，包含隐藏的 Tab。首次访问进入，最后一次离开才退出。多个子应用可以同时为 active。`activeModuleID` 指向逻辑入口，不能证明页面可见。相机、音频等独占资源应随页面隐藏暂停。旧工程若依靠 `subAppWillExit()` 交出资源，请先核对再启用。
- 返回保活的子应用时重新校验进入权限。需要异步审核时通过 `goBack()` 发起，拒绝后保留历史供重试。隐藏栈已被强制修改且无法完成校验时，仅关闭该栈的受管区段。级联卸载当前路由组可能关闭整个受管区段并取消等待结果。
- UIKit 在每个实际改栈出口发送 `didChangeStack(in:)`，包括只删除中间页的 `setViewControllers`。SwiftUI 使用适配器的类型化路径绑定。业务页面无需手动同步。

#### 页面任务与资源启停

用户点击提交时就调用 `router.task`。请求完成前，用户可能离开订单页，又回到同一个控制器。仅检查弱引用或栈顶会漏掉这种情况。**等网络回调到达才创建任务**，可能让旧结果获得新一轮展示的权限。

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

等待网络时，页面离开可以取消请求。进入导航阶段后，UIKit 预展示会在提交前触发来源页的 `viewWillDisappear`。此时无条件取消等待任务可能撤销页面自己发起的跳转。让路由器处理转场和回执，用户主动点击取消时再显式撤销。

SwiftUI 自动化流程连续执行跳转、返回、卸载和重新打开时，应在宿主确实显示目标页后再模拟下一次点击。仅凭回执或路径清空无法判断原生转场已经结束。示例仅在验收模式下额外检查实际展示，普通按钮接入不需要额外观察器。

订单服务和路由为业务示意。无法启动时返回 `nil`。框架观察到页面离开后会取消受管任务，返回同一页也会拒绝旧来源的路由提交。普通子任务可能继承来源，但不自动继承取消。直接更新 UI 前仍需检查取消，长时间等待时避免强持有控制器。同一激活周期内的重复点击需单独处理。订单对账、幂等和跨页同步交给服务，取消页面任务无法撤销服务端已完成的订单。

保留草稿时可以暂停扫码。UIKit 在 `viewDidAppear` 启动、`viewWillDisappear` 暂停，手势取消后重新判断。SwiftUI 结合出现、消失和 `scenePhase`。同时关注所属窗口失活、弹窗未完全遮挡等情况，恢复前复核权限。启停应可重复调用，页面作用域结束时最终清理。等到 `subAppWillExit()` 才停相机，隐藏页可能仍在采集。只暂停本页播放器，共享音频和硬件由所属服务跨窗口协调。

##### 加载提示、取消与重试

运行 [UIKit](../Examples/Native/NativeApp.swift) 或 [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) 示例，添加启动参数 `--navigation-adapter`。每个欢迎页独享一个 [DemoRequest](../Examples/Shared/DemoRequest.swift)。请求延迟和采集状态均在本地模拟，无需网络或相机权限。

1. 点击“模拟请求后打开新页”。请求期间显示进度，两个提交按钮同时禁用。即使重复调用，也不会替换当前任务。成功后只提交一次跳转。
2. 点击“取消请求”后立即再试。取消时恢复交互且不提示失败，旧任务结束不会关闭新请求的进度提示。
3. 点击“模拟失败”。页面保留并显示失败提示，点击“重试”走正常请求流程。
4. 请求完成前离开再返回。页面离开时取消请求，清除进度与错误提示，旧请求不能再跳转。

加载提示覆盖模拟请求到提交路由这段时间，保留系统返回，不锁定窗口，也不等待转场结束。路由器拒绝启动时不进入加载状态。任务在执行闭包前就被取消时，独立的完成观察只清理对应任务。实际项目应分别处理请求失败和导航审核结果。

#### UIKit

优先使用宿主事件。在切换标签后对选中的导航栈再次调用绑定方法。适配器保留已有代理，直接操作真实控制器。历史容量同时限制多栈合计保留的页面数量。

```swift
let modora = ModoraManager()
let attached = modora.attach(navigationController, synchronization: .hostEvents)
```

在已有代理或协调器的统一改栈出口调用 `modora.navigation.didChangeStack(in: navigationController)`，包括直接替换控制器数组。业务页面继续使用 `modora.open(route)`。受保护页面需要在实际返回前检查 `modora.navigation.shouldPop(in: navigationController)` 或 `shouldPop(to:in:)`。拒绝原生返回时，改由 `modora.goBack()` 或 `popTo` 发起审核。事后通知无法否决已发生的操作。

也可以只调用 `modora.attach(navigationController)`。便捷模式在存在受管页面时利用主循环休眠前的机会核对实例身份，不交换方法，也不创建固定周期定时器。完全无事件且主循环不再唤醒时，资源回收延迟至下次有效核对。第三方异步操作的意图由宿主负责。永久移除本窗口所有栈时调用 `await modora.detach()`。

异步 push 在真正写入前检查 `modora.navigation.shouldPush(page, in: navigationController)`，完成后从宿主统一出口通知 `didChangeStack(in:)`。同一栈已撤销的候选实例在解绑后仍会被校验入口拒绝。框架无法推断延迟 pop 的原始意图或撤销第三方副作用。回到前台、场景激活和内存警告会触发合并核对，不能代替事前审核。场景断开只关闭所属绑定。

#### SwiftUI

在 iOS 16 或 macOS 13 及以上系统中，以状态对象持有适配器，或在宿主观察它。沿用上面的配置，给业务枚举增加一个专门的访问标识分支。示例中的首页和设置页由项目提供。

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

读写闭包使用同一份实时存储。让持有 `NavigationStack` 的视图用 `@StateObject` 或 `@ObservedObject` 观察适配器。在 `body` 中读取 `adapter.binding`，不要把它另存为长期属性。框架会在同一展示期间复用绑定，路径或激活凭据更新后拒绝旧绑定的写入。若 Coordinator 还会绕过绑定直接修改存储，在统一写入处调用 `adapter.observedChange()`。对于类型擦除的 `NavigationPath`，请使用独立类型化区段或受控返回，不能按元素数猜测身份。受保护页面请提供调用 `modora.goBack()` 的按钮。自定义手势也必须在离开区段前执行同一策略。 写入闭包应同步更新存储，适配器读回完整路径后才确认。吞写保留原访问并允许重试，外部覆盖暂停授权。

#### 区段生命周期

返回审核期间，当前绑定和宿主统一写入口仍可退回完整宿主前缀。

- 整段退回宿主时取消关联任务、回调和等待中的结果，释放页面作用域。下一次 `open` 可以沿用同一绑定，窗口服务继续有效。
- 永久移除适配器时调用 `close()`。UIKit 更换窗口前先执行 `await modora.detach()`。
- 独立 `resolve` 的页面仍归调用方管理，不要重复挂载。闭包避免强引用适配器和管理器。
- iOS Demo 添加启动参数 `--navigation-adapter` 即可运行。[UIKit](../Examples/Native/NativeApp.swift) 和 [SwiftUI](../Examples/Shared/ModoraExampleApp.swift) 接入示例也支持该参数。

### 返回策略与安全回退

内容保护和离开审核分别配置。UIKit 栈保留真实控制器，返回敏感目标前应使用受控返回。只有能够预先隔离内容的宿主才可以在原生返回后审核。

| 策略 | 被覆盖时 | 返回方式 |
| --- | --- | --- |
| `.standard` | 公开内容 | 自动 |
| `.protected` | 禁止预览 | 先审核 |
| `.requiresReview` | 公开内容 | 先审核 |
| `NavigationPolicy()` | 禁止预览 | 自动 |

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

示例中的 `canLeaveDraft()` 由宿主提供，两个路由都需要注册。模块首页可用 `navigationPolicyForModule` 指定策略。路由与宿主同时声明时逐项取更严格的约束，恢复同一访问时也不能降低原有保护。

- 安装返回检查后使用受控返回。按栈顶到目标之前的顺序逐项判断，目标本身不参与离开检查。检查可能在异步审核前和提交前重复执行，必须同步、无副作用。需要确认时先拒绝，在 UI 完成确认后重试。传入 `nil` 解除检查。长期闭包应弱引用宿主。
- 不要复用私密截图。原生生命周期回调产生的外部副作用无法撤回，敏感操作应在路由器授权有效时执行。
- 自定义导航只管理独立的栈段。转场前保存 `navigationPathSnapshot`，检查 `allowsNativeBack(to:protectingContent:)`，仅在能够预先隔离内容时传入 `true`。UIKit 在最终 didShow、SwiftUI 在原路径确实缩短时，用原快照调用 `confirmReturn(to:in:)`。取消、重复通知或未知目标不能猜测回退层数。即使路径相同也要更新回执。不能确保隔离时禁用直接返回，调用 `goBack()` 或 `popToRoot()`。
- 受控返回被拒绝时保留原页。系统已经离栈后若审核失败，清理本窗口导航链，再尝试一次已注册的安全路由。回退也需通过审核，不能重定向或等待登录。失败时保留安全占位。新导航或会话重置可使迟到的回退失效。
- 页面激活权限在离开时失效。框架可识别的回调能向普通子任务传递来源，外部任务仍需显式使用 `router.task`。取消不会撤销业务已完成的外部写入。用 `diagnosticSnapshot()` 的 `cancelledPageTaskCount`、`rejectedPageInputCount` 和 `isRecoveringNavigation` 排查异常。

### 分享与测试

多个入站链接对应同一路由时，出站显式指定一条路径。`linkParameters` 只返回允许分享的外部字段。[订单示例](../ModoraTests/Routing/LinkFlowTests.swift)将 `id` 映射为 `orderID`，省略空值并排除本地令牌。往返校验只比较公开参数。

显式遵循 `DeepLinkExportable`，用 `canonicalPath` 指定已注册模板，`linkParameters` 只列可公开的字符串字段。调用 `try resolver.url(for: route, origin: origin)` 时，多来源必须明确选择一个允许的来源。导出会复用入站解析并校验字段，请保持映射纯净。不要导出凭据、回调或本地状态。

用 `diagnosticSnapshot()` 检查保留页、订阅、结果、任务和待审核状态。ModoraTesting 提供 `CallbackRecorder` 记录事件，测试多个窗口时显式传入同一 `applicationContext` 可共享应用服务。

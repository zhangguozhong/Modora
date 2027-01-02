# Modora 3.2.0 内部结构

每个窗口创建一个 `ModoraManager`。同一个宿主应用的窗口可以共享 `ApplicationContext`，窗口的实例表、命令队列、导航历史和作用域索引分别创建。同一个窗口的模块、路由和服务使用同一份管理器状态。

## 编译依赖与导入

| Swift 模块 | 直接依赖的运行时模块 | 责任 |
|---|---|---|
| [ModoraRegistry](../ModoraRegistry) | 无 | 注册记录和类型发现 |
| [ModoraCore](../ModoraCore) | ModoraRegistry | 唯一的 `ModoraManager` 定义、共享契约、窗口和会话状态、调度与事务 |
| [ModoraPresentation](../ModoraPresentation) | ModoraCore | 子应用首页和参数路由共用的展示逻辑 |
| [ModoraModule](../ModoraModule) | ModoraCore、ModoraPresentation | 模块创建、生命周期、事件分发、实例回收，声明 `@BizModule`、`@SubApp` |
| [ModoraRouter](../ModoraRouter) | ModoraCore、ModoraPresentation | 目的地索引、类型校验、独立解析与操作，声明 `@RouteProvider`、`@Route` |
| [ModoraService](../ModoraService) | ModoraCore | 工厂、窗口缓存、共享租约与延迟解析，声明 `@Service` 和注入属性包装器 |
| [ModoraTesting](../ModoraTesting) | ModoraCore | 可选。隔离测试上下文与工厂替换，提供记录器和替身时钟 |
| [ModoraDeepLink](../ModoraDeepLink) | ModoraRouter | 可选。将允许的外部链接转换成窗口内的类型路由 |

无 UI 的调用方按需要组合 Module、Router 和 Service。功能模块通过 Core 的共享契约协作，不能直接依赖另一个功能模块。在 SwiftPM 中添加对应产品，在 CocoaPods 中选择 `Modora/Module`、`Modora/Router`、`Modora/Service` 子规格，源码都导入表中对应的 Swift 模块。仅依赖 `ModoraCore` 无法使用全部功能宏。升级时还需检查带模块前缀的类型引用和持久化的反射名。

SwiftPM 的 `ModoraUIKit` 和 `ModoraSwiftUI` 各自导出三个功能模块，`Modora` 再提供两个适配层。CocoaPods 将所选适配层编入 `Modora`，功能依赖仍分别编译。独立 Demo 由 [project.yml](../project.yml) 生成，直接将两个适配层编入 App，显式链接 ModoraDeepLink 演示外部入口。新增或移动框架文件后执行 `xcodegen generate` 并检查源码归属。

### 1.1 请求与交互边界

1. [调度器](../ModoraCore/Scheduling/CommandScheduler.swift) 按窗口管理容量，排队的可取消命令通过独立槽持有参数。取消时直接清空负载，累计空槽达到压缩条件时批量移除。生命周期和作用域释放不参与容量竞争。
2. [请求](../ModoraCore/Scheduling/ScheduledRequest.swift) 在提交时确定总截止点。普通排队、等待窗口激活、事务执行各有独立预算。恢复激活时沿用原总截止点。未设置预算的阶段无需创建超时任务。窗口重置时先使旧代次失效，再唤醒未完成的调用方。
3. [路由回执](../ModoraRouter/Requests/NavigationRequest.swift) 只在展示令牌有效且已向所配置的导航器交付后成功。等待任务取消时携带原激活标识，调度器对照请求来源和实际提交状态决定是否撤销。旧页任务因这一跳转被取消时，已提交的新页保留自己的回调与回执。显式取消句柄仍可退订。若进入回调切换到后台，等待恢复时再次检查令牌。已提交的展示不会因等待者超时而被撤销。原生返回按令牌确认，恢复历史页时发送回退事件。
4. 交互结果在事务外单独等待。页面通过当前路由器提交一次，页面失效时取消未决结果。宿主负责实际 UI 转场和交互取消判定。请求诊断按请求 ID 汇总，事务 ID 用来关联阶段事件，用户停留时间不计入导航耗时。

### 功能调用与业务注册

[注册记录](../ModoraCore/Registration/ModoraRegistration.swift)把业务类型和所属包的装配入口一起传给 Core。宏生成的锚点和手动传入的类型按注册身份合并。每个窗口各有一份 [CapabilityStore](../ModoraCore/Management/CapabilityStore.swift)。装配闭包接收当前管理器，不捕获窗口。静态链接时由入口直接引用协议实现，调用者只使用 `resolve`、启动预热或延迟注入也能保留所需代码。

- [ModuleInstaller](../ModoraModule/Registration/ModuleInstaller.swift) 负责模块声明与启动任务。[ModuleWindowState](../ModoraModule/Management/ModuleWindowState.swift) 按窗口延迟创建，独立保存校验失败回调、启动指标和回收计时器。模块生命周期与系统事件订阅协议属于 Module。
- [RouterInstaller](../ModoraRouter/Registration/RouterInstaller.swift) 由路由组或子应用内联目的地安装。索引按窗口构建，禁用所有者后不会把路由降级为独立入口。独立路由使用轻量类型适配已有的 `ModuleDescriptor.type`，不创建模块实例。
- [ServiceEngine](../ModoraService/Resolution/ServiceEngine.swift) 由服务工厂携带。延迟注入直接调用 Service 的解析器，即使依赖只来自模块的 `provides` 也能工作。
- Core 保留共享的类型身份、依赖图、窗口状态、事务协议和资源索引。`ApplicationModule`、`ApplicationEntry`、`ModuleDestination` 和 `ServiceFactory` 支持跨包声明。具体路由构造器、服务作用域和缓存策略分别属于 Router 和 Service。

### 事务与资源

[OperationTransaction](../ModoraCore/Transactions/OperationTransaction.swift) 按需创建[事务参与者](../ModoraCore/Transactions/TransactionParticipant.swift)。[ModuleTransaction](../ModoraModule/Coordination/ModuleTransaction.swift) 负责准备与实例补偿，[ServiceTransaction](../ModoraService/Transactions/ServiceTransaction.swift) 负责缓存增量。失败时先释放候选作用域，再清理模块，最后还原服务缓存。顺序与首次解析依赖的顺序无关，不能通过遍历字典决定。应用已经执行的外部操作由业务自行补偿。

[通用作用域](../ModoraCore/Resources/Scopes) 管理资源身份、依赖保护、租约与释放。如何将租约绑定到具体返回对象由 [Router](../ModoraRouter/Scopes) 决定。窗口重置和延迟到达的析构回调可能指向同一作用域，只有首次从索引移除时才执行清理。

## 修改功能时从哪里开始

| 需要修改的行为 | 入口 | 边界 |
|---|---|---|
| 自动注册和冲突诊断 | [RegistrationCatalog](../ModoraCore/Registration/RegistrationCatalog.swift)、[RouteCatalog](../ModoraRouter/Registration/RouteCatalog.swift) | 按类型身份索引。禁用和启用重建当前窗口的目录，不重新扫描镜像 |
| 模块初始化 | [OperationTransaction](../ModoraCore/Transactions/OperationTransaction.swift) | 同一窗口只允许一个事务准备和提交。服务字典保留值语义，回滚时恢复缓存映射 |
| 公开状态 | [ModoraManager](../ModoraCore/Management/ModoraManager.swift)、[ModuleStorage](../ModoraCore/Management/ModuleStorage.swift) | 保留管理器上的属性投影和同步通知。内部存储只记录创建顺序、清理动作和显式启动保护 |
| 命令与取消 | [CommandScheduler](../ModoraCore/Scheduling/CommandScheduler.swift)、[OperationCancellation](../ModoraCore/Transactions/OperationCancellation.swift) | 重置丢弃未执行的导航，等待结果的请求仍须结算一次。不要在队列回调内等待自己的队列空闲 |
| 路由与页面 | [RouteBuilder](../ModoraPresentation/Routing/RouteBuilder.swift)、[RouteCoordinator](../ModoraRouter/Execution/RouteCoordinator.swift)、[NavigationHistory](../ModoraCore/Navigation/NavigationHistory.swift) | 构建与发布分开。返回时重新验证路由，构建成功后才移除历史 |
| 注入 | [ServiceResolver](../ModoraCore/Contracts/Service/ServiceResolver.swift)、[DeferredServiceResolver](../ModoraService/Resolution/DeferredServiceResolver.swift) | 同步上下文随构建结束关闭。延迟请求校验原窗口代次、实例身份和页面有效性 |
| 依赖与回收 | [DependencyTracker](../ModoraCore/Dependencies/DependencyTracker.swift)、[ModuleReclaimer](../ModoraModule/Resources/ModuleReclaimer.swift) | 当前页临时依赖参与存活保护，独立组件由反向索引保护。自动回收后仍可重新激活 |
| 主动卸载 | [ModuleUnloadPlan](../ModoraCore/Resources/ModuleUnloadPlan.swift)、[ModuleUnloader](../ModoraCore/Resources/ModuleUnloader.swift) | 先只读计算，再在同一命令内执行。被拒绝的计划不得导致部分释放 |

## 四条路由路径

- `canOpen` 只检查当前窗口是否可导航以及是否有唯一页面目标。不会执行拦截器或创建服务。
- `open` 在准备完成且事务有效时发布页面。未使用服务的旧式页面仍按需创建上下文。
- `resolve` 保持泛型输出。每次访问使用独立作用域，不改动当前页面或历史。引用组件由对象关联持有租约，SwiftUI 包装视图的副本共享租约。
- `perform` 在业务操作前准备已知服务。取消或准备失败时不执行操作，已发生的外部副作用无法通过恢复服务缓存撤销。间接使用的服务可以通过 `requiredServices` 补充。

## UIKit 契约与业务协议

[UIViewContract 与 UIViewControllerContract](../ModoraUIKit/UIKitExports.swift) 在编译期分别限定视图和控制器类型。将业务协议放在跨模块契约包中，路由输出使用 `any 业务协议`。调用方可直接访问 UIKit API，具体实现类留在业务模块。纯 Swift 核心层和 SwiftUI 的 `AnyView` 不依赖这两个协议。

运行 `Examples/verify.sh` 生成本地接入产物后，执行 `bash Tests/UIKitContracts.sh` 检查两种包管理方式下的新契约可用、旧别名已移除且错误类型会被拒绝。跨模块运行示例见 [契约](../Tests/RouteModules/Contracts.swift) 和 [调用方](../Tests/RouteModules/Caller.swift)。

## 释放顺序与验证

组件析构可以发生在后台线程。[ScopeReleaseCoordinator](../ModoraCore/Resources/Scopes/ScopeReleaseCoordinator.swift) 只在锁内收集访问标识，主执行器收到批次后先从索引移除记录，再清理服务和绑定。若主动卸载或窗口重置先完成，后到的同一标识不再触发清理。宿主仍需解除自己的强引用，包括清理闭包对组件的捕获。

[作用域测试](../ModoraTests/Scopes/RouteIsolationTests.swift) 覆盖窗口替换、取消、根对象所有权、卸载计划和重复清理。[路由基准](../Tests/route-performance.sh)、[压力测试](../Tests/route-stress.sh) 和 [内存测试](../Tests/route-memory.sh) 可使用本地构建产物复测。

## 编译边界

SwiftPM 使用可执行宏插件，Pod 与独立 Demo 使用宿主动态库。三者递归读取同一份宏实现。动态库构建前后都校验相对路径及文件摘要，跨目录移动也会触发重编。宿主插件不进入应用安装包。新增宏实现时仍需按宏声明登记编译器入口，新增业务路由无需维护框架内的业务清单。

## 窗口连接、激活与导航

[SceneConnectionState](../ModoraCore/Lifecycle/SceneConnectionState.swift) 表达窗口归属，[SceneActivationState](../ModoraCore/Lifecycle/SceneActivationState.swift) 表达交互阶段。每次真实连接都创建新的上下文凭据。会话 ID 只用于业务标识和普通连接去重。管理器公开已提交的快照，同时同步记录宿主最近一次请求，异步准备期间也能立即撤销展示许可。

1. 普通 Swift 初始未连接，可独立打开页面。首次绑定保留现有页面。首次进入前台触发进入前台回调，活跃与失活之间切换不重复触发。重复阶段在入队前去重。
2. 退出活跃状态先通知失活。直接断开不伪造后台事件。旧窗口先释放独立作用域，再按依赖顺序销毁实例并清空历史。第一次激活预热标记随连接重置，登录恢复沿用现有阶段。
3. [SceneOrigin](../ModoraCore/Lifecycle/SceneOrigin.swift) 将回调来源绑定到命令批次，跨代次命令单独校验。普通子任务继承来源。脱离原任务的外部回调应保存页面路由器或连接凭据，手动验证归属。管理器无法从裸调用推断外部回调的窗口。
4. [NavigationTimingPolicy](../ModoraCore/Navigation/NavigationTimingPolicy.swift) 只约束页面展示。等待位由当前窗口独占，激活后优先通过调度器执行，保留重定向上限。来源令牌、目录和拦截器在执行时重新检查。进入回调使窗口退后台时，已经提交的页面保持逻辑状态，注入的导航器等恢复许可再交付。清空页面无需等待激活。
5. SwiftUI 根视图存储释放时按凭据断开，临时消失只改变可见性。UIKit 冷启动输入通过所属代理转发。进程级服务仍由 ApplicationContext 共享，窗口私有数据应使用窗口作用域。

## 进入前校验和正式通知

[校验协议与实现](../ModoraModule/Lifecycle/SubApplicationEntryValidating.swift) 在 Module 中定义。Presentation 经包内接口调用，不反向导入 Module。没有声明校验的入口不分配校验任务或计时器。

1. [展示协调](../ModoraPresentation/Coordination/ModoraManager+Navigation.swift) 在页面构建完成并准备新增依赖后进行校验。校验任务继承事务和实例凭据，复用准备阶段的等待环检查。不要在校验里等待同一窗口队列的结果。
2. [事务](../ModoraCore/Transactions/OperationTransaction.swift) 在卸载相关依赖、窗口失效或场景不再允许导航时取消校验。校验使用单调时钟，在任务返回时再次检查预算。计时器无法强制终止不响应取消的业务代码。[异步工作](../ModoraModule/Coordination/ModuleWork.swift) 先撤权，再发出取消信号并唤醒窗口。任务返回、定时器和主动取消只能恢复一次续体。候选页与依赖交由清理池保管，业务返回后按依赖顺序销毁。事务从准备进入可选校验，最终只允许提交或回滚一次。
3. 提交前失败只释放本次候选资源，不消耗返回历史。校验抛出的框架错误按原类型上报，其他拒绝统一为导航拒绝。业务自发的外部写入、已发送的请求和既有对象的内部修改需要业务补偿。
4. 正常切换按旧页 willExit、新页 willEnter、旧页 didExit、发布新页、新页 didEnter 的顺序同步执行。旧页令牌确保退出只通知一次。正式回调中的普通导航、卸载在当前命令结束后执行。重置和断窗立即更换代次，可能中断通知序列。页面作用域交接后再检查代次，避免清理回调触发登出后继续发布。
5. 参见[生命周期回归](../ModoraTests/Lifecycle/EntryValidationTests.swift)和[多窗口压力测试](../Tests/EntryStress.swift)。使用 `bash Tests/release-boundary.sh <静态构建目录> <轮数> <窗口数>` 验证失败和成功路径的弱引用、清理计数以及原页留存。

## 三种能力如何组合

- 注册阶段仅扫描类型。独立服务经 [ServiceCatalog](../ModoraCore/Registration/ServiceCatalog.swift) 建立索引，与模块提供的服务共享契约冲突检测。模块和路由保留原描述 API，路由组锚点仅提供类型标识。禁用所属模块不得将绑定路由降级为独立路由。
- [ServiceResolutionCoordinator](../ModoraCore/Dependencies/ServiceResolutionCoordinator.swift) 只在遇到模块服务时委托模块构造。工厂参数使用当前事务递归解析，检查缓存所有者、寿命和构造栈。构造返回后关闭参数中的解析入口。应用、场景和会话缓存不能保留可单独卸载的模块实例。无参闭包的外部捕获无法分析。
- 独立服务、手工绑定、路由和模块共用一次操作事务。依赖按拓扑顺序逐个完成准备、创建和状态同步。失败时恢复缓存映射、清理候选作用域并补偿已发布的创建通知。提交后发生的断开由后续命令接管。观察回调及外部业务副作用无法撤销。
- 独立路由与外部绑定使用作用域身份校验懒加载请求。自动回收、主动卸载都要检查当前页面、独立作用域和模块依赖图。仅遍历模块实例会漏掉没有业务模块的页面。
- [组合测试](../ModoraTests/Composition/CompositionTests.swift) 覆盖七种组合和失败分支。[服务基准](../Tests/service-performance.sh) 对比相同路由解析服务，并单独测量新版直接获取服务的开销。

## 事务边界和回收顺序

1. [路由目录](../ModoraRouter/Registration/RouteCatalog.swift)在注册时分开记录拦截器使用的描述、挂载来源和实例需求。独立路由保留旧描述 API，预热列表只包括真实模块。服务从工厂或模块取得，两者共用类型冲突检查。
2. 上游同步创建和状态后，下游才进入准备阶段。每次可能重入的创建回调后重查代次。页面新请求的模块属于第二批，失败后释放候选页、未发布实例和本次已发布的模块，保留旧页面。已经执行的业务回调只能通过销毁补偿。
3. 候选页面直接写入私有缓存。已提交页面的延迟解析先写事务增量，准备后检查窗口代次、页面身份和外部租约，再合并依赖与缓存。根对象别名保持弱引用。共享工厂只发布本次新取得的条目。
4. 无上下文操作由宏生成单参数构造入口。仅独立、无依赖、输出为 Void 的操作跳过页面分配。普通操作仍须校验父作用域及工厂栈，避免瞬时工厂消耗直接参数。
5. 展示提交与退出同步设置或清除独立路由标记。断窗、重置、主动卸载和内存回收先固定释放顺序，再批量维护创建索引。事件池继续负责延迟释放仍在执行回调的资源。

[边界回归](../ModoraTests/Composition/TransactionBoundaryTests.swift) · [事务压力测试](../Tests/TransactionStress.swift)

## 提交权限与窗口边界

- 调度器通过 `OperationOrigin` 区分事务回调与独立输入。相邻同目标的打开操作只在同一来源内合并。回滚撤销凭据，出队时跳过关联导航和启动请求，关联事件仍要结算。暂停、启用、卸载、销毁实例和业务触发的内存压力请求也跟随提交者。断开、重置和必要的资源清理独立执行。任务局部值不会自动传递给脱离原任务的工作。
- `ServiceResolution` 仅在所属窗口的准备阶段生效，跨窗口等待只在请求期间记录。结束时清空临时边和窗口引用，避免继承任务局部值的子任务永久受限。
- 延迟加载通过 `LazyServiceDemand` 记录每位调用者的取消状态和命令来源。事件结束时同步移除等待者。无有效消费者时取消准备任务，每次激活和提交前重新检查权限。业务异步工作仍须配合取消。
- 已提交的窗口租约在缓存命中时仍校验共享工厂实际使用的依赖身份。嵌套应用级工厂即使命中缓存，也把实际使用的依赖并入父级。此机制无法分析闭包私有捕获或工厂内部的数据变化。
- 批量释放先摘除反向索引再执行清理。标识完全一致才能走全量释放，部分释放按提供者分组。旧令牌、重复通知和回调发起的后续命令不会删除新组件。
- 启动计时使用单调时钟，准备、创建和同步事件三段不重叠。回滚恢复上一条成功记录，卸载同时清除总耗时和明细。

[事务与任务隔离测试](../ModoraTests/Composition/OperationIsolationTests.swift) · [缓存及组件所有权测试](../ModoraTests/Composition/CacheOwnershipTests.swift)

## 实例与会话的写入权限

1. 每个管理器独立维护会话代次。普通 Swift 宿主和 Scene 使用同一个调度流程。重置先切换代次，再用无写入权限的上下文执行旧会话清理。
2. 实例构造前分配凭据，递归注入和准备时切换为提供者自己的身份。凭据只引用轻量状态和弱管理器。注入失败、回滚、主动销毁、内存回收和动态卸载均撤销对应身份。销毁任务即使延迟到同类型实例重建后才运行，也不会获得新实例权限。
3. 业务回调产生的排队命令在出队时再次校验来源。需要返回值的请求始终完成结算，在执行和提交前分别校验。宿主诊断恢复只在激活回滚完成后解除事务来源，仍受当前会话约束。应用主动重置属于独立边界，不能随失败事务撤销。
4. 系统事件结算时恢复原提交者。合并通知时按窗口保存来源、代次与事件处理者，移交和完成分别验证。候选校验通过后才提交切换，旧页先交出资源，新页再收到进入意图。
5. 应用缓存清理先枚举活跃租约，再合并其已经展开的传递依赖键，最后统一清扫。构造闭包自行捕获的引用不参与依赖追踪。以键集合维护可达性，无需让父、子服务互相强持有。

[发布边界回归用例](../ModoraTests/Composition/ReleaseBoundaryTests.swift) · [会话及共享缓存压力测试](../Tests/ReleaseBoundaryStress.swift)

## 按需导入的回归检查

- 先在本地准备与编译器匹配的 SwiftSyntax 缓存和锁文件。运行 `python3 Tools/check-spm.py`，分别构建十一种外部客户端，核对最终链接清单。宿主与框架分属不同的 Swift package，客户端不能依赖框架内部的 `package` 接口。
- 运行 `python3 Tools/check-pods.py --isolated`，通过本地开发 Pod 验证多 target 工程和十一个独立工程。脚本校验链接列表、宏插件数量和编译参数，针对未选模块额外执行反向导入检查。
- 两种工具共用 [组合客户端](../Tests/Combination.swift)。Module 单选时仍可通过 `provides` 建立旧业务的实例依赖。Router 在操作失败后必须清理本次作用域、保留展示并允许重试。Service 按会话复用实例，退出后重新创建。组合使用时还会检查条件编译下的属性注入、跨入口返回和会话清理。
- 共享展示层的协议遵循通过模块和路由的协议继承关系参与链接。仅从 Core 动态查询协议不能保证静态归档中的实现被链接器保留。调整实现位置时，需在开启无用代码剔除的客户端中实际执行操作。
- 运行 `bash Tests/linkage.sh`，对开启和关闭全模块优化的静态归档分别编译最小客户端，检查未导入的功能 API 不可见，并开启无用代码剔除执行测试。预热和内联目的地用例直接传入类型，其余客户端通过宏注册。外部业务静态库中的匿名注册记录仍需按接入说明保留。
- `verify.sh` 同时运行 [Core 契约可见性检查](../Tests/core-contracts.sh)，验证只导入 Core 时共享类型可见，功能专属契约不可见。

## 兼容性与取消边界

- [超时与隔离回归](../ModoraTests/Lifecycle/TimeoutIsolationTests.swift) 通过可控续体分别检查逻辑完成与实际释放。普通 Task 继承凭据，迟到的写请求在其他窗口也会被拒绝。主动脱离任务上下文的外部代码需自行检查会话身份。
- [API 检查](../Tools/check-api.sh) 从本地 Git 读取上一发布版本。可用 `bash Tools/check-api.sh 1.5.0` 指定基线。在同一模拟器 SDK 上检查各模块的公开 Swift 声明，结合组合客户端覆盖转导出和宏调用。该检查不保证二进制 ABI 兼容。
- `python3 Tools/check-pods.py --isolated` 同时核对统一入口、组合 subspec 和直接引用实现 Pod 时的链接集合。

## 事务、来源及回收

- [事务执行入口](../ModoraCore/Transactions/TransactionExecutor.swift) 由展示、路由、直接服务及延迟服务共用。提交前验证来源、代次和总预算。业务参与者管理自己的补偿数据。终态只允许一次，退出时兜底回滚并移除监听器，再交付诊断。
- [命令调度](../ModoraCore/Scheduling/CommandScheduler.swift) 在排队和前台恢复时保留来源。目标开始准备后向来源事务、实例和会话登记弱取消回调。只要目标已提交就解除关联。多方共享的延迟服务以有效等待者集合决定是否继续，通知接管以各自窗口的身份结算。
- [任务池](../ModoraModule/Coordination/OperationTaskPool.swift) 对已发出取消、仍未返回的准备、进入校验及事件任务按窗口和模块登记。按照任务标识退出时归还容量。限制作用于后续请求，已并行启动的事件可能同时进入清理，数量可短时高于阈值。资源销毁仍遵守依赖顺序。
- [配置](../ModoraCore/Configuration/ModoraConfiguration.swift) 保留原初始化签名。总预算覆盖一次事务内的多个阶段，独立的缓存直读不会启动事务。计时器不能强行终止同步调用或脱离上下文的工作。
- [诊断](../ModoraCore/Diagnostics/DiagnosticEvent.swift) 以值快照列出已建模块与提供者的关系、窗口缓存及任务等待时间。模块名只用于显示。读取快照不会创建服务或延长实例寿命。
- [永久用例](../ModoraTests/Lifecycle/ReleaseIsolationTests.swift) 和 [重试压力测试](../Tests/IsolationStress.swift) 使用可控续体分别验证队列恢复、任务退出及容量恢复。发布前运行 [发布检查](Release.md)。

## 外部链接和命令审核

1. [链接宏](../ModoraMacros/Implementation/DeepLink/DeepLinkMacro.swift) 在编译时生成带类型的直接调用。函数标记不生成注册项，提供者或独立结构体各占一个注册项。静态工具可以检查跨文件的字面量模板冲突。手写映射、跨二进制组合和来源过滤后的最终冲突由解析器检查。
2. [解析器](../ModoraDeepLink/DeepLinkResolver.swift) 保留旧白名单语义。先检查来源和输入预算，再按固定路径索引或段数选择候选，最后对原始分隔符切分、解码、去重和类型转换。解析器标识随请求传递，不保存原始 URL。宿主按权限域复用解析器。
3. [命令调度器](../ModoraCore/Scheduling/CommandScheduler.swift) 在 start 之前调用可选的审核契约。队列、审核与激活等待复用同一个 ScheduledRequest。暂停和审核不持有事务，不预建页面。取消先移除队列或审核记录，再唤醒原始等待者。单调总截止时间不因恢复而变化。
4. [Router 审核器](../ModoraRouter/Interception/RoutePolicy.swift) 保留来源、窗口代次和涉及的模块标识。批准后回到窗口队列，再检查有效性。注销、策略更换和相关卸载撤销旧请求。恢复凭证只弱引用审核器。任务取消为协作式，不能强行停止已经脱离任务上下文的业务代码。
5. [永久回归](../ModoraTests/Routing/LinkFlowTests.swift) 覆盖旧接口共存、权限、超时和取消。[压力探针](../Tests/ReviewStress.swift) 轮换窗口，对撤销、重置、恢复后的载荷做弱引用检查。公开的审核事件仅包含请求标识、来源种类和状态。

## 并发审核与可观测性

- 调度器在首次提交分配窗口内序号。审核器只为尚未进入事务的普通展示排序。默认按审核完成顺序回队。按提交顺序时，取消、拒绝、暂停或放行队首都会推进后继，独立取值和操作仍可执行。仅最新模式不会撤销已进入事务的请求。
- 审核计时从进入审核开始，在转为暂停或回队时累加。恢复、重定向和前后台切换共享同一时钟。排队、审核、暂停、激活及交付等待、执行五段不重叠。错误类别不包含原始错误描述。
- CI 沿用两套 macOS 运行环境。在每套已安装的适用 Xcode 上用其自带编译器实际编译并运行链接及审核客户端。没有安装的编译器版本不纳入通过统计。独立 UIKit 测试宿主与 SwiftUI Demo 均通过系统 URL 接口验证冷启动与热启动。

## 可选的共享条件处理

[RequirementCoordinator](../ModoraRouter/Requirements/RequirementCoordinator.swift) 由每个路由审核器按需持有。业务通过 `RouteReviewOptions.coordinate(_:perform:)` 注册需要共享的条件，未配置时继续走原有单凭证路径。窗口内按条件、外部解析器身份和来源页面令牌分组。清理会话时原有请求全部撤销，旧任务即使忽略取消，也不能凭相同的分组键唤醒新请求。

组内只存放请求 ID 和任务。等待期间不创建导航事务，也不占用命令队列。单项取消、超时和卸载都从原结算回调移除对应 ID。最后一项退出时先解除分组，再发出协作取消。宿主不能依赖任务被强行终止，必须验证会话归属后再更新权限。处理任务数使用窗口配置作为独立上限。

正常完成时先移除分组，再按提交顺序逐项检查期限并唤醒。成功意味着可以再次审核，只有审核通过的请求才能进入事务。重复条件在同一次请求内拒绝。已有 latestOnly 策略仍优先处理过时的普通导航。共享条件不会改变 resolve 和 perform 的返回类型或允许它们暂停。

[共享条件测试](../ModoraTests/Routing/SharedRequirementTests.swift) 覆盖独立取消、重试、授权复核、窗口隔离、来源隔离和迟到结果。[压力探针](../Tests/ReviewStress.swift) 按批次检查任务次数、每个请求的终态和载荷释放。

### 窗口与审核策略的生命周期

- [窗口状态](../ModoraRouter/Interception/WindowRoutingState.swift) 随管理器存在，普通导航合并池、审核额度和共享任务额度相互独立。旧任务只保留额度对象，退出时归还。替换策略不会复用旧的等待成员或重置额度。
- [决策处理](../ModoraRouter/Interception/ReviewDecision.swift) 在同源共享任务成功时接收本轮审核的条件变化标记。标记仅作用于尚在执行的检查，下一轮清空，无需保存长期账户信息。旧结果再次要求该条件时重新检查，重复要求已完成条件时优先返回拒绝。
- [恢复逻辑](../ModoraRouter/Requirements/RequirementRecovery.swift) 在处理成功和回队消费时分别检查窗口。可选的独立等待使用原请求记录激活耗时和预算，不占用普通导航等待位。Core 在窗口激活后通知审核器，Router 负责复审、顺序与错误交付。窗口从未绑定场景时沿用普通 Swift 调用方式。
- [排序逻辑](../ModoraRouter/Interception/ReviewScheduling.swift) 排除暂停和等待激活的请求。进入事务前仍经过原有调度器，事务失败只回滚该命令创建的资源。共享处理不持有跨请求事务。
- [测试工具](../ModoraTesting/RequirementTestGate.swift) 通过可取消的等待和启动通知控制时序，独立于 Router。共享诊断事件使用分组 ID，路由事件使用请求 ID，二者都不携带原始业务参数。

## 服务来源与事务边界

[ServiceAccessContext](../ModoraService/Injection/ServiceAccessContext.swift) 保存来源、代次和弱管理器。[窗口入口](../ModoraService/Injection/ServiceAccess.swift) 共用同步上下文恢复和失败撤销。只读入口还要求窗口空闲，拒绝延迟属性，核对缓存工厂身份和可选缺失快照。应用来源由宿主独立安装。

[手写协议](../ModoraCore/Contracts/Service/ServiceInjectable.swift) 没有默认实现。每个显式绑定的实例自行调用包装器的绑定方法，失败向外传播。临时对象成功初始化不会授予预建对象任何权限。作用域有效与属性可读是两项独立条件。

[外部构造事务](../ModoraService/Resolution/ModoraManager+Service.swift) 在同步钩子结束后统一启用租约保护。异步准备成功并提交前禁止读取，重置会话时以代次立即撤销权限。共享服务工厂屏蔽窗口上下文，内部延迟属性不能使用外层窗口，也不能向外层写入缓存未就绪的错误。

- [服务来源](../ModoraService/Injection/ServiceAccess.swift) 在主执行器上区分显式安装的应用根和同步窗口入口。凭据弱持有管理器。应用根按安装身份撤销，窗口凭据另检查会话代次。窗口来源随同步闭包退出恢复。
- 普通对象先读已提交缓存。若须同步创建，使用独立事务。提交前检查取消、授权和预算。异步访问走已有服务队列，多个等待者共享请求。构造工厂应通过解析器显式请求依赖，避免隐式跨作用域读取。
- [依赖图](../ModoraService/Dependencies/ServiceGraph.swift) 只检查类型化工厂声明的边。动态解析仍执行运行期校验。框架不遍历对象树，不预测未来访问。
- [构造事务](../ModoraCore/Contracts/Service/InjectionContext.swift) 让原有模块、路由、页面和 make 在构造时直接准备属性，保留原有回滚与租约。失败时销毁临时依赖。缓存子模型不得反向持有页面租约。显式绑定预建对象需要手写协议实现。

### 事务、所有权与失败路径

1. 会话切换先更新管理器代次。窗口的服务容器和事务快照均携带创建时的代次。清空旧会话实例后再更新缓存代次。新凭据无法在清理期间命中旧缓存。
2. 同步读取先检查来源和已提交缓存。创建新服务前检查任务取消，提交前再次验证操作、预算、授权与取消状态。应用根的移除入口会拒绝失效的回调来源。
3. 构造事务以弱引用记录已经完成手写钩子的对象，并单独记录正在执行的引用路径。错误沿调用栈直接传播，释放阶段执行补偿。手写协议和包装器同时使用时，只允许同一注入上下文的重复绑定。
4. 窗口根仅关联弱管理器、代次及必要的租约身份。独立页面的延迟服务交付前核对根对象身份，拒绝协议别名指回根对象。业务不得把外部旧对象混在新构造闭包中返回，框架不检查任意对象树。
5. 动作依赖在执行前准备。执行期间不建立页面的同步绑定上下文，从而避免可选字段的初始化错误在副作用执行后才传递给路由。动作主动抛出的错误和外部副作用仍按业务契约处理。

## 页面回调

`CallbackRoute.Callbacks` 是业务契约。单闭包、枚举及具名成员共用一份 `RouteSubscription`。普通请求保持原路径，携带订阅时由调度器透传来源，禁止合并及审核重定向。返回历史只记录业务路由，不复制订阅。

页面发布时交互对象移交窗口。导航结算成功后才进入 active。交付失败按对象身份摘除，页面正式退出前先关闭，之后才允许业务清理重入。回调执行期间只保留栈上的局部引用。读取 KeyPath 后再验证订阅、代次与当前页面，避免计算属性同步注销后仍调用旧闭包。发起方被正常替换不影响目标页的订阅。普通 Swift 无场景连接时，资源由页面切换、重置和容器释放管理。

## 保留页与权限边界

窗口只有一份导航历史。每条记录保存请求和访问令牌，启用保留时可附加展示对象、资源作用域、交互及接收方令牌。页面恢复沿用访问令牌，重新生成激活凭据。调度器按来源、窗口代次和实际目标复验，不能把失效的目标替换为新的栈顶。业务任务只通过框架回调继承或显式绑定取得激活凭据。

普通返回在提交点消费历史。原生已经离栈的返回另有一次性回执，在审核期间隔离内容并禁止同窗竞争跳转。失败时关闭该窗口的导航链。移除历史时先解除所有权，再逆序取消交互和释放作用域。级联卸载按实际提供者、路由组和接收方裁剪，其他窗口独立运行。

本地运行 `bash Tests/Navigation/check.sh` 前设置已启动的 iPhone 模拟器 `SIMULATOR_ID`，另设 `IPAD_SIMULATOR_ID` 可同时验证两个 UIWindowScene。该脚本使用本机 SDK，安装临时测试应用并在退出时卸载。

## 2.3 返回与激活边界

Core 为每次访问记录值策略。访问标识用于定位历史，激活回执用于证明本次展示，窗口代次用于隔离会话。三者不能互换。历史只维护一份，轻量记录不会为离开校验额外持有页面。Presentation 在构造和恢复两条路径上复核离开集合，Module 单独使用时也执行同步判断。

原生回退已发生时，先封闭旧展示，再撤销旧请求与任务。等待审核期间不签发回执。审核失败后先清理本窗口受管链，Router 再按用户意图序号尝试一次独立安全入口。旧回执、旧激活和已撤销请求都不能重新发布。UIKit 和 SwiftUI 只同步受管区段，既有宿主可以自行持有代理与路径。

框架回调传递激活来源，只有持有句柄的页面任务才会被主动取消。重置在排队清理前先撤销激活，避免取消处理器或忽略取消的旧任务影响下一轮会话。

### 导航适配与所有权

由宿主保留 UIKit 控制器或 SwiftUI 路径，适配器接收同一窗口的 NavigationSession 交付。会话用绑定标识隔离旧宿主，页面回执只对一次激活有效。适配器仅保留当前 UI 映射，不建立第二份业务历史。UIKit 直接使用真实控制器，SwiftUI 以类型化路径读回确认。受保护目标在改变物理栈之前审核。

普通返回使用严格后缀缩短。整段离栈先使旧审核、待交付请求和回退过期，再串行执行一次清理。关闭操作不可随候选事务回滚。正常全退保留连接，永久关闭拒绝不可见的新导航，临时脱离仅拆展示。任意外部插入导致受管区段不连续时停止自动映射，仅拆除自有位置。适配器与宿主代码互相调用时，优先处理关闭，旧绑定不能重新挂载。

### 导航事务的确认与撤销

候选页面先由当前窗口的待确认记录持有。转场结束或路径同步写入后，重新检查管理器代次、激活、历史和绑定。检查允许宿主重入，提交前必须再次验证。请求与宿主共用单次终态。迟到的完成只能撤销自己的候选，不能回写其他栈。等待期间仅放行独立服务解析和资源清理。

覆盖、切换标签页或退入后台只撤销使用权限。确认退出时，才按原栈释放回调、任务和作用域。宿主改栈事件优先，便捷模式仅在主循环休眠前比较实例身份。框架不接管外部异步调度，延迟操作由宿主验证业务意图。

## 2.4 构建验证

`Tools/modora doctor` 在构建端复用 SwiftSyntax 图检查和注册清单核对。业务模块、路由和服务之间没有新增依赖。静态检查不能证明动态工厂执行结果，外部客户端的 Release 验证仍需执行真实请求并获取注册身份。

- 日常运行 `bash verify.sh` 和 `bash verify-ios.sh`。合并前使用 `MODORA_RELEASE_CHECKS=core bash verify-ios.sh` 补充核心导航专项。
- 发布前运行 `MODORA_RELEASE_CHECKS=1 bash verify-ios.sh`。可用 `SIMULATOR_ID`、`IPAD_SIMULATOR_ID` 指定已安装的模拟器。双窗口需要能激活第二场景的 iPad，缺失时本轮不能判为通过。示例工程已有依赖缓存和锁文件时可设 `MODORA_OFFLINE=1`。
- 全量模式串行运行原生导航、双窗口、SwiftPM 和 Pod 示例及外部 UIKit 契约检查。工作流在版本标签和手动触发时选择全量模式，备用注册路径不重复跑导航。

## 2.5 使用点与测试观察

构建工具复用同一棵已过滤条件分支的语法树。每个 Target 独立收集使用点和注册身份，最终产品只合并声明事实。使用点不参与工厂创建顺序、作用域推导或事务调度。多 Target 检查保留原来的单 Target 命令。

管理器弱引用包内观察入口。可选的 ModoraTesting 持有每个管理器独立的弱订阅集合。请求首次进入终态时选择接收者，在主执行器投递前再次核对会话代次和订阅状态。生命周期和事务只复制值。没有观察者时不建立集合，也不启用额外的事件投递。

## 2.6 产品检查与非活动导航栈

构建工具按模块导出限定契约、作用域、显式构造边、注册来源和位置。汇总先核对实际产物，再按服务及有效寿命遍历。动态段保留通配语义，固定段只保留规范化摘要。摘要用于比较，不提供保密保证。工具和运行时通过同一组[四目标夹具](../Tests/Fixtures/Product)验证，两者不共享运行时容器。

[非活动栈存储](../ModoraCore/Navigation/InactiveNavigationStore.swift)归窗口独占。裁剪先验证原生页面的身份和顺序，再一次移交需释放的记录。管理器保留重入保护、激活切换和资源结束顺序。卸载先从存储移除所有命中的栈，再执行可能重入的业务回调。

测试记录器的等待者只存在于可选 Testing 产品。等待者在主执行器登记，结束时先删除等待记录再恢复续体。测试不会占用宿主回调，也不会向已停止的记录器补发旧事件。

## 2.7 产品目录与路由校验

构建端将路由组与子应用之间的显式绑定单独记录，每组只检查一次。计算路径及未知构造参数仍然需要核实，只有可能额外提供服务的未知声明才会限制缺失判断。单目标检查、产品汇总与运行时共用[作用域测试场景](../Tests/ScopeParity.py)，不增加运行时依赖。

路由目录的每条记录同时保存首个声明和冲突标记。重复注册后保留原始来源用于卸载，重新建表后才恢复唯一入口。拦截、重定向和执行分别检查当前目标能否接受本次操作，异步等待后不复用旧结论。

## 3.0 目录与状态归属

- Core 的 Contracts 按 Module、Router、Service 存放跨产品契约。Scheduling 只管理排队、取消、激活等待和执行时机。Transactions 负责提交、回滚与参与者。Configuration 直接持有各组配置。
- 同一窗口只保留一份宿主和活动历史。安装、切换与解绑在管理器同文件中维护私有写权限。Navigation 中的返回审核、非活动栈和页面保活逻辑共享这份状态。先摘除所有权，再由 PresentationEntry 逆序取消交互和释放作用域。
- Router 按请求、审核、执行和作用域分工。Service 将依赖图、解析、存储与事务分开。同步包装器内嵌绑定值，在执行工厂前结束对状态的独占修改。异步服务继续持有独立的等待和取消逻辑。
- UIKit 绑定在提交前核对会话和栈身份。宿主事件与自动观察共用转场和核对逻辑。已切换到后台的栈保留访问对象，不保留活动权限。恢复时按本次策略更新观察器。

## 跨入口展示与生命周期

- `ModoraPresentation` 在构建与提交之间确定唯一的保留决策。独立路由组可跨组保留，涉及子应用时需显式启用 `navigation.retainsSubApplications` 并绑定支持栈确认的适配器。打开首页、替换与普通压栈分别处理。
- `ModoraCore` 每窗口记录子应用已提交的访问数，资源作用域释放时归还一次。前台、历史与隐藏栈移交同一份访问，切换标签不重复登记。悬挂结果绑定接收访问，退出时先取消再释放。窗口重置不会清空其他窗口的访问。
- 当前逻辑入口、实例存活与实际可见是三个独立条件。原生页面覆盖期间，底层路由器没有操作权限。通过管理器发起的新请求携带绑定身份和原生栈快照，不能与另一来源的请求合并。回退复用页面前仍需执行目标子应用的进入校验。
- UIKit 根据控制器实例核对物理栈。宿主在实际改栈出口发送事件，普通页面无需手工核对。SwiftUI 保留受管访问之间的原生路径项，候选展示失败时仅撤销自己的写入。外部已经提交的副作用无法由框架逆转。
- 运行 `bash Tests/Navigation/check.sh --mixed` 可单独执行混合导航回归。使用已启动模拟器的 `SIMULATOR_ID`，多窗口测试另设 `IPAD_SIMULATOR_ID` 并执行完整脚本。

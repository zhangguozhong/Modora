# Modora 0.7.0 内部结构

每个窗口创建一个 `ModoraManager`。同一个宿主应用的窗口可以共享 `ApplicationContext`，窗口的实例表、命令队列、导航历史和作用域索引分别创建。无界面的 Swift 工程可直接使用 `ModoraCore`。

## 修改功能时从哪里开始

| 需要修改的行为 | 入口 | 边界 |
|---|---|---|
| 自动注册和冲突诊断 | [RegistrationCatalog](../ModoraCore/Registration/RegistrationCatalog.swift)、[RouteCatalog](../ModoraCore/Routing/RouteCatalog.swift) | 按类型身份索引。禁用和启用重建当前窗口的目录，不重新扫描镜像 |
| 模块初始化 | [OperationTransaction](../ModoraCore/Infrastructure/Transactions/OperationTransaction.swift) | 同一窗口只允许一个事务准备和提交。服务字典保留值语义，回滚时恢复缓存映射 |
| 公开状态 | [ModoraManager](../ModoraCore/Management/ModoraManager.swift)、[ModuleStorage](../ModoraCore/Management/ModuleStorage.swift) | 保留管理器上的属性投影和同步通知。内部存储只记录创建顺序、清理动作和显式启动保护 |
| 命令与取消 | [CommandScheduler](../ModoraCore/Infrastructure/Scheduling/CommandScheduler.swift)、[OperationCancellation](../ModoraCore/Infrastructure/Transactions/OperationCancellation.swift) | 重置丢弃未执行的导航，等待结果的请求仍须结算一次。不要在队列回调内等待自己的队列空闲 |
| 路由与页面 | [RouteBuilder](../ModoraCore/Routing/RouteBuilder.swift)、[RouteCoordinator](../ModoraCore/Coordination/RouteCoordinator.swift)、[NavigationHistory](../ModoraCore/Navigation/NavigationHistory.swift) | 构建与发布分开。返回时重新验证路由，构建成功后才移除历史 |
| 注入 | [ServiceResolver](../ModoraCore/Services/ServiceResolver.swift)、[DeferredServiceResolver](../ModoraCore/Services/DeferredServiceResolver.swift) | 同步上下文随构建结束关闭。延迟请求校验原窗口代次、实例身份和页面有效性 |
| 依赖与回收 | [DependencyTracker](../ModoraCore/Dependencies/DependencyTracker.swift)、[ModuleReclaimer](../ModoraCore/Resources/ModuleReclaimer.swift) | 当前页临时依赖参与存活保护，独立组件由反向索引保护。自动回收后仍可重新激活 |
| 主动卸载 | [ModuleUnloadPlan](../ModoraCore/Resources/ModuleUnloadPlan.swift)、[ModuleUnloader](../ModoraCore/Coordination/ModuleUnloader.swift) | 先只读计算，再在同一命令内执行。被拒绝的计划不得导致部分释放 |

## 四条路由路径

- `canOpen` 只检查当前窗口是否可导航以及是否有唯一页面目标。不会执行拦截器或创建服务。
- `open` 在准备完成且事务有效时发布页面。未使用服务的旧式页面仍按需创建上下文。
- `resolve` 保持泛型输出。每次访问使用独立作用域，不改动当前页面或历史。引用组件由对象关联持有租约，SwiftUI 包装视图的副本共享租约。
- `perform` 在业务操作前准备已知服务。取消或准备失败时不执行操作，已发生的外部副作用无法通过恢复服务缓存撤销。间接使用的服务可以通过 `requiredServices` 补充。

## UIKit 契约与业务协议

[UIViewContract 与 UIViewControllerContract](../ModoraUIKit/UIKitExports.swift) 在编译期分别限定视图和控制器类型。将业务协议放在跨模块契约包中，路由输出使用 `any 业务协议`。调用方可直接访问 UIKit API，具体实现类留在业务模块。纯 Swift 核心层和 SwiftUI 的 `AnyView` 不依赖这两个协议。

运行 `Examples/verify.sh` 生成本地接入产物后，执行 `bash Tests/UIKitContracts.sh` 检查两种包管理方式下的新契约可用、旧别名已移除且错误类型会被拒绝。跨模块运行示例见 [契约](../Tests/RouteModules/Contracts.swift) 和 [调用方](../Tests/RouteModules/Caller.swift)。

## 释放顺序与验证

组件析构可以发生在后台线程。[RouteReleaseCoordinator](../ModoraCore/Scopes/RouteReleaseCoordinator.swift) 只在锁内收集访问标识，主执行器收到批次后先从索引移除记录，再清理服务和绑定。若主动卸载或窗口重置先完成，后到的同一标识不再触发清理。宿主仍需解除自己的强引用，包括清理闭包对组件的捕获。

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

## 三种能力如何组合

- 注册阶段仅扫描类型。独立服务经 [ServiceCatalog](../ModoraCore/Services/Registration/ServiceCatalog.swift) 建立索引，与模块提供的服务共享契约冲突检测。模块和路由保留原描述 API，路由组锚点仅提供类型标识。禁用所属模块不得将绑定路由降级为独立路由。
- [ServiceResolutionCoordinator](../ModoraCore/Coordination/ServiceResolutionCoordinator.swift) 只在遇到模块服务时委托模块构造。工厂参数使用当前事务递归解析，检查缓存所有者、寿命和构造栈。构造返回后关闭参数中的解析入口。应用、场景和会话缓存不能保留可单独卸载的模块实例。无参闭包的外部捕获无法分析。
- 独立服务、手工绑定、路由和模块共用一次操作事务。依赖按拓扑顺序逐个完成准备、创建和状态同步。失败时恢复缓存映射、清理候选作用域并补偿已发布的创建通知。提交后发生的断开由后续命令接管。观察回调及外部业务副作用无法撤销。
- 独立路由与外部绑定使用作用域身份校验懒加载请求。自动回收、主动卸载都要检查当前页面、独立作用域和模块依赖图。仅遍历模块实例会漏掉没有业务模块的页面。
- [组合测试](../ModoraTests/Composition/CompositionTests.swift) 覆盖七种组合和失败分支。[服务基准](../Tests/service-performance.sh) 对比相同路由解析服务，并单独测量新版直接获取服务的开销。

## 事务边界和回收顺序

1. [路由目录](../ModoraCore/Routing/RouteCatalog.swift)在注册时分开记录拦截器使用的描述、挂载来源和实例需求。独立路由保留旧描述 API，预热列表只包括真实模块。服务从工厂或模块取得，两者共用类型冲突检查。
2. 上游同步创建和状态后，下游才进入准备阶段。每次可能重入的创建回调后重查代次。页面新请求的模块属于第二批，失败后释放候选页、未发布实例和本次已发布的模块，保留旧页面。已经执行的业务回调只能通过销毁补偿。
3. 候选页面直接写入私有缓存。已提交页面的延迟解析先写事务增量，准备后检查窗口代次、页面身份和外部租约，再合并依赖与缓存。根对象别名保持弱引用。共享工厂只发布本次新取得的条目。
4. 无上下文操作由宏生成单参数构造入口。仅独立、无依赖、输出为 Void 的操作跳过页面分配。普通操作仍须校验父作用域及工厂栈，避免瞬时工厂消耗直接参数。
5. 展示提交与退出同步设置或清除独立路由标记。断窗、重置、主动卸载和内存回收先固定释放顺序，再批量维护创建索引。事件池继续负责延迟释放仍在执行回调的资源。

[边界回归](../ModoraTests/Composition/TransactionBoundaryTests.swift) · [事务压力测试](../Tests/TransactionStress.swift)

## 提交权限与窗口边界

- 调度器通过 `OperationOrigin` 区分事务回调与独立输入。相邻同目标的打开操作只在同一来源内合并。回滚撤销凭据，出队时跳过关联导航和启动请求，关联事件仍要结算。暂停、启用、卸载、销毁实例和业务触发的内存压力请求也跟随提交者。断开、重置和必要的资源清理独立执行。任务局部值不会自动传递给脱离原任务的工作。
- `ServiceResolution` 仅在所属窗口的准备阶段生效，跨窗口等待只在请求期间记录。结束时清空临时边和窗口引用，避免继承任务局部值的子任务永久受限。
- 延迟加载通过 `LazyDemand` 记录每位调用者的取消状态和命令来源。事件结束时同步移除等待者。无有效消费者时取消准备任务，每次激活和提交前重新检查权限。业务异步工作仍须配合取消。
- 已提交的窗口租约在缓存命中时仍校验共享工厂实际使用的依赖身份。嵌套应用级工厂即使命中缓存，也把实际使用的依赖并入父级。此机制无法分析闭包私有捕获或工厂内部的数据变化。
- 批量释放先摘除反向索引再执行清理。标识完全一致才能走全量释放，部分释放按提供者分组。旧令牌、重复通知和回调发起的后续命令不会删除新组件。
- 启动计时使用单调时钟，准备、创建和同步事件三段不重叠。回滚恢复上一条成功记录，卸载同时清除总耗时和明细。

[事务与任务隔离测试](../ModoraTests/Composition/OperationIsolationTests.swift) · [缓存及组件所有权测试](../ModoraTests/Composition/CacheOwnershipTests.swift)

## 实例与会话的写入权限

1. 每个管理器独立维护会话代次。普通 Swift 宿主和 Scene 使用同一个调度流程。重置先切换代次，再用无写入权限的上下文执行旧会话清理。
2. 实例构造前分配凭据，递归注入和准备时切换为提供者自己的身份。凭据只引用轻量状态和弱管理器。注入失败、回滚、主动销毁、内存回收和动态卸载均撤销对应身份。销毁任务即使延迟到同类型实例重建后才运行，也不会获得新实例权限。
3. 业务回调产生的排队命令在出队时再次校验来源。需要返回值的请求始终完成结算，在执行和提交前分别校验。宿主诊断恢复只在激活回滚完成后解除事务来源，仍受当前会话约束。应用主动重置属于独立边界，不能随失败事务撤销。
4. 系统事件结算时恢复原提交者。合并通知时按窗口保存来源、代次与事件处理者，移交和完成分别验证。候选进入校验完成后才提交页面切换，随后集中发出旧页面的退出通知。
5. 应用缓存清理先枚举活跃租约，再合并其已经展开的传递依赖键，最后统一清扫。构造闭包自行捕获的引用不参与依赖追踪。以键集合维护可达性，无需让父、子服务互相强持有。

[发布边界回归用例](../ModoraTests/Composition/ReleaseBoundaryTests.swift) · [会话及共享缓存压力测试](../Tests/ReleaseBoundaryStress.swift)

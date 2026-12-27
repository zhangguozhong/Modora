# Modora 0.6.0 内部结构

每个窗口创建一个 `ModoraManager`。同一个宿主应用的窗口可以共享 `ApplicationContext`，窗口的实例表、命令队列、导航历史和作用域索引分别创建。无界面的 Swift 工程可直接使用 `ModoraCore`。

## 修改功能时从哪里开始

| 需要修改的行为 | 入口 | 边界 |
|---|---|---|
| 自动注册和冲突诊断 | [ModuleCatalog](../ModoraCore/Registration/ModuleCatalog.swift)、[RouteTable](../ModoraCore/Routing/RouteTable.swift) | 按类型身份索引。禁用和启用重建当前窗口的目录，不重新扫描镜像 |
| 模块初始化 | [ModuleActivationTransaction](../ModoraCore/Activation/ModuleActivationTransaction.swift) | 同一窗口只允许一个事务准备和提交。服务字典保留值语义，回滚时恢复缓存映射 |
| 公开状态 | [ModoraManager](../ModoraCore/Management/ModoraManager.swift)、[ModuleStorage](../ModoraCore/Management/ModuleStorage.swift) | 保留管理器上的属性投影和同步通知。内部存储只记录创建顺序、清理动作和显式启动保护 |
| 命令与取消 | [ModuleCommandScheduler](../ModoraCore/Scheduling/ModuleCommandScheduler.swift)、[RouteCancellation](../ModoraCore/Routing/RouteCancellation.swift) | 重置丢弃未执行的导航，等待结果的请求仍须结算一次。不要在队列回调内等待自己的队列空闲 |
| 路由与页面 | [RouteBuilder](../ModoraCore/Routing/RouteBuilder.swift)、[RouteExecutor](../ModoraCore/Routing/RouteExecutor.swift)、[NavigationHistory](../ModoraCore/Navigation/NavigationHistory.swift) | 构建与发布分开。返回时重新验证路由，构建成功后才移除历史 |
| 注入 | [ServiceResolver](../ModoraCore/Services/ServiceResolver.swift)、[DeferredServiceResolver](../ModoraCore/Services/DeferredServiceResolver.swift) | 同步上下文随构建结束关闭。延迟请求校验原窗口代次、实例身份和页面有效性 |
| 依赖与回收 | [DependencyTracker](../ModoraCore/Dependencies/DependencyTracker.swift)、[ModuleReclaimer](../ModoraCore/Resources/ModuleReclaimer.swift) | 当前页临时依赖参与存活保护，独立组件由反向索引保护。自动回收后仍可重新激活 |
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

组件析构可以发生在后台线程。[RouteReleaseCoordinator](../ModoraCore/Scopes/RouteReleaseCoordinator.swift) 只在锁内收集访问标识，主执行器收到批次后先从索引移除记录，再清理服务和绑定。若主动卸载或窗口重置先完成，后到的同一标识不再触发清理。宿主仍需解除自己的强引用，包括清理闭包对组件的捕获。

[作用域测试](../ModoraTests/Scopes/RouteIsolationTests.swift) 覆盖窗口替换、取消、根对象所有权、卸载计划和重复清理。[路由基准](../Tests/route-performance.sh)、[压力测试](../Tests/route-stress.sh) 和 [内存测试](../Tests/route-memory.sh) 可使用本地构建产物复测。

## 编译边界

SwiftPM 使用可执行宏插件，Pod 与独立 Demo 使用宿主动态库。三者递归读取同一份宏实现。动态库构建前后都校验相对路径及文件摘要，跨目录移动也会触发重编。宿主插件不进入应用安装包。新增宏实现时仍需按宏声明登记编译器入口，新增业务路由无需维护框架内的业务清单。

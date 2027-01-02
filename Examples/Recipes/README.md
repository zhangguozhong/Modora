# 业务接入模板

中文 · [English](README.en.md)

适用于 Modora 3.2.0。通过 SwiftPM 或 CocoaPods 引入完整的 `Modora`，按需复制单个 Swift 文件到应用 Target。下方片段中的订单服务、SDK、相机和路由由项目提供。完整宿主见 [UIKit](../Native/NativeApp.swift) 和 [SwiftUI](../Shared/ModoraExampleApp.swift)。

已复制旧模板的项目请同步更新下方调用。城市选择改为异步等待展示，注销改为传入窗口快照，延迟返回需带绑定标识。以上仅调整示例，Modora 3.2.0 公开 API 保持不变。

## 1. [下单后跳转](Checkout.swift)

每笔结算保留一个模型。初始化时传入后端认可的幂等键，点击提交时调用 `start`。 把模型创建放在页面或流程初始化处，重复点击只调用同一实例。

```swift
let checkout = Checkout(idempotencyKey: intent.key)
checkout.start(
    router: router,
    submit: { key in try await orders.create(idempotencyKey: key) },
    payment: { PaymentRoute(orderID: $0) }
)
```

用 `phase.busy` 展示 Loading 并禁用提交。取消按钮调用 `cancel()`，页面消失调用 `disappeared()`，避免支付页自己的转场被取消。`router.task` 管理来源任务，`submit` 的回执只说明导航结果。`.navigationFailed` 时再次调用 `start` 会复用订单号。取消等待后订单仍可能成立，超时先查单，切换账号或购物内容时取消并更换模型。

若收到 `.unavailable`，提示当前页面暂不可提交，本次未发单。导航等待异常时模板会取消尚未完成的请求。已交付的页面不会因取消而自动返回。

## 2. [跨模块选择与退订](CitySelection.swift)

将 `ChooseCity` 放入共享契约，跨 Target 时公开类型、别名和初始化器，由提供方注册。宿主在整个编辑期间持有一个 `AddressEditFlow`，重建页面时继续使用它。

```swift
let selection = flow.selection
guard try await selection.open(from: router) else { return }
```

选择页用自己的 router 发送结果。

```swift
let delivered = chooseCity(city.name, from: router)
```

`open` 返回 true 表示已展示，重复请求返回 false，失败抛错后可重试。`selection.city` 保存首次选择，`delivered` 仅确认回调执行。跨 Target 时公开路由的 `id`。把旧版 `stopListening()` 改为按本轮标识退订，注销时用 `reset()` 清空结果。

宿主构建选择页时保存 `route.id`，让本轮的关闭通知捕获它。UIKit 在导航代理的 `didShow` 中确认选择页已出栈。交互式返回取消、页面被覆盖时保留订阅。

```swift
let pickerID = route.id
let didShow: @MainActor (UINavigationController) -> Void = { [weak picker] navigation in
    guard !navigation.viewControllers.contains(where: { $0 === picker }) else { return }
    selection.stopListening(for: pickerID)
}
```

SwiftUI 在宿主确认提交的路径中检查该 ID。无结果返回也要通知，避免下一次打开被防重逻辑拒绝。不要在关闭时重新读取最新选择 ID。

```swift
.onChange(of: committedPickerIDs) { ids in
    if !ids.contains(pickerID) {
        selection.stopListening(for: pickerID)
    }
}
```

## 3. [账号切换与迟到回调](SessionUpdates.swift)

```swift
let updates = SessionUpdates<Profile>()
updates.refresh { receive in
    sdk.loadProfile { profile in
        Task { @MainActor in receive(profile) }
    }
}
```

跨线程使用可安全发送的 `Profile`。仅最新刷新可写入一次，离开时调用 `updates.invalidate()`。账号管理器确认注销后先暂停新请求，再按账号收集窗口和登录代次。

```swift
let generation = account.generation
await SessionUpdates<Profile>.signOut(
    windows: affectedWindows.map { ($0.updates, $0.modora) },
    isCurrent: { account.generation == generation }
)
```

每个管理器只传一次。在主执行器确认注销后直接调用，首次挂起前同步校验代次并封停旧模型。独立任务重置前再次核对登录代次，防止清理刚登录的新账号。等待空闲不保证重置获准。业务负责串行切换账号、清除凭据和缓存、退订 SDK、为新会话创建新模型。不要把脱离任务用于普通导航。

## 4. [多窗口服务](WindowServices.swift)

各窗口使用自己的管理器，分别以 `.scene` 和 `.session` 注册 `WindowLabel` 和 `AccountLabel`。参考[可运行的注册示例](../../Tests/Recipes/Checks.swift)。

```swift
let model = try WindowServices.create(in: modora)
let title = model.windowTitle
let ticket = screen.currentRequest
do {
    try await model.loadProfile(
        fetch: { try await api.profile(for: $0) },
        isCurrent: { screen.isCurrent(ticket) },
        apply: { screen.profile = $0 }
    )
} catch is CancellationError {
    return
} catch {
    guard screen.isCurrent(ticket) else { return }
    screen.showError(error)
}
```

会话重置后重新创建模型。旧模型可能读到 `nil` 或抛错，此时停止更新界面，避免回退到其他窗口的服务。 业务在换窗、注销、重复刷新时更换票据，并在 `isCurrent` 同步检查窗口、会话和请求身份。

## 5. [UIKit 原生改栈](HostNavigation.swift)

```swift
guard navigation.activate(in: modora) else { return }
```

沿用 [UIKit 宿主](../Native/NativeApp.swift) 的场景连接和活跃事件转发。每次选中 Tab 后待转场结束、页面挂窗再绑定。切出之前调用旧栈的 `deactivate()`。整个窗口解绑前先对各栈调用它，再执行 `await modora.detach()`。

```swift
guard let binding = navigation.bindingID else { return }
let ticket = screen.currentRequest
try await service.submit()
navigation.popIfCurrent(page, binding: binding) {
    screen.isCurrent(ticket)
}
```

直接赋值或 Hook 绕过覆盖方法时，在实际写入后补发 `modora.navigation.didChangeStack(in: navigation)`。`setViewControllers` 只同步结果，移除受保护页面前仍需受管返回审核。

默认检查导航栈是否为当前 Tab 的直接子控制器。外层容器可传入选中状态判断，仅替换 Tab 比较。仍需满足 Modora 能定位导航栈和可见页面的接入条件。

```swift
navigation.popIfCurrent(page, binding: binding, isSelected: {
    tabs.selectedViewController === container && container.activeNavigation === navigation
}) {
    screen.isCurrent(ticket)
}
```

## 6. [SwiftUI 草稿与独占资源](RetainedEditor.swift)

```swift
RetainedEditor(draft: draft, obscured: showCover, retryID: retryID) {
    guard let lease = camera.acquire() else { return nil }
    return { lease.release() }
}
.id(draft.visitID)
```

换账号或开始独立访问时新建 `EditorDraft`。即使视图位置不变，稳定的访问标识也会让旧编辑器释放自己的资源。普通重绘复用模型，避免使用 `.id(UUID())`。

视图外持有每次访问的草稿。用 `showCover` 同步 Sheet 或遮罩。相机占用时返回 nil，重试按钮或资源可用通知更新 `@State private var retryID: UUID?` 为新 UUID，避免在 body 内生成。隐藏或失活时只释放本次使用权。UIKit 混合宿主需把所属窗口的场景变化传给 SwiftUI，参考[测试宿主](../../Tests/Recipes/UITest.swift)。

## 验证

复用 `verify.sh` 和 `Examples/verify.sh` 的本地构建产物。运行 `bash Tests/Recipes/check.sh` 做逻辑回归和双包管理器类型检查。在已启动的 iOS 模拟器运行 `bash Tests/Recipes/ui.sh`，可传入设备 UDID。脚本验证真实导航和 SwiftUI 挂载，以模拟租约检查资源竞争，结束后卸载临时宿主并清理编译产物。硬件权限和采集需在项目中另测。

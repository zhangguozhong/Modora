# 业务接入模板

中文 · [English](README.en.md)

适用于 Modora 3.2.0。通过 SwiftPM 或 CocoaPods 引入完整的 `Modora`，按需复制单个 Swift 文件到应用 Target。下方片段中的订单服务、SDK、相机和路由由项目提供。完整宿主见 [UIKit](../Native/NativeApp.swift) 和 [SwiftUI](../Shared/ModoraExampleApp.swift)。

## 1. [下单后跳转](Checkout.swift)

每笔结算保留一个模型。初始化时传入后端认可的幂等键，点击提交时调用 `start`。

```swift
let checkout = Checkout(idempotencyKey: intent.key)
checkout.start(
    router: router,
    submit: { key in try await orders.create(idempotencyKey: key) },
    payment: { PaymentRoute(orderID: $0) }
)
```

用 `phase.busy` 展示 Loading 并禁用提交。取消按钮调用 `cancel()`，页面消失调用 `disappeared()`，避免支付页自己的转场被取消。`router.task` 管理来源任务，`submit` 的回执只说明导航结果。`.navigationFailed` 时再次调用 `start` 会复用订单号。取消等待后订单仍可能成立，超时先查单，切换账号或购物内容时取消并更换模型。

## 2. [跨模块选择与退订](CitySelection.swift)

将 `ChooseCity` 放入共享契约，跨 Target 时公开类型、别名和初始化器。由选择页提供方注册路由。调用页持有 `CitySelection`，选择页用自己的 router 发送结果。

```swift
let request = selection.open(from: router)
_ = try await request.value()
```

```swift
let delivered = chooseCity(city.name, from: router)
```

回执完成后，选择结果仍通过 `selection.city` 接收。`delivered` 表示回调是否送达，关闭页面另行处理。放弃选择或退出账号时调用 `selection.stopListening()`，来源页被选择页覆盖时保留订阅。

## 3. [账号切换与迟到回调](SessionUpdates.swift)

```swift
let updates = SessionUpdates<Profile>()
updates.refresh { receive in
    sdk.loadProfile { profile in
        Task { @MainActor in receive(profile) }
    }
}
```

跨线程传递时使用可安全发送的 `Profile`。仅最新一次刷新可写入一次。离开时调用 `updates.invalidate()`。注销时暂停新请求，在各窗口执行 `await updates.signOut(in: modora)`，并由业务清理凭据、缓存和 SDK 订阅。

## 4. [多窗口服务](WindowServices.swift)

各窗口使用自己的管理器，分别以 `.scene` 和 `.session` 注册 `WindowLabel` 和 `AccountLabel`。参考[可运行的注册示例](../../Tests/Recipes/Checks.swift)。

```swift
let model = try WindowServices.create(in: modora)
let title = model.windowTitle
let account = try await model.accountTitle()
```

会话重置后重新创建模型。旧模型可能读到 `nil` 或抛错，此时停止更新界面，避免回退到其他窗口的服务。

## 5. [UIKit 原生改栈](HostNavigation.swift)

```swift
guard navigation.activate(in: modora) else { return }
```

把示例方法合入已有导航子类，在挂窗且对应 Tab 选中后接入。普通 push、pop 先校验再执行。直接赋值或 Hook 绕过覆盖方法时，在实际改栈后补充 `modora.navigation.didChangeStack(in: navigation)`，即使栈顶没变。

`setViewControllers` 示例只同步结果。受保护页面应先走受管返回流程，事后通知无法撤销外部副作用。延迟返回用 `popIfCurrent`，在 `stillWanted` 中核对请求标识、当前 Tab 和绑定是否仍有效。

## 6. [SwiftUI 草稿与独占资源](RetainedEditor.swift)

```swift
RetainedEditor(draft: draft) {
    guard let lease = camera.acquire() else { return nil }
    return { lease.release() }
}
```

每次访问在视图外持有独立的 `EditorDraft`，页面重建后复用。仅在页面显示且场景活跃时申请相机或录音资源，隐藏或失活时只释放本次使用权。业务协调器负责授权、窗口互斥和申请失败提示。自定义遮罩若不触发消失事件，需额外传递遮挡状态。

## 验证

仓库维护者可复用 `verify.sh` 和 `Examples/verify.sh` 留存的本地构建产物，运行 `bash Tests/Recipes/check.sh`。脚本离线执行前四组逻辑测试，并对六份模板做 iOS 模拟器目标类型检查。实际转场和设备资源需在宿主中验证。

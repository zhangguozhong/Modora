# Business integration recipes

[中文](README.md) · English

For Modora 3.2.0, import the full `Modora` product via SwiftPM or CocoaPods and copy individual Swift files into your app target. Supply your own order service, SDK, camera and routes in the snippets below. See the [UIKit](../Native/NativeApp.swift) and [SwiftUI](../Shared/ModoraExampleApp.swift) hosts.

## 1. [Navigate after checkout](Checkout.swift)

Keep one model per checkout intent. Initialize it with a server-supported idempotency key and call `start` on tap.

```swift
let checkout = Checkout(idempotencyKey: intent.key)
checkout.start(
    router: router,
    submit: { key in try await orders.create(idempotencyKey: key) },
    payment: { PaymentRoute(orderID: $0) }
)
```

Use `phase.busy` to show progress and disable submission. Call `cancel()` on explicit cancellation and `disappeared()` when leaving so the payment transition can finish. `router.task` scopes the originating task. The `submit` receipt only reports navigation. On `.navigationFailed`, calling `start` reuses the order ID. Cancellation can leave a valid order on the server. Check order status after a timeout. Cancel and replace the model when the account or cart changes.

## 2. [Cross-module selection and unsubscribe](CitySelection.swift)

Share `ChooseCity` across targets with a public type, type alias and initializer. Register it in the picker provider. The caller owns `CitySelection`. The picker sends the result through its own router.

```swift
let request = selection.open(from: router)
_ = try await request.value()
```

```swift
let delivered = chooseCity(city.name, from: router)
```

After navigation completes, read the selection from `selection.city`. `delivered` indicates callback delivery. Close the picker separately. Call `selection.stopListening()` when abandoning the flow or signing out. Keep listening while the picker covers the caller.

## 3. [Account switches and late callbacks](SessionUpdates.swift)

```swift
let updates = SessionUpdates<Profile>()
updates.refresh { receive in
    sdk.loadProfile { profile in
        Task { @MainActor in receive(profile) }
    }
}
```

Use a `Sendable` profile for cross-actor delivery. Only the latest refresh can write once. Call `updates.invalidate()` on exit. During logout, suspend new requests, run `await updates.signOut(in: modora)` in each window and clear credentials, caches and SDK subscriptions in the app.

## 4. [Window-scoped services](WindowServices.swift)

Give each window its own manager. Register `WindowLabel` with `.scene` and `AccountLabel` with `.session`. See the [executable registration example](../../Tests/Recipes/Checks.swift).

```swift
let model = try WindowServices.create(in: modora)
let title = model.windowTitle
let account = try await model.accountTitle()
```

Recreate the model after session reset. If a stale model returns `nil` or throws, stop updating the UI. Never fall back to another window’s service.

## 5. [Native UIKit stack changes](HostNavigation.swift)

```swift
guard navigation.activate(in: modora) else { return }
```

Merge the overrides into your existing navigation subclass. Attach when the window is ready and the tab is selected. Check push and pop before execution. If direct assignment or a hook bypasses the overrides, call `modora.navigation.didChangeStack(in: navigation)` after the actual mutation, even if the top stays the same.

The `setViewControllers` example only reports changes. Use managed back navigation before removing protected pages. Notifications cannot undo external effects. For delayed pops, use `popIfCurrent` and check request identity, active tab and attachment in `stillWanted`.

## 6. [SwiftUI drafts and exclusive resources](RetainedEditor.swift)

```swift
RetainedEditor(draft: draft) {
    guard let lease = camera.acquire() else { return nil }
    return { lease.release() }
}
```

Keep a separate `EditorDraft` outside the view for each visit and reuse it on remount. Acquire camera or recording access only while visible in an active scene. Release only that lease on disappearance or inactivity. The app handles permissions, arbitration between windows and acquisition failure feedback. Supply visibility separately for overlays that do not trigger disappearance.

## Verification

With local build outputs from `verify.sh` and `Examples/verify.sh`, maintainers can run `bash Tests/Recipes/check.sh`. It runs the first four logic checks offline and type-checks all six recipes for the iOS simulator. Verify transitions and device resources in the host app.

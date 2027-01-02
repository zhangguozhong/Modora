# Business integration recipes

[中文](README.md) · English

For Modora 3.2.0, import the full `Modora` product via SwiftPM or CocoaPods and copy individual Swift files into your app target. Supply your own order service, SDK, camera and routes in the snippets below. See the [UIKit](../Native/NativeApp.swift) and [SwiftUI](../Shared/ModoraExampleApp.swift) hosts.

If you copied an earlier recipe, update the calls below. Selection now awaits presentation, logout takes a window snapshot and delayed pops require a binding ID. These changes are local to the examples. Modora 3.2.0 APIs are unchanged.

## 1. [Navigate after checkout](Checkout.swift)

Keep one model per checkout intent. Initialize it with a server-supported idempotency key and call `start` on tap. Create the model once when the page or flow starts. Reuse it across taps.

```swift
let checkout = Checkout(idempotencyKey: intent.key)
checkout.start(
    router: router,
    submit: { key in try await orders.create(idempotencyKey: key) },
    payment: { PaymentRoute(orderID: $0) }
)
```

Use `phase.busy` to show progress and disable submission. Call `cancel()` on explicit cancellation and `disappeared()` when leaving so the payment transition can finish. `router.task` scopes the originating task. The `submit` receipt only reports navigation. On `.navigationFailed`, calling `start` reuses the order ID. Cancellation can leave a valid order on the server. Check order status after a timeout. Cancel and replace the model when the account or cart changes.

On `.unavailable`, tell the user the page cannot submit right now. No order was sent by this attempt. A failed wait cancels any outstanding navigation request. An already delivered page stays open.

## 2. [Cross-module selection and unsubscribe](CitySelection.swift)

Share `ChooseCity` with a public initializer and type alias across targets. Register it in the provider. The host retains one `AddressEditFlow` throughout editing, including page rebuilds.

```swift
let selection = flow.selection
guard try await selection.open(from: router) else { return }
```

Send the result from the picker using its own router.

```swift
let delivered = chooseCity(city.name, from: router)
```

A true result confirms presentation. Duplicates return false and failed opens throw and allow retry. Read the first choice from `selection.city`. `delivered` only confirms callback execution. Expose the route’s `id` across targets. Replace unscoped `stopListening()` with the matching identifier and use `reset()` on logout.

Capture `route.id` when building the picker. In UIKit, check for removal in the navigation delegate’s `didShow`. Keep the subscription on cancelled gestures or when another page covers the picker.

```swift
let pickerID = route.id
let didShow: @MainActor (UINavigationController) -> Void = { [weak picker] navigation in
    guard !navigation.viewControllers.contains(where: { $0 === picker }) else { return }
    selection.stopListening(for: pickerID)
}
```

In SwiftUI check the committed path for this ID. Report dismissal even without a selection to allow reopening. Never read the latest selection ID at dismissal.

```swift
.onChange(of: committedPickerIDs) { ids in
    if !ids.contains(pickerID) {
        selection.stopListening(for: pickerID)
    }
}
```

## 3. [Account switches and late callbacks](SessionUpdates.swift)

```swift
let updates = SessionUpdates<Profile>()
updates.refresh { receive in
    sdk.loadProfile { profile in
        Task { @MainActor in receive(profile) }
    }
}
```

Use a Sendable profile across actors. Only the latest refresh can write once. Call `updates.invalidate()` on exit. After authorizing logout, the account coordinator blocks new requests and snapshots the matching windows and login generation.

```swift
let generation = account.generation
await SessionUpdates<Profile>.signOut(
    windows: affectedWindows.map { ($0.updates, $0.modora) },
    isCurrent: { account.generation == generation }
)
```

Include each manager once. Call directly on the main actor once authorized. The helper checks the login generation and shuts down old models before suspending. The independent task checks the generation again before resetting the windows so it cannot reset a newer login. Idle alone does not prove reset acceptance. Serialize account changes, clear credentials and caches, unsubscribe SDKs and create fresh models on login. Never detach ordinary navigation this way.

## 4. [Window-scoped services](WindowServices.swift)

Give each window its own manager. Register `WindowLabel` with `.scene` and `AccountLabel` with `.session`. See the [executable registration example](../../Tests/Recipes/Checks.swift).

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

Recreate the model after session reset. If a stale model returns `nil` or throws, stop updating the UI. Never fall back to another window’s service. Rotate the ticket on window changes, logout and refresh. Check window, session and request identity synchronously in `isCurrent`.

## 5. [Native UIKit stack changes](HostNavigation.swift)

```swift
guard navigation.activate(in: modora) else { return }
```

Forward scene connection and activation as in the [UIKit host](../Native/NativeApp.swift). Activate each selected tab after its transition finishes and its view is attached. Call `deactivate()` before leaving the old tab. Before detaching the window, deactivate all stacks and then call `await modora.detach()`.

```swift
guard let binding = navigation.bindingID else { return }
let ticket = screen.currentRequest
try await service.submit()
navigation.popIfCurrent(page, binding: binding) {
    screen.isCurrent(ticket)
}
```

If direct assignment or a hook bypasses overrides, call `modora.navigation.didChangeStack(in: navigation)` after the actual write. The `setViewControllers` example only synchronizes results. Use managed back authorization before removing protected pages.

By default, the navigation controller must be the selected tab’s direct child when tabs are present. For wrappers, supply a selection check. This replaces only the tab comparison. Modora must still be able to locate the navigation stack and visible page.

```swift
navigation.popIfCurrent(page, binding: binding, isSelected: {
    tabs.selectedViewController === container && container.activeNavigation === navigation
}) {
    screen.isCurrent(ticket)
}
```

## 6. [SwiftUI drafts and exclusive resources](RetainedEditor.swift)

```swift
RetainedEditor(draft: draft, obscured: showCover, retryID: retryID) {
    guard let lease = camera.acquire() else { return nil }
    return { lease.release() }
}
.id(draft.visitID)
```

Create a new `EditorDraft` on account changes or independent visits. A stable visit identity retires the old editor even in the same view position. Reuse the model on redraw and avoid `.id(UUID())`.

Keep each visit’s draft outside the view. Mirror sheets and overlays in `showCover`. Return nil when busy. On retry or an availability event, assign a fresh UUID to `@State private var retryID: UUID?` outside body. Release only this lease when inactive or hidden. Mixed UIKit hosts should forward their own window’s scene phase to SwiftUI as in the [test host](../../Tests/Recipes/UITest.swift).

## Verification

Reuse local builds from `verify.sh` and `Examples/verify.sh`. Run `bash Tests/Recipes/check.sh` for logic tests and type checks with both package managers. Run `bash Tests/Recipes/ui.sh` on a booted iOS simulator, optionally specifying its UDID. It exercises actual navigation and SwiftUI mounting with simulated leases, then uninstalls the temporary host and removes build outputs. Verify hardware permissions and capture in your app.

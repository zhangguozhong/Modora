import UIKit
import SwiftUI
import Modora
import Contracts

private final class Stamp {
    let id = UUID().uuidString
}

@BizModule
private final class Source: BizModule {
    static var factories: [ServiceFactory] {
        [
            ServiceFactory(Card.self, scope: .page) {
                Card()
            },
            ServiceFactory(Page.self, scope: .page) {
                Page()
            },
            ServiceFactory(Stamp.self, scope: .page) {
                Stamp()
            }
        ]
    }
}

@Injectable
private final class Card: UIView, CardDisplaying {
    @Injected
    var stamp: Stamp
    var label: String {
        stamp.id
    }
}

@Injectable
private final class Page: UIViewController, PageDisplaying {
    @Injected
    var stamp: Stamp
    var label: String {
        stamp.id
    }
}

@Injectable
@MainActor
private struct Badge: View {
    @Injected
    var stamp: Stamp
    var body: some View {
        Text(stamp.id)
    }
}

@RouteProvider
private enum Entry {
    @Route
    static func page(_ request: PageRequest, context: RouteContext) throws -> Page {
        try context.onRelease(request.release)
        return try context.resolve(Page.self)
    }

    @Route
    static func badge(_ request: BadgeRequest, context: RouteContext) throws -> AnyView {
        try context.onRelease(request.release)
        let badge = Badge()
        let result = try context.view(badge)
        precondition(!badge.stamp.id.isEmpty)
        return result
    }

    #if canImport(UIKit)
    @Route
    static func card(_ request: CardRequest, context: RouteContext) throws -> Card {
        try context.onRelease(request.release)
        return try context.resolve(Card.self)
    }
    #endif
}

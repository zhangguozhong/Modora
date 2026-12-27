import ModoraModule
import ModoraRouter
import SwiftUI

@SubApp
final class Wallet: SubApplication, Membership {
    static let icon = "creditcard"
    static var provides: [Any.Type] {
        [Membership.self]
    }
    let points = 120

    func home(_ router: ModuleRouter) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text("会员积分 · \(points)").font(.headline)
                Button("收听会员电台") {
                    router.open(Station(name: "午夜爵士"))
                }
            }
        )
    }
}

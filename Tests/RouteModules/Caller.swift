import Modora
import Contracts
import UIKit
import SwiftUI

@main
struct Caller {
    @MainActor
    static func main() async throws {
        let manager = ModoraManager()
        precondition(manager.canOpen(CardRequest()))
        var releases = 0
        var badge: AnyView? = try await manager.resolve(
            BadgeRequest {
                releases += 1
            }
        )
        var copy = badge
        badge = nil
        var cards = 0
        var pages = 0
        // 暂时移出层级后仍可读取注入服务。控制器和卡片分别释放，不依赖当前显示的页面。
        var page: (any PageDisplaying)? = try await manager.resolve(
            PageRequest {
                pages += 1
            }
        )
        do {
            let card = try await manager.resolve(
                CardRequest {
                    cards += 1
                }
            )
            page?.view.addSubview(card)
            card.removeFromSuperview()
            manager.open(PageRequest())
            await manager.waitUntilIdle()
            precondition(card.label != page?.label && releases == 0 && cards == 0 && pages == 0)
        }
        for _ in 0..<50 where cards == 0 {
            await Task.yield()
            await manager.waitUntilIdle()
        }
        precondition(cards == 1 && pages == 0)
        withExtendedLifetime(page) {}
        page = nil
        for _ in 0..<50 where pages == 0 {
            await Task.yield()
            await manager.waitUntilIdle()
        }
        precondition(pages == 1 && releases == 0)
        withExtendedLifetime(copy) {}
        copy = nil
        for _ in 0..<50 where releases == 0 {
            await Task.yield()
            await manager.waitUntilIdle()
        }
        precondition(releases == 1)
        // 保持 UI 存活并直接切换场景。窗口切换须清理每一个旧令牌，后续释放不应重复回调。
        manager.connect(SceneContext())
        await manager.waitUntilIdle()
        var detached = 0
        let oldCard = try await manager.resolve(
            CardRequest {
                detached += 1
            }
        )
        let oldPage = try await manager.resolve(
            PageRequest {
                detached += 1
            }
        )
        let oldBadge = try await manager.resolve(
            BadgeRequest {
                detached += 1
            }
        )
        manager.connect(SceneContext())
        await manager.waitUntilIdle()
        withExtendedLifetime((oldCard, oldPage, oldBadge)) {
            precondition(detached == 3)
        }
        print("PASS: Contracts + Caller + Feature")
    }
}

import UIKit
import SwiftUI
import ModoraRouter
import ModoraModule
@MainActor
func log(_ text: String) {
    let file = URL.documentsDirectory.appending(path: "report")
    var data = (try? Data(contentsOf: file)) ?? Data()
    data.append(Data((text + "\n").utf8))
    try! data.write(to: file)
}
@MainActor
func settle(_ ms: UInt64 = 650) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
/// 仅供可观察的正向断言使用。需要排除迟到事件时仍保留完整观察期。
@MainActor
func awaitState(
    file: StaticString = #fileID,
    line: UInt = #line,
    _ ready: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while !ready() {
        guard clock.now < deadline else {
            log("FAIL timeout \(file) \(line)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@main
final class App: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = ProbeScene.self
        return c
    }
}
final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: "report"))
        let win = UIWindow(windowScene: scene as! UIWindowScene)
        window = win
        win.rootViewController = UIViewController()
        win.makeKeyAndVisible()
        Task { @MainActor in
            do {
                try Task.checkCancellation()
                log("start")
                let cases: [(String, @MainActor (UIWindow) async throws -> Void)] = [
                    ("atomic", atomic), ("path", paths), ("permission", permissions),
                    ("readback", readback), ("results", results), ("tabs", tabs), ("UIKit", native),
                    ("hooks", hooks), ("hostLifecycle", hostLifecycle), ("signals", hostSignals),
                    ("models", visitModels)
                ]
                for (label, run) in cases {
                    log("SUITE " + label)
                    do { try await run(win) } catch {
                        log("ERROR " + label + " " + String(describing: error))
                    }
                }
            } catch { log("ERROR \(error)") }
            log("DONE")
        }
    }
}

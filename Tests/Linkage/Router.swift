import ModoraRouter

struct Request: TypedRoute {
    typealias Output = String
}

@RouteProvider
enum Routes {
    @Route
    static func make(_ request: Request) -> String {
        "success"
    }
}

@main
struct Client {
    @MainActor
    static func main() async throws {
        // 只解析路由，避免额外的展示调用把缺失的归档成员带入可执行文件。
        let manager = ModoraManager()
        let result = try await manager.resolve(Request())
        precondition(result == "success" && manager.routeProviders.count == 1)
    }
}

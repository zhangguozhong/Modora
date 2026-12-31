// 共享请求与服务协议只依赖路由契约，具体模块及其工厂由各业务文件独立声明。
import ModoraRouter

@MainActor
protocol Membership: AnyObject {
    var points: Int {
        get
    }
}

@MainActor
protocol NowPlaying: AnyObject {
    var title: String {
        get
    }
}

struct NoteDraft: CallbackRoute {
    // 通知发起方保存的标题，历史记录只保存下面的业务参数。
    typealias Callbacks = (String) -> Void
    let title: String
}

struct Station: ModuleRoute {
    let name: String
}

import ModoraCore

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

struct NoteDraft: ModuleRoute {
    let title: String
}

struct Station: ModuleRoute {
    let name: String
}

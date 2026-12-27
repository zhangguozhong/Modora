// SwiftPM 分层编译，通过入口模块同时导出注册层和核心层。
// CocoaPods 把这两层源码编入同一模块，业务端统一写 import Modora。
@_exported import ModoraRegistry
@_exported import ModoraCore
@_exported import ModoraUIKit
@_exported import ModoraSwiftUI

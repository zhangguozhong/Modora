// SwiftPM 分别编译两个适配层，CocoaPods 把选中的适配层编入 Modora。
// 两种方式均从独立模块导出功能，让宿主只需导入自己的 UI 入口。
@_exported import ModoraCore
@_exported import ModoraModule
@_exported import ModoraRouter
@_exported import ModoraService

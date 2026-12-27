// swift-tools-version: 5.9
import PackageDescription
import CompilerPluginSupport

// 宏使用的 SwiftSyntax 主版本随编译器变化。即使业务工程选择 Swift 5 语言模式，
// 插件仍需使用当前编译器对应的语法接口。
#if compiler(>=6.4)
let syntaxVersion: Version = "604.0.0"
#elseif compiler(>=6.3)
let syntaxVersion: Version = "603.0.0"
#elseif compiler(>=6.2)
let syntaxVersion: Version = "602.0.0"
#elseif compiler(>=6.1)
let syntaxVersion: Version = "601.0.0"
#elseif compiler(>=6.0)
let syntaxVersion: Version = "600.0.0"
#elseif compiler(>=5.10)
let syntaxVersion: Version = "510.0.0"
#else
let syntaxVersion: Version = "509.0.0"
#endif

let package = Package(
    name: "Modora",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "Modora", targets: ["Modora"]),
        .library(name: "ModoraRegistry", targets: ["ModoraRegistry"]),
        .library(name: "ModoraUIKit", targets: ["ModoraUIKit"]),
        .library(name: "ModoraSwiftUI", targets: ["ModoraSwiftUI"]),
        .library(name: "ModoraCore", targets: ["ModoraCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: syntaxVersion)
    ],
    targets: [
        .macro(
            name: "ModoraMacros",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax")
            ],
            path: "ModoraMacros",
            // SwiftPM 递归编译 Implementation 中的注册、路由及注入宏。仅动态库接入需要下列构建脚本。
            exclude: ["build.sh", "build_plugin.py"]
        ),
        .target(name: "ModoraRegistry", dependencies: ["ModoraMacros"], path: "ModoraRegistry"),
        // Core 递归包含事务、模块实例凭据、共享服务和作用域回收。纯 Swift 宿主无需依赖 UI 适配层。
        .target(
            name: "ModoraCore",
            dependencies: ["ModoraRegistry", "ModoraMacros"],
            path: "ModoraCore"
        ),
        .target(name: "ModoraUIKit", dependencies: ["ModoraCore"], path: "ModoraUIKit"),
        .target(name: "ModoraSwiftUI", dependencies: ["ModoraCore"], path: "ModoraSwiftUI"),
        .target(
            name: "Modora",
            dependencies: ["ModoraCore", "ModoraRegistry", "ModoraUIKit", "ModoraSwiftUI"],
            path: "Modora"
        ),
        // 通过真实适配层进行接入检查，测试与业务共用同一套核心实现。
        .testTarget(
            name: "ModoraTests",
            dependencies: ["ModoraCore", "ModoraUIKit", "ModoraSwiftUI"],
            path: "ModoraTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)

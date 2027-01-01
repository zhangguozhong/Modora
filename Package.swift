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
        .library(name: "ModoraDeepLink", targets: ["ModoraDeepLink"]),
        .library(name: "ModoraTesting", targets: ["ModoraTesting"]),
        .library(name: "Modora", targets: ["Modora"]),
        .library(name: "ModoraRegistry", targets: ["ModoraRegistry"]),
        .library(name: "ModoraUIKit", targets: ["ModoraUIKit"]),
        .library(name: "ModoraSwiftUI", targets: ["ModoraSwiftUI"]),
        .library(name: "ModoraModule", targets: ["ModoraModule"]),
        .library(name: "ModoraRouter", targets: ["ModoraRouter"]),
        .library(name: "ModoraService", targets: ["ModoraService"]),
        .library(name: "ModoraCore", targets: ["ModoraCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: syntaxVersion)
    ],
    targets: [
        .target(name: "ModoraTesting", dependencies: ["ModoraCore"], path: "ModoraTesting"),
        .target(
            name: "ModoraDeepLink",
            dependencies: ["ModoraRouter", "ModoraMacros"],
            path: "ModoraDeepLink"
        ),
        .macro(
            name: "ModoraMacros",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax")
            ],
            path: "ModoraMacros",
            // SwiftPM 递归编译 Implementation 中的注册、路由及深链宏。仅动态库接入需要下列构建脚本。
            exclude: ["build.sh", "build_plugin.py"]
        ),
        .target(name: "ModoraRegistry", dependencies: ["ModoraMacros"], path: "ModoraRegistry"),
        // Core 只依赖注册器。功能入口由声明直接引用，禁止为保留静态库符号给 Core 追加功能依赖。
        .target(
            name: "ModoraCore",
            dependencies: ["ModoraRegistry"],
            path: "ModoraCore"
        ),
        .target(
            name: "ModoraPresentation",
            dependencies: ["ModoraCore"],
            path: "ModoraPresentation"
        ),
        .target(
            name: "ModoraModule",
            dependencies: ["ModoraCore", "ModoraPresentation", "ModoraMacros"],
            path: "ModoraModule"
        ),
        .target(
            name: "ModoraRouter",
            dependencies: ["ModoraCore", "ModoraPresentation", "ModoraMacros"],
            path: "ModoraRouter"
        ),
        .target(
            name: "ModoraService",
            dependencies: ["ModoraCore", "ModoraMacros"],
            path: "ModoraService"
        ),
        .target(
            name: "ModoraUIKit",
            dependencies: [
                "ModoraCore", "ModoraPresentation", "ModoraModule", "ModoraRouter", "ModoraService"
            ],
            path: "ModoraUIKit"
        ),
        .target(
            name: "ModoraSwiftUI",
            dependencies: [
                "ModoraCore", "ModoraPresentation", "ModoraModule", "ModoraRouter", "ModoraService"
            ],
            path: "ModoraSwiftUI"
        ),
        .target(
            name: "Modora",
            dependencies: [
                "ModoraCore", "ModoraModule", "ModoraRouter", "ModoraService", "ModoraRegistry",
                "ModoraUIKit", "ModoraSwiftUI"
            ],
            path: "Modora"
        ),
        // 通过真实适配层进行接入检查，测试与业务共用同一套核心实现。
        .testTarget(
            name: "ModoraTests",
            dependencies: [
                "ModoraCore", "ModoraModule", "ModoraRouter", "ModoraService", "ModoraUIKit",
                "ModoraSwiftUI", "ModoraDeepLink", "ModoraTesting"
            ],
            path: "ModoraTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)

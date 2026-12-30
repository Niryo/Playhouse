// swift-tools-version:6.0
import PackageDescription

/// PlayhouseCore must stay Foundation-only. Aliasing the Apple UI frameworks to modules that
/// don't exist makes an `import` of any of them fail to compile here, on macOS too. Combine
let coreForbiddenImports: [SwiftSetting] = [
    .unsafeFlags([
        "-module-alias", "AppKit=PlayhouseCore_must_not_import_AppKit",
        "-module-alias", "SwiftUI=PlayhouseCore_must_not_import_SwiftUI",
        "-module-alias", "SwiftData=PlayhouseCore_must_not_import_SwiftData",
    ]),
]
var targets: [Target] = [
    .target(
        name: "PlayhouseCore",
        dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"),
            .target(name: "CJavaScriptCoreGTK", condition: .when(platforms: [.linux])),
            .target(name: "CPlayhouseCrypto", condition: .when(platforms: [.linux])),
            .target(name: "CPlayhouseSound", condition: .when(platforms: [.linux])),
        ],
        path: "Core",
        swiftSettings: coreForbiddenImports
    ),
    .testTarget(
        name: "PlayhouseCoreTests",
        dependencies: ["PlayhouseCore"],
        path: "CoreTests"
    ),
    .systemLibrary(
        name: "CJavaScriptCoreGTK",
        path: "Platform/LinuxJavaScriptCore",
        pkgConfig: "javascriptcoregtk-6.0",
        providers: [.apt(["libjavascriptcoregtk-6.0-dev"])]
    ),
    .systemLibrary(
        name: "CPlayhouseCrypto",
        path: "Platform/LinuxCrypto",
        pkgConfig: "libcrypto",
        providers: [.apt(["libssl-dev"])]
    ),
    .systemLibrary(
        name: "CPlayhouseSound",
        path: "Platform/LinuxSound",
        pkgConfig: "libcanberra",
        providers: [.apt(["libcanberra-dev"])]
    ),
]

var packageDependencies: [Package.Dependency] = [
    .package(path: "../Vendor/GRDB.swift"),
]

var products: [Product] = [
    .library(name: "PlayhouseCore", targets: ["PlayhouseCore"]),
]
#if os(Linux)
targets += [
    .executableTarget(
        name: "LinuxPackageInstaller",
        dependencies: ["PlayhouseCore"],
        path: "Tools/LinuxPackageInstaller"
    ),
    .executableTarget(
        name: "CodexQuestionOwnershipProbe",
        dependencies: ["PlayhouseCore"],
        path: "Tools/BridgeTestProbes"
    ),
    .executableTarget(
        name: "PlayhouseCLI",
        dependencies: ["PlayhouseCore"],
        path: "CLI"
    ),
    .executableTarget(
        name: "PlayhouseDaemon",
        dependencies: ["PlayhouseCore"],
        path: "Bridge",
        exclude: ["SandboxCheck.h", "MacPlatformServices.swift"]
    ),
]
products += [
    .executable(name: "playhouse-cli", targets: ["PlayhouseCLI"]),
    .executable(name: "playhouse-codex-question-probe", targets: ["CodexQuestionOwnershipProbe"]),
    .executable(name: "playhouse-daemon", targets: ["PlayhouseDaemon"]),
    .executable(name: "playhouse-package-installer", targets: ["LinuxPackageInstaller"]),
]
#endif
let package = Package(
    name: "Playhouse",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: packageDependencies,
    targets: targets,
    swiftLanguageModes: [.v5]
)

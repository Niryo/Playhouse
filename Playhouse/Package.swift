// swift-tools-version:6.0
// Playhouse's shared modules, which the macOS app target (Playhouse.xcodeproj) builds on and a
// Linux port can reuse. Dependencies only point down:
//
//   app (Xcode target: windows, menus, AppKit views, platform services)
//     -> PlayhouseViews (composites)  -> PlayhouseAtoms (atoms, plugin host)
//     -> PlayhouseUI (SwiftUI typealiases and shims)  -> PlayhouseCore (Foundation only)
//
// Declarations shared across modules use `package` access. The app target and the daemon's
// raw swiftc build pass the same package name (`-package-name playhouse`) to see them.
// See docs/linux-port-readiness.md.
import PackageDescription

/// PlayhouseCore must stay Foundation-only. Aliasing the Apple UI frameworks to modules that
/// don't exist makes an `import` of any of them fail to compile here, on macOS too. Combine
/// can't be aliased (Foundation's overlay loads it), so scripts/check-module-boundaries.py
/// rejects `import Combine` instead.
let coreForbiddenImports: [SwiftSetting] = [
    .unsafeFlags([
        "-module-alias", "AppKit=PlayhouseCore_must_not_import_AppKit",
        "-module-alias", "SwiftUI=PlayhouseCore_must_not_import_SwiftUI",
        "-module-alias", "SwiftData=PlayhouseCore_must_not_import_SwiftData",
    ]),
]

/// Keeps the image libraries SwiftCrossUI links into a GTK executable from interposing on GTK's
/// own; see the map.
let bundledImageLibrariesHidden: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "--version-script=\(Context.packageDirectory)/Platform/LinuxLink/bundled-image-libraries.map"]),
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
    .target(
        name: "AtomSnapshotInputs",
        dependencies: ["PlayhouseCore"],
        path: "Tools/AtomSnapshots/Inputs"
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
    .library(name: "PlayhouseUI", targets: ["PlayhouseUI"]),
]

#if os(macOS)
// The atoms and composites compile against PlayhouseUI; until PlayhouseUI has a SwiftCrossUI
// implementation they build on macOS only.
targets += [
    .target(
        name: "PlayhouseUI",
        dependencies: ["PlayhouseCore"],
        path: "UI"
    ),
    .target(
        name: "PlayhouseAtoms",
        dependencies: ["PlayhouseUI"],
        path: "Atoms"
    ),
    .target(
        name: "PlayhouseViews",
        dependencies: ["PlayhouseAtoms"],
        path: "Views"
    ),
    // The tool draws the atoms' native text views with the app's own AppKit implementations,
    // which belong to the Xcode app target rather than to a package target.
    .executableTarget(
        name: "MacAtomSnapshots",
        dependencies: ["PlayhouseAtoms", "PlayhouseCore", "PlayhouseViews", "AtomSnapshotInputs"],
        path: ".",
        sources: [
            "Tools/AtomSnapshots/MacAtomSnapshots.swift",
            "App/NativeViews/MacTextNativeViews.swift",
            "App/NativeViews/NativeChatEditor.swift",
            "App/NativeViews/NativeText.swift",
            "App/NativeViews/NativeTextEditor.swift",
        ]
    ),
]
products += [
    .library(name: "PlayhouseAtoms", targets: ["PlayhouseAtoms"]),
    .library(name: "PlayhouseViews", targets: ["PlayhouseViews"]),
    .executable(name: "playhouse-atom-snapshots", targets: ["MacAtomSnapshots"]),
]
#endif

#if os(Linux)
packageDependencies += [
    .package(url: "https://github.com/Niryo/swift-cross-ui", revision: "ea04fcac089ad332e666200bcb3ccdd407fae99d"),
]
targets += [
    .target(
        name: "PlayhouseUI",
        dependencies: [
            "PlayhouseCore", "CGtkPlayhouse",
            .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
            .product(name: "GtkBackend", package: "swift-cross-ui"),
            .product(name: "Gtk", package: "swift-cross-ui"),
        ],
        path: "UI"
    ),
    .target(
        name: "PlayhouseAtoms",
        dependencies: ["PlayhouseUI"],
        path: "Atoms",
        sources: [
            "AtomButton.swift", "AtomDivider.swift", "AtomIcon.swift", "AtomLabel.swift", "AtomPanel.swift",
            "AtomRegistry.swift", "AtomSpacer.swift", "AtomSpinner.swift", "AtomStack.swift", "AtomTabs.swift", "AtomText.swift", "AtomTextField.swift",
            "AtomHighlight.swift", "AtomCardDrag.swift", "AtomModalHeader.swift", "Linux/AtomDatePicker.swift", "Linux/AtomPressArea.swift", "Linux/AtomCard.swift", "Linux/AtomChoiceBar.swift", "Linux/AtomCommonView.swift", "Linux/AtomMenu.swift",
            "Linux/AtomScroll.swift", "Linux/AtomToggle.swift", "Linux/AtomPresentation.swift", "Linux/AtomContent.swift", "Linux/AtomInputs.swift", "Linux/AtomStyle.swift", "NativeViews.swift", "ComposerControls.swift", "DiffEditorPresentation.swift", "MarkdownBlocks.swift", "MarkdownText.swift", "AtomMarkdown.swift", "AtomImageLoader.swift",
        ]
    ),
    .target(
        name: "PlayhouseViews",
        dependencies: ["PlayhouseAtoms"],
        path: "Views"
    ),
    .executableTarget(
        name: "LinuxPackageInstaller",
        dependencies: ["PlayhouseCore"],
        path: "Tools/LinuxPackageInstaller"
    ),
    // The GTK views behind NativeViews.factory, shared by the app and the atom snapshot tool.
    .target(
        name: "PlayhouseLinuxNativeViews",
        dependencies: [
            "PlayhouseCore", "PlayhouseViews", "PlayhouseAtoms", "PlayhouseUI", "CGtkPlayhouse", "CVtePlayhouse",
            "CPopplerArtifact", "CWebKitArtifact",
            .product(name: "Gtk", package: "swift-cross-ui"),
            .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
            .product(name: "GtkBackend", package: "swift-cross-ui"),
        ],
        path: "LinuxNativeViews"
    ),
    .executableTarget(
        name: "PlayhouseLinux",
        dependencies: [
            "PlayhouseCore", "PlayhouseViews", "PlayhouseAtoms", "PlayhouseUI", "PlayhouseLinuxNativeViews", "CGtkPlayhouse", "CVtePlayhouse",
            .product(name: "Gtk", package: "swift-cross-ui"),
            .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
            .product(name: "GtkBackend", package: "swift-cross-ui"),
        ],
        path: "LinuxApp",
        linkerSettings: bundledImageLibrariesHidden
    ),
    .systemLibrary(
        name: "CWebKitArtifact",
        path: "Platform/LinuxWebKit",
        pkgConfig: "webkitgtk-6.0",
        providers: [.apt(["libwebkitgtk-6.0-dev"])]
    ),
    .systemLibrary(
        name: "CPopplerArtifact",
        path: "Platform/LinuxPoppler",
        pkgConfig: "poppler-glib",
        providers: [.apt(["libpoppler-glib-dev"])]
    ),
    .systemLibrary(
        name: "CGtkPlayhouse",
        path: "Platform/LinuxGtk",
        pkgConfig: "gtk4",
        providers: [.apt(["libgtk-4-dev"])]
    ),
    .systemLibrary(
        name: "CVtePlayhouse",
        path: "Platform/LinuxVte",
        pkgConfig: "vte-2.91-gtk4",
        providers: [.apt(["libvte-2.91-gtk4-dev"])]
    ),
    .target(
        name: "PlayhouseGtkCapture",
        dependencies: ["CGtkPlayhouse"],
        path: "Tools/AtomSnapshots/GtkCapture"
    ),
    .executableTarget(
        name: "LinuxAtomSnapshots",
        dependencies: [
            "AtomSnapshotInputs", "PlayhouseAtoms", "PlayhouseCore", "PlayhouseUI", "PlayhouseGtkCapture", "PlayhouseLinuxNativeViews",
            .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
            .product(name: "GtkBackend", package: "swift-cross-ui"),
        ],
        path: "Tools/AtomSnapshots/Linux",
        linkerSettings: bundledImageLibrariesHidden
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
        exclude: ["SandboxCheck.h"]
    ),
]
products += [
    .executable(name: "playhouse-linux-atom-snapshots", targets: ["LinuxAtomSnapshots"]),
    .executable(name: "playhouse-cli", targets: ["PlayhouseCLI"]),
    .executable(name: "playhouse-codex-question-probe", targets: ["CodexQuestionOwnershipProbe"]),
    .executable(name: "playhouse-daemon", targets: ["PlayhouseDaemon"]),
    .executable(name: "playhouse", targets: ["PlayhouseLinux"]),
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

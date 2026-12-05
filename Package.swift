// swift-tools-version: 6.2
import PackageDescription

// Mac App Store builds: MACMINION_APP_STORE=1 swift build … (see build.sh --app-store).
// That flavor defines APP_STORE, omits Sparkle, and signs with sandbox entitlements.
let appStore = Context.environment["MACMINION_APP_STORE"] == "1"

var packageDependencies: [Package.Dependency] = []
if !appStore {
    // App updates. Pinned: bump on purpose, after reading Sparkle's changelog.
    packageDependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"))
}

var appDependencies: [Target.Dependency] = ["MacMinionKit"]
if !appStore {
    appDependencies.append(.product(name: "Sparkle", package: "Sparkle"))
}

var appSwiftSettings: [SwiftSetting] = [.defaultIsolation(MainActor.self)]
if appStore {
    appSwiftSettings.append(.define("APP_STORE"))
}

var appLinkerSettings: [LinkerSetting] = []
if !appStore {
    // build.sh copies Sparkle.framework into Contents/Frameworks; find it there.
    appLinkerSettings.append(.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]))
}

let package = Package(
    name: "MacMinion",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    dependencies: packageDependencies,
    targets: [
        // Rules and data logic with no SwiftUI, so tests run without the app.
        .target(
            name: "MacMinionKit",
            resources: [.process("Resources")],
            linkerSettings: [.linkedFramework("FoundationModels")]
        ),
        .executableTarget(
            name: "MacMinion",
            dependencies: appDependencies,
            resources: [.process("Resources")],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: appSwiftSettings,
            linkerSettings: appLinkerSettings
        ),
        // Fixtures: recorded NDJSON and SSE streams, so no test touches the network.
        .testTarget(name: "MacMinionKitTests", dependencies: ["MacMinionKit"], resources: [.copy("Fixtures")]),
    ]
)

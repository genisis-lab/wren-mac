// swift-tools-version: 5.10
import PackageDescription

// The mail engine: JMAP client, models and compose helpers. Foundation only, so it builds and tests on Linux too.
// The app, its widget and its Share extension are in Wren.xcodeproj (made from project.yml), which uses this package.
//
// Part of the engine is in Rust (engine/, see docs/rust-engine.md): scripts/build-engine.sh builds it into
// engine/build/libwren_engine.a, which the linker has to be told about:
//   scripts/build-engine.sh && swift test -Xlinker -Lengine/build
// (Xcode finds it through the app's LIBRARY_SEARCH_PATHS, and builds it first.)
let package = Package(
    name: "WrenKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "WrenKit", targets: ["WrenKit"])],
    targets: [
        // The Rust engine's C interface, and the static library it's in.
        .target(name: "wren_engineFFI", linkerSettings: [
            .linkedLibrary("wren_engine"),
            // What Rust's standard library needs on Linux (on macOS it's all in libSystem).
            .linkedLibrary("gcc_s", .when(platforms: [.linux])),
            .linkedLibrary("util", .when(platforms: [.linux])),
            .linkedLibrary("rt", .when(platforms: [.linux])),
            // And what SQLite (in the offline store) needs there.
            .linkedLibrary("m", .when(platforms: [.linux])),
            .linkedLibrary("dl", .when(platforms: [.linux])),
            .linkedLibrary("pthread", .when(platforms: [.linux])),
        ]),
        // Its Swift bindings, written by UniFFI. WrenKit wraps them, so the app doesn't use them itself.
        .target(name: "WrenEngine", dependencies: ["wren_engineFFI"]),
        .target(name: "WrenKit", dependencies: ["WrenEngine"]),
        // Fixtures/Admin: what Wren's admin API answers, dumped from the server's own test harness.
        .testTarget(name: "WrenKitTests", dependencies: ["WrenKit"], resources: [.copy("Fixtures")]),
    ]
)

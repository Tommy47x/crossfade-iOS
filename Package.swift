// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Crossfade",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(name: "Crossfade", targets: ["Crossfade"])
    ],
    targets: [
        .target(
            name: "CrossfadeCore",
            path: ".",
            exclude: [
                "CMakeLists.txt",
                "LICENSE",
                "README.md",
                "TODO.md",
                "project.yml",
                "xtool.yml",
                "docs",
                "external",
                "ios",
                "tests",
                "core/http_httplib.cpp"
            ],
            sources: [
                "bridge/cf_bridge.cpp",
                "core/browse.cpp",
                "core/cache_db.cpp",
                "core/http_apple.mm",
                "core/innertube.cpp",
                "core/json_value.cpp"
            ],
            publicHeadersPath: "bridge",
            cxxSettings: [
                .headerSearchPath("core"),
                .headerSearchPath("bridge"),
                .unsafeFlags(["-std=c++17", "-fobjc-arc"])
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "Crossfade",
            dependencies: ["CrossfadeCore"],
            path: "ios/CrossfadeApp",
            exclude: [
                "Info.plist",
                "Xtool-Info.plist",
                "Crossfade-Bridging-Header.h",
                "Assets.xcassets"
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("MediaToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Network"),
                .linkedFramework("WebKit"),
                .linkedFramework("UIKit")
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)

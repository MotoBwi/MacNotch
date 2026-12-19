// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacNotch",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MacNotch",
            path: "Sources/MacNotch",
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                // Embed Info.plist so macOS can show permission prompts (calendar).
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist",
                              "-Xlinker", "Sources/MacNotch/Info.plist"])
            ]
        )
    ]
)

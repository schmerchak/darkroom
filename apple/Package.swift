// swift-tools-version: 6.2
import PackageDescription

// the engine is built by darktable's own cmake build into build/bin
let engineDir = Context.packageDirectory + "/../build/bin"
let linkEngine: [LinkerSetting] = [
  .unsafeFlags(["-L", engineDir, "-Xlinker", "-rpath", "-Xlinker", engineDir])
]

let package = Package(
  name: "DarktableApple",
  platforms: [.macOS("27.3")],
  products: [
    .executable(name: "Darkroom", targets: ["Darkroom"]),
    // loaded into automation runs of the app by itself, not linked
    .library(name: "AlertMute", type: .dynamic, targets: ["AlertMute"]),
  ],
  targets: [
    .target(name: "AlertMute", linkerSettings: [.linkedFramework("AudioToolbox")]),
    .systemLibrary(name: "CDTEngine", path: "Sources/CDTEngine"),
    .target(name: "DarktableKit", dependencies: ["CDTEngine"], linkerSettings: linkEngine),
    .executableTarget(name: "Darkroom", dependencies: ["DarktableKit"]),
    .testTarget(name: "DarktableKitTests", dependencies: ["DarktableKit"]),
  ]
)

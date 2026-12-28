// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Reddle",
  platforms: [.macOS("26.0"), .iOS("26.0")],
  products: [
    .library(name: "ReddleLink", targets: ["ReddleCore", "ReddleLink"]),
    .executable(name: "reddle", targets: ["ReddleCLI"]),
    .executable(name: "ReddleApp", targets: ["ReddleApp"]),
  ],
  targets: [
    .target(name: "ReddleCore", linkerSettings: [.linkedLibrary("sqlite3")]),
    .target(name: "ReddleLink", dependencies: ["ReddleCore"]),
    .executableTarget(name: "ReddleCLI", dependencies: ["ReddleCore"], path: "Sources/reddle"),
    .executableTarget(name: "ReddleApp", dependencies: ["ReddleCore"]),
    .testTarget(name: "ReddleCoreTests", dependencies: ["ReddleCore"]),
    .testTarget(name: "ReddleLinkTests", dependencies: ["ReddleLink"]),
  ],
  swiftLanguageModes: [.v5]
)

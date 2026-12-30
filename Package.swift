// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "AirTape", platforms: [.macOS("14.2")], targets: [
    .executableTarget(name: "AirTape"),
    .testTarget(name: "AirTapeTests", dependencies: ["AirTape"])
])

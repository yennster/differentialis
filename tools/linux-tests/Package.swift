// swift-tools-version: 6.0
// Builds the Mac-independent part of the app and its tests on Linux. Not used by the app: see
// scripts/test-linux.sh, which copies this next to links to the sources it lists.
import PackageDescription

let package = Package(
    name: "Differentialis",
    targets: [
        .target(name: "Differentialis"),
        .testTarget(name: "DifferentialisTests", dependencies: ["Differentialis"]),
    ],
    swiftLanguageModes: [.v6]
)

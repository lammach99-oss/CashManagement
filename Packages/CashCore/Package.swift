// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CashCore",
    platforms: [.iOS("18.0")],
    products: [.library(name: "CashCore", targets: ["CashCore"])],
    targets: [
        .target(name: "CashCore"),
        .testTarget(name: "CashCoreTests", dependencies: ["CashCore"])
    ]
)

// swift-tools-version:5.9
import PackageDescription

var products: [Product] = [
    .library(name: "PhotoFunCore", targets: ["PhotoFunCore"]),
]
var targets: [Target] = [
    .target(name: "PhotoFunCore", swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
    .testTarget(name: "PhotoFunCoreTests", dependencies: ["PhotoFunCore"]),
]

#if os(macOS)
products.append(.executable(name: "PhotoFun", targets: ["PhotoFun"]))
targets.append(.executableTarget(name: "PhotoFun", dependencies: ["PhotoFunCore"]))
#endif

let package = Package(
    name: "PhotoFun",
    platforms: [.macOS(.v12)],
    products: products,
    targets: targets
)

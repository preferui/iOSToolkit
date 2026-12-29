// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "probe", platforms: [.macOS(.v13)],
    dependencies: [.package(url: "https://github.com/Lakr233/ApplePackage.git", exact: "2.0.3")],
    targets: [.executableTarget(name: "probe", dependencies: [.product(name: "ApplePackage", package: "ApplePackage")], swiftSettings: [.swiftLanguageMode(.v5)])]
)

// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Taskbar",
    platforms: [.macOS(.v26)],
    products: [.library(name: "FilesTerminal", type: .static, targets: ["FilesTerminal"])],
    dependencies: [.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6")],
    targets: [
        .target(name: "FilesTerminal", dependencies: ["SwiftTerm"]),
        .executableTarget(name: "Taskbar")
    ]
)

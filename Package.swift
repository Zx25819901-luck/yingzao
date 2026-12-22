// swift-tools-version: 5.9
import PackageDescription

// 此 Package 只涵蓋 Foundation-only 的共用核心模組（CoreTypes / ProjectStore），
// 用途：在 Linux/CI 上以 SwiftPM 編譯與測試 schema 邏輯（黃金檔一致性）。
// 完整 iOS App 由 XcodeGen（project.yml）在 macOS CI 建置，不經此 Package。
let package = Package(
    name: "YingZaoCore",
    products: [
        .library(name: "CoreTypes", targets: ["CoreTypes"]),
        .library(name: "ProjectStore", targets: ["ProjectStore"]),
    ],
    targets: [
        .target(name: "CoreTypes", path: "Sources/CoreTypes"),
        .target(name: "ProjectStore", dependencies: ["CoreTypes"], path: "Sources/ProjectStore"),
        .testTarget(
            name: "YingZaoCoreTests",
            dependencies: ["CoreTypes", "ProjectStore"],
            path: "Tests/YingZaoCoreTests"
        ),
    ]
)

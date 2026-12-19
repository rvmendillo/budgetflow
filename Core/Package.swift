// swift-tools-version:5.9
import PackageDescription

// BudgetFlowCore holds every piece of logic that does not need UIKit/SwiftUI:
// CSV import, ledger merging, analytics, forecasting, planning and bank-sync mapping.
// It builds and tests on Linux (`swift test`) and on Apple platforms, and the iOS app
// links it as a local package (see project.yml).
let package = Package(
    name: "BudgetFlowCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v13)
    ],
    products: [
        .library(name: "BudgetFlowCore", targets: ["BudgetFlowCore"]),
        .executable(name: "bfengine", targets: ["bfengine"])
    ],
    targets: [
        .target(
            name: "BudgetFlowCore",
            path: "Sources/BudgetFlowCore"
        ),
        .executableTarget(
            name: "bfengine",
            dependencies: ["BudgetFlowCore"],
            path: "Sources/bfengine"
        ),
        .testTarget(
            name: "BudgetFlowCoreTests",
            dependencies: ["BudgetFlowCore"],
            path: "Tests/BudgetFlowCoreTests"
        )
    ]
)

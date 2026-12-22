// swift-tools-version: 6.2

import CompilerPluginSupport
import PackageDescription

let swift6PackageContract: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
]

let package = Package(
  name: "InnoFlow",
  platforms: [
    .iOS(.v18),
    .macOS(.v15),
    .tvOS(.v18),
    .watchOS(.v11),
    .visionOS(.v2),
  ],
  products: [
    // InnoFlowCore intentionally omits an explicit `type:` so consumers
    // can choose static/dynamic linkage (matters for binary frameworks
    // that re-export it). The two "authoring" libraries below are
    // pinned to static so macro-plugin loading and PrivacyInfo
    // absorption stay deterministic across app shells.
    .library(
      name: "InnoFlowCore",
      targets: ["InnoFlowCore"]
    ),
    .library(
      name: "InnoFlow",
      type: .static,
      targets: ["InnoFlow"]
    ),
    .library(
      name: "InnoFlowSwiftUI",
      type: .static,
      targets: ["InnoFlowSwiftUI"]
    ),
    .library(name: "InnoFlowInspector", type: .static, targets: ["InnoFlowInspector"]),
    .library(
      name: "InnoFlowTesting",
      targets: ["InnoFlowTesting"]
    ),
  ],
  dependencies: [
    // Bound the reviewed SwiftSyntax 603/604 lines. Swift 6.2 is the minimum
    // toolchain; CI starts at Swift 6.3 and tests the committed 604 resolution
    // and the 603 floor without weakening macro, consumer or performance
    // contracts.
    // Maintainer reproducibility comes from Package.resolved, not the
    // manifest (docs/MACRO_OPERATIONS.md).
    .package(url: "https://github.com/swiftlang/swift-syntax.git", "603.0.0"..<"605.0.0")
  ],
  targets: [
    // MARK: - Core Library
    .target(
      name: "InnoFlowCore",
      dependencies: [],
      resources: [
        .process("PrivacyInfo.xcprivacy")
      ],
      swiftSettings: swift6PackageContract
    ),
    .target(
      name: "InnoFlow",
      dependencies: [
        "InnoFlowCore",
        "InnoFlowMacros",
      ],
      resources: [
        .process("PrivacyInfo.xcprivacy")
      ],
      swiftSettings: swift6PackageContract
    ),
    .target(
      name: "InnoFlowSwiftUI",
      dependencies: ["InnoFlowCore"],
      resources: [
        .process("PrivacyInfo.xcprivacy")
      ],
      swiftSettings: swift6PackageContract
    ),

    .target(
      name: "InnoFlowInspector",
      dependencies: ["InnoFlowCore"],
      resources: [.process("PrivacyInfo.xcprivacy")],
      swiftSettings: swift6PackageContract
    ),

    // MARK: - Macro Implementation
    .macro(
      name: "InnoFlowMacros",
      dependencies: [
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftIfConfig", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
      ],
      swiftSettings: swift6PackageContract
    ),

    // MARK: - Testing Utilities
    // InnoFlowTesting is intentionally test-only and never ships as part
    // of an App Store submission, so it does not carry its own
    // PrivacyInfo.xcprivacy. The runtime targets above each provide the
    // manifest that App Store Connect actually inspects.
    .target(
      name: "InnoFlowTesting",
      dependencies: ["InnoFlowCore"],
      swiftSettings: swift6PackageContract
    ),

    // MARK: - Tests
    // Support modules are regular targets: Xcode 26.6 rejects dependencies
    // on test targets. They remain private to tests, outside all products.
    .target(
      name: "InnoFlowCoreTestSupport",
      dependencies: ["InnoFlowCore"],
      path: "Tests/InnoFlowCoreTestSupport",
      swiftSettings: swift6PackageContract
    ),
    .target(
      name: "InnoFlowAuthoringTestSupport",
      dependencies: ["InnoFlowCore", "InnoFlow"],
      path: "Tests/InnoFlowAuthoringTestSupport",
      swiftSettings: swift6PackageContract
    ),
    .target(
      name: "InnoFlowSwiftUITestSupport",
      dependencies: ["InnoFlowCore", "InnoFlow", "InnoFlowSwiftUI"],
      path: "Tests/InnoFlowSwiftUITestSupport",
      swiftSettings: swift6PackageContract
    ),
    .target(
      name: "InnoFlowTestingTestSupport",
      dependencies: ["InnoFlowCore", "InnoFlowTesting", "InnoFlowCoreTestSupport"],
      path: "Tests/InnoFlowTestingTestSupport",
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowCoreTests",
      dependencies: ["InnoFlowCore", "InnoFlowCoreTestSupport"],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowTestingTests",
      dependencies: [
        "InnoFlowCore", "InnoFlowCoreTestSupport", "InnoFlowTesting", "InnoFlowTestingTestSupport",
      ],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowSwiftUITests",
      dependencies: ["InnoFlowCore", "InnoFlowSwiftUI"],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowSwiftUIIntegrationTests",
      dependencies: [
        "InnoFlow", "InnoFlowAuthoringTestSupport", "InnoFlowCore", "InnoFlowCoreTestSupport",
        "InnoFlowSwiftUI", "InnoFlowSwiftUITestSupport", "InnoFlowTesting",
        "InnoFlowTestingTestSupport",
      ],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowInspectorTests",
      dependencies: ["InnoFlowCore", "InnoFlowInspector"],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowTests",
      dependencies: [
        "InnoFlow", "InnoFlowAuthoringTestSupport", "InnoFlowCore", "InnoFlowCoreTestSupport",
        "InnoFlowSwiftUI", "InnoFlowTesting",
      ],
      resources: [.copy("Fixtures")],
      swiftSettings: swift6PackageContract
    ),
    .testTarget(
      name: "InnoFlowMacrosTests",
      dependencies: [
        "InnoFlowMacros",
        .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacrosGenericTestSupport", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
      ],
      swiftSettings: swift6PackageContract
    ),
  ]
)

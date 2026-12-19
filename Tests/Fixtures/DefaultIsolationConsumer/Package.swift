// swift-tools-version: 6.3
import Foundation
import PackageDescription

let root = ProcessInfo.processInfo.environment["INNOFLOW_CONSUMER_PACKAGE_PATH"] ?? "../../.."
let environment = ProcessInfo.processInfo.environment
let negative = environment["INNOFLOW_DEFAULT_ISOLATION_CONSUMER_NEGATIVE"] ?? ""
let approachable = environment["INNOFLOW_DEFAULT_ISOLATION_CONSUMER_APPROACHABLE"] == "1"
let variants = ["unmarked": "Negative/UnmarkedComposition.swift"]
precondition(negative.isEmpty || variants[negative] != nil, "Unknown negative consumer variant")
let package = Package(
  name: "DefaultIsolationConsumer",
  platforms: [.macOS(.v15)],
  dependencies: [.package(name: "InnoFlow", path: root)],
  targets: [
    .target(
      name: "DefaultIsolationConsumer",
      dependencies: [
        .product(name: "InnoFlow", package: "InnoFlow"),
        .product(name: "InnoFlowSwiftUI", package: "InnoFlow"),
      ],
      path: ".",
      exclude: negative.isEmpty ? ["README.md", "Negative"] : ["README.md", "Sources"],
      sources: [variants[negative] ?? "Sources/DefaultIsolationConsumer/Consumer.swift"],
      swiftSettings: [
        .swiftLanguageMode(.v6),
        .defaultIsolation(MainActor.self),
      ]
        + (approachable
          ? [
            .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            .enableUpcomingFeature("InferIsolatedConformances"),
          ] : [])
    )
  ]
)

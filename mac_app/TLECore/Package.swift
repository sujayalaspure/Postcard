// swift-tools-version: 6.0
//
// TLECore: everything in Travel Location Extractor that is not UI.
//
// Targets are split so each can be built and tested on its own:
//   TLEModels      shared value types and protocols (no dependencies)
//   TLEMetadata    ImageIO / AVFoundation / DJI SRT readers, date + GPS rules
//   TLEExtraction  folder scanning, extraction engine, GPS inference, clustering
//   TLEStore       SQLite (GRDB) schema, migrations, LibraryStore, query API
//   TLEVision      on-device image understanding: MobileCLIP embeddings, Vision tags, frame sampling, vector search
//   TLELibrary     scan orchestration, import/export, place naming (used by app + CLI)
//   TLEMCP         MCP server exposing the query API to AI agents (paused until phase 5)
//   tle            command-line tool: scan, compare, bench, mcp

import PackageDescription

let package = Package(
    name: "TLECore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TLEModels", targets: ["TLEModels"]),
        .library(name: "TLEMetadata", targets: ["TLEMetadata"]),
        .library(name: "TLEExtraction", targets: ["TLEExtraction"]),
        .library(name: "TLEStore", targets: ["TLEStore"]),
        .library(name: "TLEVision", targets: ["TLEVision"]),
        .library(name: "TLELibrary", targets: ["TLELibrary"]),
        .library(name: "TLEMCP", targets: ["TLEMCP"]),
        .executable(name: "tle", targets: ["tle"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.11.1"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "0.12.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/argmaxinc/WhisperKit", from: "1.0.0"),
    ],
    targets: [
        .target(name: "TLEModels"),
        .target(name: "TLEMetadata", dependencies: ["TLEModels"]),
        .target(name: "TLEExtraction", dependencies: ["TLEModels"]),
        .target(
            name: "TLEStore",
            dependencies: ["TLEModels", .product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("SCHEMA.md")]
        ),
        .target(
            name: "TLEVision",
            dependencies: [
                "TLEModels",
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        .target(name: "TLELibrary", dependencies: ["TLEModels", "TLEMetadata", "TLEExtraction", "TLEStore", "TLEVision"]),
        .target(
            name: "TLEMCP",
            dependencies: ["TLEModels", "TLEStore", .product(name: "MCP", package: "swift-sdk")]
        ),
        .executableTarget(
            name: "tle",
            dependencies: [
                "TLEModels", "TLEMetadata", "TLEExtraction", "TLEStore", "TLELibrary", "TLEMCP", "TLEVision",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "TLEMetadataTests", dependencies: ["TLEMetadata"]),
        .testTarget(name: "TLEExtractionTests", dependencies: ["TLEExtraction"]),
        .testTarget(name: "TLEStoreTests", dependencies: ["TLEStore"]),
        .testTarget(name: "TLELibraryTests", dependencies: ["TLELibrary", "TLEStore", "TLEModels", "TLEVision"]),
        .testTarget(name: "TLEVisionTests", dependencies: ["TLEVision", "TLEModels"]),
        .testTarget(name: "TLEMCPTests", dependencies: ["TLEMCP", "TLEStore"]),
    ]
)

// swift-tools-version: 6.0
//
// Travel Location Extractor: the SwiftUI app.
//
//   AppCore                  AppModel (state + actions), settings, shared helpers
//   MapFeature               map, markers, route, filters, year stats
//   GalleryFeature           place panel, thumbnails, Quick Look, video playback
//   LibraryFeature           folders sidebar, scan progress, settings, import/export UI
//   MomentsFeature           natural-language search results: thumbnails, moment player
//   RecapFeature             year recap poster (render + export PNG/PDF)
//   PostcardFeature          V2 Postcard workspace (library grid, detail, map, trips)
//   TravelLocationExtractor  the executable: window, layout, menus
//
// Build a signed .app with ../Scripts/build_app.sh, or open this Package.swift in Xcode to run.

import PackageDescription

let package = Package(
    name: "TravelLocationExtractorApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TravelLocationExtractor", targets: ["TravelLocationExtractor"]),
    ],
    dependencies: [
        .package(path: "../TLECore"),
    ],
    targets: [
        .target(
            name: "AppCore",
            dependencies: [
                .product(name: "TLEModels", package: "TLECore"),
                .product(name: "TLEStore", package: "TLECore"),
                .product(name: "TLELibrary", package: "TLECore"),
                .product(name: "TLEVision", package: "TLECore"),
            ],
            resources: [.copy("Resources/BuyMeACoffeeQR.png"), .copy("Resources/upiQR.PNG")]
        ),
        .target(name: "MomentsFeature", dependencies: ["AppCore", .product(name: "TLEModels", package: "TLECore")]),
        .target(name: "MapFeature", dependencies: ["AppCore", "MomentsFeature", .product(name: "TLEModels", package: "TLECore")]),
        .target(name: "GalleryFeature", dependencies: ["AppCore", .product(name: "TLEModels", package: "TLECore")]),
        .target(name: "LibraryFeature", dependencies: ["AppCore", .product(name: "TLEModels", package: "TLECore"), .product(name: "TLELibrary", package: "TLECore"), .product(name: "TLEVision", package: "TLECore")]),
        .target(name: "RecapFeature", dependencies: ["AppCore", .product(name: "TLEModels", package: "TLECore")]),
        .target(
            name: "PostcardFeature",
            dependencies: [
                "AppCore",
                "LibraryFeature",
                "MapFeature",
                "GalleryFeature",
                "RecapFeature",
                "MomentsFeature",
                .product(name: "TLEModels", package: "TLECore"),
                .product(name: "TLELibrary", package: "TLECore"),
                .product(name: "TLEStore", package: "TLECore"),
                .product(name: "TLEVision", package: "TLECore"),
            ]
        ),
        .executableTarget(
            name: "TravelLocationExtractor",
            dependencies: ["AppCore", "MapFeature", "GalleryFeature", "LibraryFeature", "RecapFeature", "MomentsFeature", "PostcardFeature"]
        ),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore", "MapFeature", .product(name: "TLEStore", package: "TLECore")]),
    ]
)

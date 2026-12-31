// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "WorkshopWallpaperBridge",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WorkshopWallpaperCore", targets: ["WorkshopWallpaperCore"]),
        .executable(name: "WorkshopWallpaperBridge", targets: ["WorkshopWallpaperBridgeApp"]),
        .executable(name: "wwbctl", targets: ["wwbctl"])
    ],
    targets: [
        .target(name: "WorkshopWallpaperCore"),
        // The FreeType Project's own files, without the parts for kinds of fonts that scenes do not have.
        .target(
            name: "FreeType",
            exclude: ["LICENSE.txt"],
            sources: ["src/base/ftbase.c", "src/base/ftsystem.c", "src/base/ftinit.c", "src/base/ftdebug.c", "src/base/ftbitmap.c", "src/base/ftmm.c", "src/autofit/autofit.c", "src/truetype/truetype.c", "src/cff/cff.c",
                      "src/psaux/psaux.c", "src/pshinter/pshinter.c", "src/psnames/psnames.c", "src/sfnt/sfnt.c", "src/smooth/smooth.c"],
            cSettings: [.define("FT2_BUILD_LIBRARY")]
        ),
        // Viktor Chlumsky's msdfgen, only its core.
        .target(name: "LetterFields", exclude: ["LICENSE.txt"], cxxSettings: [.define("MSDFGEN_PUBLIC", to: ""), .define("MSDFGEN_USE_CPP11")]),
        .executableTarget(
            name: "WorkshopWallpaperBridgeApp",
            dependencies: ["WorkshopWallpaperCore", "FreeType", "LetterFields"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "wwbctl",
            dependencies: ["WorkshopWallpaperCore"]
        ),
        .testTarget(
            name: "WorkshopWallpaperCoreTests",
            dependencies: ["WorkshopWallpaperCore"]
        ),
        .testTarget(
            name: "WorkshopWallpaperBridgeAppTests",
            dependencies: ["WorkshopWallpaperBridgeApp"]
        )
    ],
    cxxLanguageStandard: .cxx17
)

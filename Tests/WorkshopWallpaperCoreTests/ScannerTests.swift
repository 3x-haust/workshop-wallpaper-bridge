import Foundation
import XCTest
@testable import WorkshopWallpaperCore

final class ScannerTests: XCTestCase {
    func testScanDiscoversPlayableVideoWhenWorkshopFolderContainsProjectJson() throws {
        // Given
        let root = try Fixture.makeWorkshopRoot()
        let project = root.appending(path: "123456")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Rain Loop","file":"rain.mp4","type":"video"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        FileManager.default.createFile(atPath: project.appending(path: "rain.mp4").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        XCTAssertEqual(result.assets.count, 1)
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.id, "123456")
        XCTAssertEqual(asset.title, "Rain Loop")
        XCTAssertEqual(asset.kind, .video)
        XCTAssertEqual(asset.supportStatus, .playable)
        XCTAssertEqual(asset.source, .localSteamWorkshop)
        XCTAssertEqual(asset.redistributionAllowed, false)
    }

    func testScanReadsDateAddedAndSortsNewestFirst() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        try Fixture.project(
            root: root,
            id: "100",
            metadata: #"{"title":"Older","file":"older.mp4"}"#,
            file: "older.mp4"
        )
        try Fixture.project(
            root: root,
            id: "200",
            metadata: #"{"title":"Newer","file":"newer.mp4"}"#,
            file: "newer.mp4"
        )
        let older = root.appending(path: "100")
        let newer = root.appending(path: "200")
        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_086_400)
        try FileManager.default.setAttributes([.modificationDate: olderDate], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: newerDate], ofItemAtPath: newer.path)

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        XCTAssertEqual(result.assets.map(\.id), ["200", "100"])
        XCTAssertNotNil(result.assets[0].dateAdded)
        XCTAssertNotNil(result.assets[1].dateAdded)
    }

    func testScanClassifiesWebImageAndSceneProjects() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        try Fixture.project(
            root: root,
            id: "web",
            metadata: #"{"title":"Clock","file":"index.html"}"#,
            file: "index.html"
        )
        try Fixture.project(
            root: root,
            id: "image",
            metadata: #"{"title":"Poster","file":"poster.png"}"#,
            file: "poster.png"
        )
        try Fixture.project(
            root: root,
            id: "scene",
            metadata: #"{"title":"Particles","file":"scene.pkg"}"#,
            file: "scene.pkg"
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let supportByKind = Dictionary(uniqueKeysWithValues: result.assets.map { ($0.kind, $0.supportStatus) })
        XCTAssertEqual(supportByKind[.image], .playable)
        XCTAssertEqual(supportByKind[.scene], .unsupported)
        XCTAssertEqual(supportByKind[.web], .playable)
    }

    func testScanReportsMalformedProjectJsonWithoutThrowing() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "broken")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "{bad json".write(to: project.appending(path: "project.json"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: project.appending(path: "clip.mp4").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        XCTAssertEqual(result.assets.count, 1)
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .video)
        XCTAssertTrue(asset.issues.contains { $0.code == "malformed_project_json" })
    }

    func testScanDoesNotUsePreviewImageAsSceneEntrypointWhenProjectFileIsMissing() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "scene-preview")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Scene Preview"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: #"{"objects":[{"image":"models/background.json"},{"particle":"particles/leaves.json"}]}"#,
            extraEntries: [(path: "materials/background.tex", data: Data([1, 2, 3]))]
        )
        FileManager.default.createFile(atPath: project.appending(path: "preview.jpg").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .unsupported)
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.entrypoint)).lastPathComponent, "scene.pkg")
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.thumbnail)).lastPathComponent, "preview.jpg")
        XCTAssertTrue(asset.issues.contains { $0.code == "scene_package_detected" })
        XCTAssertTrue(asset.issues.contains { $0.code == "scene_renderer_limited" })
    }

    func testScanFindsScenesByTheFileTheirProjectNames() throws {
        let root = try Fixture.makeTempDirectory()
        let scene = #"{"objects":[{"id":1,"image":"models/background.json"}]}"#
        for (name, file) in [("packed", "gifscene.json"), ("folder", "scene.json")] {
            let project = root.appending(path: name)
            try FileManager.default.createDirectory(at: project.appending(path: "materials"), withIntermediateDirectories: true)
            try #"{"title":"T","type":"scene","file":"\#(file)"}"#.write(to: project.appending(path: "project.json"), atomically: true, encoding: .utf8)
            // Not what the wallpaper is, only something it uses.
            try Data([0]).write(to: project.appending(path: "materials/part.mp4"))
        }
        try Fixture.writeScenePackage(to: root.appending(path: "packed/gifscene.pkg"), sceneJSON: scene, extraEntries: [])
        try scene.write(to: root.appending(path: "folder/scene.json"), atomically: true, encoding: .utf8)
        let assets = try WallpaperScanner().scan(root: root).assets.sorted { $0.id < $1.id }
        XCTAssertEqual(assets.map(\.kind), [.scene, .scene])
        XCTAssertEqual(assets.map { URL(filePath: $0.entrypoint ?? "").lastPathComponent }, ["scene.json", "gifscene.pkg"])
        let package = try ScenePackageReader().read(url: root.appending(path: "folder/scene.json"))
        XCTAssertEqual(package.data(forPath: "materials/part.mp4"), Data([0])); XCTAssertEqual(package.data(forPath: "scene.json"), Data(scene.utf8))
    }

    func testScanMarksRenderableSceneAsPlayable() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "renderable-scene")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Renderable Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        let png = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lz8KWwAAAABJRU5ErkJggg=="
        )!
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: """
            {
              "objects": [
                {
                  "image": "models/background.json",
                  "origin": "960 540 0",
                  "size": "1920 1080"
                }
              ]
            }
            """,
            extraEntries: [
                (path: "models/background.json", data: Data(#"{"material":"materials/background.json"}"#.utf8)),
                (path: "materials/background.json", data: Data(#"{"passes":[{"textures":["background"]}]}"#.utf8)),
                (path: "materials/background.tex", data: Fixture.texData(width: 1, height: 1, imageData: png))
            ]
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .playable)
    }

    func testLargeEmbeddedVideoIsStillAVideo() throws {
        var video = Fixture.texData(width: 4, height: 2, imageFormat: -1,
                                    imageData: Data([0, 0, 0, 20]) + Data("ftypisom".utf8) + Data(count: 80 * 1024 * 1024))
        video.replaceSubrange(22..<26, with: [0x22, 0, 0, 0])
        XCTAssertTrue(try SceneTextureDecoder().isEngineVideoTexture(data: video))
    }

    func testScanAllowsEmbeddedVideoScenePreparationWithoutClaimingNativePlayback() throws {
        let root = try Fixture.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "video-scene")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Video Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"), atomically: true, encoding: .utf8)
        let movieHeader = Data([0, 0, 0, 20]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 8)
        var video = Fixture.texData(width: 4, height: 2, imageFormat: -1, imageData: movieHeader)
        video.replaceSubrange(22..<26, with: [0x23, 0, 0, 0])
        let scene = project.appending(path: "scene.pkg")
        func writePackage(_ texture: Data) throws {
            try Fixture.writeScenePackage(to: scene,
                sceneJSON: #"{"objects":[{"id":1,"image":"models/background.json","size":"4 2"}]}"#,
                extraEntries: [
                    (path: "models/background.json", data: Data(#"{"material":"materials/background.json"}"#.utf8)),
                    (path: "materials/background.json", data: Data(#"{"passes":[{"textures":["background"]}]}"#.utf8)),
                    (path: "materials/background.tex", data: texture)
                ])
        }
        try writePackage(video)

        XCTAssertFalse(SceneRenderPlanBuilder().canBuild(url: scene), "Native decoding must still reject embedded video")
        let asset = try XCTUnwrap(WallpaperScanner().scan(root: root).assets.first)
        XCTAssertEqual(asset.supportStatus, .playable, "A bounded embedded movie can be prepared by the external engine")
        let store = LibraryStore(root: root.appending(path: "library"))
        _ = try store.importAsset(asset)
        XCTAssertEqual(try store.load().assets.first?.supportStatus, .playable)

        try writePackage(Data(video.dropLast()))
        XCTAssertEqual(try WallpaperScanner().scan(root: project).assets.first?.supportStatus, .unsupported)
        var notMovie = video
        notMovie.replaceSubrange((notMovie.count - 16)..<(notMovie.count - 12), with: Data("junk".utf8))
        try writePackage(notMovie)
        XCTAssertEqual(try WallpaperScanner().scan(root: project).assets.first?.supportStatus, .unsupported)
        for (offset, bytes) in [
            (0, [UInt8]("BADV".utf8)),
            (22, [UInt8(0x63), 0, 0, 0]),
            (26, [UInt8(0), 0, 1, 0]),
            (55, [UInt8(2), 0, 0, 0]),
            (63, [UInt8(2), 0, 0, 0]),
            (75, [UInt8(1), 0, 0, 0]),
            (83, [UInt8(0), 0, 0, 5])
        ] {
            var invalid = video
            invalid.replaceSubrange(offset..<(offset + 4), with: bytes)
            try writePackage(invalid)
            XCTAssertEqual(try WallpaperScanner().scan(root: project).assets.first?.supportStatus, .unsupported,
                           "Invalid video texture header at offset \(offset) must not enable playback")
        }
    }

    func testScenesOfModelsOrParticlesArePlayableWhenTheirFilesAreThere() throws {
        let root = try Fixture.makeWorkshopRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Fixture.project(root: root, id: "models", metadata: #"{"title":"Models","file":"scene.json","type":"scene"}"#, file: "scene.pkg")
        let project = root.appending(path: "models")
        func status(_ object: String, _ files: [(path: String, data: Data)]) throws -> SupportStatus? {
            try Fixture.writeScenePackage(to: project.appending(path: "scene.pkg"), sceneJSON: #"{"camera":{"eye":"0 0 5"},"objects":[\#(object)]}"#, extraEntries: files)
            return try WallpaperScanner().scan(root: project).assets.first?.supportStatus
        }
        XCTAssertEqual(try status(#"{"id":1,"model":"models/a.mdl"}"#, [("models/a.mdl", Data("MDLV0023".utf8))]), .playable)
        XCTAssertEqual(try status(#"{"id":1,"model":"models/a.mdl"}"#, []), .unsupported)
        XCTAssertEqual(try status(#"{"id":1,"particle":"particles/a.json"}"#, [("particles/a.json", Data(#"{"emitter":[]}"#.utf8))]), .playable)
        XCTAssertEqual(try status(#"{"id":1,"particle":"particles/a.json"}"#, [("particles/a.json", Data("broken".utf8))]), .unsupported)
        XCTAssertEqual(try status(#"{"id":1,"light":"lpoint"}"#, []), .unsupported)
    }

    func testScanMarksTextOnlySceneAsPlayable() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "text-only-scene")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Text Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: #"{"objects":[{"text":{"value":"HELLO"},"size":"320 120"}]}"#
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .playable)
        XCTAssertTrue(asset.issues.contains { $0.code == "scene_package_detected" })
        XCTAssertTrue(asset.issues.contains { $0.code == "scene_renderer_limited" })
    }

    func testScanMarksMixedTextAndBrokenImageSceneAsPlayable() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "mixed-scene")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Mixed Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: #"{"objects":[{"text":{"value":"CLOCK"}},{"image":"models/background.json"}]}"#,
            extraEntries: [
                (path: "models/background.json", data: Data(#"{"material":"materials/background.json"}"#.utf8)),
                (path: "materials/background.json", data: Data(#"{"passes":[{"textures":["background"]}]}"#.utf8)),
                (path: "materials/background.tex", data: Data([1, 2, 3]))
            ]
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .playable)
    }

    func testScanKeepsSceneUnsupportedWhenTextureCannotDecode() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "broken-scene-texture")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Broken Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: """
            {
              "objects": [
                {
                  "image": "models/background.json",
                  "origin": "960 540 0",
                  "size": "1920 1080"
                }
              ]
            }
            """,
            extraEntries: [
                (path: "models/background.json", data: Data(#"{"material":"materials/background.json"}"#.utf8)),
                (path: "materials/background.json", data: Data(#"{"passes":[{"textures":["background"]}]}"#.utf8)),
                (path: "materials/background.tex", data: Data([1, 2, 3]))
            ]
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .unsupported)
    }

    func testScanKeepsEffectOnlySceneUnsupported() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "effect-only-scene")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Effect Scene","file":"scene.pkg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        try Fixture.writeScenePackage(
            to: project.appending(path: "scene.pkg"),
            sceneJSON: """
            {
              "objects": [
                {
                  "image": "models/util/composelayer.json",
                  "effects": [{"file": "effects/waterripple/effect.json"}]
                }
              ]
            }
            """
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .scene)
        XCTAssertEqual(asset.supportStatus, .unsupported)
    }

    func testScanPrefersRealVideoOverPreviewImageWhenProjectFileIsMissing() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "video-preview")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Video Preview"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        FileManager.default.createFile(atPath: project.appending(path: "clip.mp4").path, contents: Data())
        FileManager.default.createFile(atPath: project.appending(path: "preview.jpg").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .video)
        XCTAssertEqual(asset.supportStatus, .playable)
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.entrypoint)).lastPathComponent, "clip.mp4")
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.thumbnail)).lastPathComponent, "preview.jpg")
    }

    func testScanUsesExplicitImageFileAsPlayableEntrypoint() throws {
        // Given
        let root = try Fixture.makeTempDirectory()
        let project = root.appending(path: "explicit-image")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Poster","file":"poster.jpg","preview":"preview.jpg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        FileManager.default.createFile(atPath: project.appending(path: "poster.jpg").path, contents: Data())
        FileManager.default.createFile(atPath: project.appending(path: "preview.jpg").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.kind, .image)
        XCTAssertEqual(asset.supportStatus, .playable)
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.entrypoint)).lastPathComponent, "poster.jpg")
        XCTAssertEqual(URL(filePath: try XCTUnwrap(asset.thumbnail)).lastPathComponent, "preview.jpg")
    }

    func testScanRejectsMetadataPathsOutsideProjectDirectory() throws {
        // Given
        let parent = try Fixture.makeTempDirectory()
        let root = parent.appending(path: "root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let project = root.appending(path: "path-escape")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{"title":"Escape","file":"../../outside.mp4","preview":"../../outside.jpg"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )
        FileManager.default.createFile(atPath: parent.appending(path: "outside.mp4").path, contents: Data())
        FileManager.default.createFile(atPath: parent.appending(path: "outside.jpg").path, contents: Data())

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertNil(asset.entrypoint)
        XCTAssertNil(asset.thumbnail)
        XCTAssertEqual(asset.kind, .unknown)
        XCTAssertEqual(asset.supportStatus, .unsupported)
        XCTAssertTrue(asset.issues.contains { $0.code == "no_supported_entrypoint" })
    }

    func testScanRejectsSymlinkEntrypointOutsideProjectDirectory() throws {
        // Given
        let parent = try Fixture.makeTempDirectory()
        let root = parent.appending(path: "root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let project = root.appending(path: "symlink-escape")
        let outside = parent.appending(path: "outside.mp4")
        let symlink = project.appending(path: "clip.mp4")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: outside.path, contents: Data())
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)
        try #"{"title":"Symlink","file":"clip.mp4"}"#.write(
            to: project.appending(path: "project.json"),
            atomically: true,
            encoding: .utf8
        )

        // When
        let result = try WallpaperScanner().scan(root: root)

        // Then
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertNil(asset.entrypoint)
        XCTAssertEqual(asset.kind, .unknown)
        XCTAssertEqual(asset.supportStatus, .unsupported)
    }
}

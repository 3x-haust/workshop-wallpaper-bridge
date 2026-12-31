import AppKit
import Foundation
import XCTest
@testable import WorkshopWallpaperBridgeApp
import WorkshopWallpaperCore

@MainActor
final class SystemWallpaperModeTests: XCTestCase {
    private let display = "11111111-2222-3333-4444-555555555555"
    private let root = FileManager.default.temporaryDirectory.appending(path: "wwb-system-wallpaper-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSelectingTakesTheDisplayAndKeepsTheScreenSaver() throws {
        let choice = SystemWallpaperStore.Choice(choiceID: UUID().uuidString, resourceURL: URL(filePath: "/tmp/v.mp4"))
        let updated = try SystemWallpaperStore.selecting(
            [display: choice], in: sharedImageStore(), connectedDisplayIDs: [display], mainDisplayID: display
        )
        XCTAssertEqual(SystemWallpaperStore.providedDisplays(in: updated), [display: choice.choiceID])
        let shared = try XCTUnwrap(updated["AllSpacesAndDisplays"] as? [String: Any])
        XCTAssertNil(shared["Desktop"])
        XCTAssertNotNil(shared["Idle"], "the screen saver stays")
        XCTAssertTrue(SystemWallpaperStore.usesProvider(updated))
        XCTAssertNoThrow(try SystemWallpaperStore.decode(SystemWallpaperStore.encode(updated)))
    }

    func testRestoringAllPutsTheSharedDesktopBack() throws {
        let original = sharedImageStore()
        let choice = SystemWallpaperStore.Choice(choiceID: UUID().uuidString, resourceURL: URL(filePath: "/tmp/v.mp4"))
        let updated = try SystemWallpaperStore.selecting(
            [display: choice], in: original, connectedDisplayIDs: [display], mainDisplayID: display
        )
        let restored = SystemWallpaperStore.restoringAll(from: original, in: updated)
        XCTAssertFalse(SystemWallpaperStore.usesProvider(restored))
        let shared = try XCTUnwrap(restored["AllSpacesAndDisplays"] as? [String: Any])
        XCTAssertEqual((shared["Desktop"] as? [String: Any])?["Content"] as? [String: String], ["image": "old.png"])
    }

    func testPublishClonesTheVideoOnceUnderAStableChoice() throws {
        let video = root.appending(path: "clip.mp4")
        try Data(repeating: 7, count: 64).write(to: video)
        let library = SystemWallpaperExtensionLibrary(documentsURL: root.appending(path: "Documents"))
        let first = try library.publish(videoURL: video, assetID: "123", title: "Clip")
        XCTAssertEqual(first.choiceID, SystemWallpaperExtensionLibrary.choiceID(forAssetID: "123"))
        XCTAssertNotNil(UUID(uuidString: first.choiceID))
        XCTAssertEqual(try Data(contentsOf: first.resourceURL), try Data(contentsOf: video))
        let metadata = first.resourceURL.deletingLastPathComponent().appending(path: "metadata.json")
        let entry = try JSONDecoder().decode(SystemWallpaperExtensionLibrary.Entry.self, from: Data(contentsOf: metadata))
        XCTAssertEqual(entry.id, first.choiceID)
        XCTAssertEqual(entry.filename, "wallpaper.mp4")

        let copied = try FileManager.default.attributesOfItem(atPath: first.resourceURL.path)[.modificationDate] as? Date
        _ = try library.publish(videoURL: video, assetID: "123", title: "Clip")
        let again = try FileManager.default.attributesOfItem(atPath: first.resourceURL.path)[.modificationDate] as? Date
        XCTAssertEqual(copied, again, "an unchanged video isn't copied again")

        library.prune(keeping: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.resourceURL.path))
    }

    func testApplyHandsTheDisplayToTheExtensionAndRestoreGivesItBack() async throws {
        let storeURL = root.appending(path: "Index.plist")
        let originalData = try SystemWallpaperStore.encode(sharedImageStore())
        try originalData.write(to: storeURL)
        let documents = root.appending(path: "Documents")
        let library = SystemWallpaperExtensionLibrary(documentsURL: documents)
        let video = root.appending(path: "clip.mp4")
        try Data(repeating: 1, count: 16).write(to: video)
        var restarts = 0
        let mode = SystemWallpaperMode(
            library: library,
            storeURL: storeURL,
            backupURL: root.appending(path: "backup/Index.plist"),
            restartAgent: {
                restarts += 1
                // WallpaperAgent starts the extension, which reports what it draws.
                let store = try SystemWallpaperStore.decode(Data(contentsOf: storeURL))
                let contexts = SystemWallpaperStore.providedDisplays(in: store).values.map {
                    ["displayID": 7, "videoID": $0, "isPreview": false] as [String: Any]
                }
                let state: [String: Any] = ["processID": 1, "isActive": true, "contexts": contexts]
                try JSONSerialization.data(withJSONObject: state).write(to: library.stateURL)
            },
            resolveVideo: { _ in video },
            displayNumbers: { [self.display: 7] }
        )

        let served = try await mode.apply([display: asset()])
        XCTAssertEqual(served, [display])
        XCTAssertEqual(restarts, 1)
        let store = try SystemWallpaperStore.decode(Data(contentsOf: storeURL))
        XCTAssertEqual(SystemWallpaperStore.providedDisplays(in: store)[display],
                       SystemWallpaperExtensionLibrary.choiceID(forAssetID: "a1"))

        // Playing the same wallpaper again needs no store change or restart.
        _ = try await mode.apply([display: asset()])
        XCTAssertEqual(restarts, 1)

        try mode.restore()
        XCTAssertEqual(restarts, 2)
        let restored = try SystemWallpaperStore.decode(Data(contentsOf: storeURL))
        XCTAssertFalse(SystemWallpaperStore.usesProvider(restored))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "backup/Index.plist").path))
    }

    func testStillsTakeEveryDesktopOfTheirDisplayAndGiveThemBack() throws {
        let storeURL = root.appending(path: "Index.plist"), space = "A"
        let old: [String: Any] = ["Linked": ["Content": ["Choices": [["Provider": "default"]]]], "Type": "linked"]
        var original = sharedImageStore()
        original["Spaces"] = [space: ["Default": old, "Displays": [display: old]]]
        try SystemWallpaperStore.encode(original).write(to: storeURL)
        var restarts = 0
        let mode = SystemWallpaperMode(
            library: SystemWallpaperExtensionLibrary(documentsURL: root.appending(path: "Documents")), storeURL: storeURL,
            backupURL: root.appending(path: "backup/Index.plist"), restartAgent: { restarts += 1 }, displayNumbers: { [self.display: 7] }
        )
        let folder = root.appending(path: "WorkshopWallpaperBridge/DesktopPictures")
        try mode.show([display: folder.appending(path: "one.jpg")])
        try mode.show([display: folder.appending(path: "one.jpg")])
        XCTAssertEqual(restarts, 1, "The same picture again changes nothing")
        try mode.show([display: folder.appending(path: "two.jpg")])
        XCTAssertEqual(mode.shownPictures(), [display: "two.jpg"])
        func desktop() throws -> [String: Any] {
            let store = try SystemWallpaperStore.decode(Data(contentsOf: storeURL))
            let node = (store["Spaces"] as? [String: Any])?[space] as? [String: Any]
            return try XCTUnwrap((node?["Displays"] as? [String: Any])?[display] as? [String: Any])
        }
        XCTAssertEqual(SystemWallpaperStore.choiceID(in: try desktop()), "two.jpg")
        XCTAssertNotNil(try desktop()["Idle"], "the screen saver stays")
        try mode.restore()
        XCTAssertEqual(mode.shownPictures(), [:])
        XCTAssertEqual(try desktop() as NSDictionary, old as NSDictionary)
    }

    func testOnlyABrightMenuBarIsShaded() throws {
        func picture(_ level: CGFloat) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
            return try XCTUnwrap(context.makeImage())
        }
        func level(_ image: CGImage, _ row: Int) throws -> Int { Int(try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 80, y: row)).redComponent * 255) }
        let bright = try XCTUnwrap(DesktopPicture.shaded(picture(1), menuBar: 0.05))
        XCTAssertEqual(try level(bright, 2), 130, accuracy: 3)
        XCTAssertEqual(try level(bright, 40), 255, "The rest stays as it is")
        XCTAssertEqual(try level(XCTUnwrap(DesktopPicture.shaded(picture(0.3), menuBar: 0.05)), 2), 76, accuracy: 2)
    }

    func testStageManagersEdgeHasNoColorOfTheWallpaper() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1728, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0.4, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1728, height: 20))
        let orange = try XCTUnwrap(context.makeImage())
        func color(_ strip: DesktopPicture.Strip?, _ x: Int) throws -> [Int] {
            let image = try XCTUnwrap(DesktopPicture.shaded(orange, strip: strip, width: 1728))
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: x, y: 10))
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        XCTAssertEqual(try color(.left, 100), [38, 38, 38])
        XCTAssertEqual(try color(.left, 800), [255, 102, 0])
        XCTAssertEqual(try color(.right, 1700), [38, 38, 38])
        XCTAssertEqual(try color(.right, 100), [255, 102, 0])
        XCTAssertEqual(try color(nil, 100), [255, 102, 0])

        XCTAssertNil(DesktopPicture.strip(stageManager: [:], dock: nil))
        XCTAssertEqual(DesktopPicture.strip(stageManager: ["GloballyEnabled": true, "AutoHide": false], dock: ["orientation": "right"]), .left)
        XCTAssertEqual(DesktopPicture.strip(stageManager: ["GloballyEnabled": true], dock: ["orientation": "left"]), .right)
        XCTAssertNil(DesktopPicture.strip(stageManager: ["GloballyEnabled": true, "AutoHide": true], dock: nil))
    }

    func testRestoreLeavesAStoreTheUserChangedAlone() throws {
        let storeURL = root.appending(path: "Index.plist")
        let userData = try SystemWallpaperStore.encode(sharedImageStore())
        try userData.write(to: storeURL)
        var restarts = 0
        let mode = SystemWallpaperMode(
            library: SystemWallpaperExtensionLibrary(documentsURL: root.appending(path: "Documents")),
            storeURL: storeURL,
            backupURL: root.appending(path: "backup/Index.plist"),
            restartAgent: { restarts += 1 }
        )
        try mode.restore()
        XCTAssertEqual(restarts, 0)
        XCTAssertEqual(try Data(contentsOf: storeURL), userData)
    }

    private func sharedImageStore() -> [String: Any] {
        [
            "AllSpacesAndDisplays": [
                "Desktop": ["Content": ["image": "old.png"]],
                "Idle": ["Content": ["saver": "aerial"]],
                "Type": "linked"
            ] as [String: Any],
            "SystemDefault": ["Type": "idle"],
            "Displays": [String: Any](),
            "Spaces": [String: Any]()
        ]
    }

    private func asset() -> WallpaperAsset {
        WallpaperAsset(
            id: "a1", title: "Clip", kind: .video, supportStatus: .playable, source: .localSteamWorkshop,
            projectDirectory: root.path, entrypoint: root.appending(path: "clip.mp4").path, thumbnail: nil,
            workshopId: nil, redistributionAllowed: false, issues: []
        )
    }
}

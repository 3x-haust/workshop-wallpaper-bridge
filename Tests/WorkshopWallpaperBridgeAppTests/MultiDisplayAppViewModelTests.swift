import Foundation
import XCTest
@testable import WorkshopWallpaperBridgeApp
import WorkshopWallpaperCore

@MainActor
final class MultiDisplayAppViewModelTests: XCTestCase {
    func testChangingAndStoppingSecondDisplayLeavesFirstDisplayPlayingUnchanged() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        play("first", on: "A", model: model)
        model.applySelectedDisplayMode(.fill)
        let firstAssignment = try XCTUnwrap(model.displayAssignments["A"])

        play("second", on: "B", model: model)
        model.applySelectedDisplayMode(.fit)
        model.stopSelectedPlayback()

        XCTAssertEqual(model.displayAssignments["A"], firstAssignment)
        XCTAssertEqual(fixture.player.activeAssignments["A"], firstAssignment)
        XCTAssertEqual(model.displayAssignments["B"], assignment("second", mode: .fit, playing: false))
        XCTAssertNil(fixture.player.activeAssignments["B"])
        XCTAssertEqual(fixture.player.stopTargets, [["B"]])
        XCTAssertEqual(fixture.player.playCalls.map(\.displayIDs), [["A"], ["B"]])
        XCTAssertEqual(fixture.player.modeCalls.last, .init(mode: .fit, displayIDs: ["B"]))
        XCTAssertEqual(try savedAssignments(fixture.defaults), model.displayAssignments)
        XCTAssertEqual(fixture.player.globalStopCount, 0)
    }

    func testLookingAtADisplayDoesNotStopTheWallpaperFromLastTime() throws {
        let first = try makeFixture()
        play("first", on: "A", model: first.model)
        let player = MultiDisplayPlayerSpy()
        player.defersReadiness = true
        let model = makeModel(store: first.store, defaults: first.defaults, player: player)
        model.chooseDisplay()
        XCTAssertFalse(model.selectedDisplayID.isEmpty)
        for index in player.pendingRequests.indices { player.finish(index) }
        XCTAssertEqual(player.activeAssignments["A"]?.assetID, "first")
        XCTAssertEqual(model.displayAssignments["A"], assignment("first"))
    }

    func testAlignmentBelongsToTheWallpaperAndItsPresets() throws {
        let model = try makeFixture().model
        play("first", on: "A", model: model)
        let first = try XCTUnwrap(model.libraryAssets.first { $0.id == "first" })
        model.applySelectedDisplayMode(.center)
        model.savePreset(named: "centered", for: first)
        play("second", on: "A", model: model)
        XCTAssertEqual(model.displayAssignments["A"], assignment("second"))
        play("first", on: "A", model: model)
        XCTAssertEqual(model.displayAssignments["A"], assignment("first", mode: .center))

        model.resetAdjustments(for: first)
        XCTAssertEqual(model.selectedDisplayMode, .fill)
        model.applyPreset(try XCTUnwrap(model.presets["first"]?.first), to: first)
        XCTAssertEqual(model.selectedDisplayMode, .center)
    }

    func testCancellingBringsBackWhatAnEarlierArrangementShowed() throws {
        let fixture = try makeFixture()
        defer { WallpaperDisplay.arrangement = DisplayArrangement() }
        play("first", on: "B", model: fixture.model)
        var isJoined = false
        let model = AppViewModel(
            store: fixture.store, loginItemController: MultiDisplayLoginItemStub(), lockScreenAnimationController: MultiDisplayScreenSaverSpy(),
            wallpaperPlayer: fixture.player, userDefaults: fixture.defaults,
            displaysProvider: { [makeDisplay = makeDisplay] in isJoined ? [makeDisplay("AB")] : [makeDisplay("A"), makeDisplay("B")] }
        )
        model.startPlaylistTimer(false)
        model.beginBrowsing()
        isJoined = true
        model.setLayout(.clone)
        XCTAssertEqual(model.displayAssignments["AB"]?.assetID, "first")
        let calls = fixture.player.playCalls.count
        isJoined = false
        model.cancelBrowsing()
        XCTAssertEqual(fixture.player.playCalls.dropFirst(calls).map(\.displayIDs), [["B"]])
        XCTAssertEqual(model.displayAssignments["B"], assignment("first"))
    }

    func testSelectingDisplaysOnlyReadsTheirModesWithoutChangingPlaybackOrPreferences() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        play("first", on: "A", model: model)
        model.applySelectedDisplayMode(.fill)
        play("second", on: "B", model: model)
        model.applySelectedDisplayMode(.fit)
        let assignments = model.displayAssignments
        let saved = fixture.defaults.data(forKey: "displayWallpaperAssignments")
        let savedMode = fixture.defaults.string(forKey: "displayMode")
        let modeCalls = fixture.player.modeCalls
        let playCalls = fixture.player.playCalls

        model.selectedDisplayID = "A"
        XCTAssertEqual(model.selectedDisplayIDs, ["A"])
        XCTAssertEqual(model.selectedDisplayMode, .fill)
        model.selectedDisplayID = "B"
        XCTAssertEqual(model.selectedDisplayMode, .fit)
        model.selectedDisplayID = ""
        XCTAssertEqual(model.selectedDisplayIDs, ["A", "B"])
        XCTAssertNil(model.selectedDisplayMode)
        model.applySelectedDisplayMode(nil)

        XCTAssertEqual(model.connectedDisplays.map(\.id), ["A", "B"])
        XCTAssertEqual(model.displayAssignments, assignments)
        XCTAssertEqual(fixture.player.modeCalls, modeCalls)
        XCTAssertEqual(fixture.player.playCalls, playCalls)
        XCTAssertEqual(fixture.defaults.data(forKey: "displayWallpaperAssignments"), saved)
        XCTAssertEqual(fixture.defaults.string(forKey: "displayMode"), savedMode)
    }

    func testApplyingModeToAllConnectedDisplaysResolvesMixedModes() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fill)
        play("second", on: "B", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fit)
        fixture.model.selectedDisplayID = ""
        XCTAssertNil(fixture.model.selectedDisplayMode)

        fixture.model.applySelectedDisplayMode(.fill)

        XCTAssertEqual(fixture.model.selectedDisplayMode, .fill)
        XCTAssertEqual(fixture.model.displayAssignments["A"], assignment("first", mode: .fill))
        XCTAssertEqual(fixture.model.displayAssignments["B"], assignment("second", mode: .fill))
        XCTAssertEqual(fixture.player.modeCalls.last, .init(mode: .fill, displayIDs: ["A", "B"]))
        XCTAssertEqual(try savedAssignments(fixture.defaults), fixture.model.displayAssignments)
    }

    func testPlaylistOnFirstDisplayLeavesFixedSecondDisplayAloneAcrossRelaunch() throws {
        let fixture = try makeFixture()
        play("second", on: "B", model: fixture.model)
        usePlaylist(["first", "third"], on: "A", model: fixture.model)
        play("first", on: "A", model: fixture.model)
        let fixed = try XCTUnwrap(fixture.model.displayAssignments["B"])

        fixture.model.checkPlaylists(now: Date().addingTimeInterval(3601))
        XCTAssertEqual(fixture.model.displayAssignments["A"]?.assetID, "third")
        XCTAssertEqual(fixture.player.playCalls.last?.displayIDs, ["A"])
        XCTAssertEqual(fixture.model.displayAssignments["B"], fixed)

        let player = MultiDisplayPlayerSpy()
        let restored = makeModel(store: fixture.store, defaults: fixture.defaults, player: player)
        XCTAssertEqual(restored.displayPlaylists.mapValues(\.items), ["A": ["first", "third"]])
        XCTAssertEqual(player.activeAssignments.mapValues(\.assetID), ["A": "third", "B": "second"])
        restored.checkPlaylists(now: Date().addingTimeInterval(3601))
        XCTAssertEqual(player.activeAssignments.mapValues(\.assetID), ["A": "first", "B": "second"])
    }

    func testDisplaysSharingAPlaylistChangeTogetherUntilOneGetsItsOwn() throws {
        let fixture = try makeFixture()
        usePlaylist(["first", "second", "third"], on: "", model: fixture.model)
        play("first", on: "", model: fixture.model)
        fixture.model.checkPlaylists(now: Date().addingTimeInterval(3601))
        XCTAssertEqual(fixture.player.playCalls.last?.displayIDs, ["A", "B"])
        XCTAssertEqual(fixture.player.activeAssignments.mapValues(\.assetID), ["A": "second", "B": "second"])

        usePlaylist(["third", "first"], on: "B", model: fixture.model)
        XCTAssertNotEqual(fixture.model.displayPlaylists["A"]?.id, fixture.model.displayPlaylists["B"]?.id)
        XCTAssertEqual(fixture.model.displayPlaylists["A"]?.items, ["first", "second", "third"])
        fixture.model.checkPlaylists(now: Date().addingTimeInterval(7300))
        XCTAssertEqual(fixture.player.activeAssignments["A"]?.assetID, "third")
        XCTAssertNotEqual(fixture.player.playCalls.last?.displayIDs, ["A", "B"])
    }

    func testClearingOneDisplayStopsOnlyItsPlaylist() throws {
        let fixture = try makeFixture()
        usePlaylist(["first", "second"], on: "", model: fixture.model)
        play("first", on: "", model: fixture.model)
        fixture.model.selectedDisplayID = "B"

        fixture.model.stopSelectedPlayback()

        XCTAssertEqual(Set(fixture.model.displayPlaylists.keys), ["A"])
        fixture.model.checkPlaylists(now: Date().addingTimeInterval(3601))
        XCTAssertEqual(fixture.player.playCalls.last?.displayIDs, ["A"])
        XCTAssertEqual(fixture.model.displayAssignments["B"], assignment("first", playing: false))
    }

    func testPlaylistLeavesAlignmentToEachWallpaperAndKeepsTheSelection() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fill)
        play("first", on: "B", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fit)
        usePlaylist(["first", "second"], on: "", model: fixture.model)

        fixture.model.checkPlaylists(now: Date().addingTimeInterval(3601))

        XCTAssertEqual(fixture.player.activeAssignments, ["A": assignment("second", mode: .fill), "B": assignment("second", mode: .fill)])
        XCTAssertEqual(try savedAssignments(fixture.defaults), fixture.player.activeAssignments)
        XCTAssertEqual(fixture.model.selectedLibraryAssetId, "first")
    }

    func testCancelPutsBackEverythingChangedSinceTheWindowOpened() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        play("second", on: "B", model: fixture.model)
        usePlaylist(["first"], on: "A", model: fixture.model)
        let assignments = fixture.model.displayAssignments, playlists = fixture.model.displayPlaylists
        fixture.model.beginBrowsing()
        play("third", on: "A", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.stretch)
        fixture.model.updateAdjustments(for: fixture.model.libraryAssets[0]) { $0.speed = 20 }
        fixture.model.togglePlaylist("third")
        let calls = fixture.player.playCalls.count

        fixture.model.cancelBrowsing()

        XCTAssertEqual(fixture.model.displayAssignments, assignments)
        XCTAssertEqual(fixture.player.activeAssignments["A"]?.assetID, "first")
        XCTAssertEqual(fixture.player.playCalls.dropFirst(calls).map(\.displayIDs), [["A"]], "The unchanged display must not start over")
        XCTAssertEqual(fixture.model.displayPlaylists, playlists)
        XCTAssertEqual(fixture.model.adjustments(for: fixture.model.libraryAssets[0].id), WallpaperAdjustments())
        XCTAssertEqual(try savedAssignments(fixture.defaults), assignments)
        XCTAssertFalse(fixture.model.isBrowsing)
    }

    func testCancelClearsADisplayThatHadNoWallpaper() throws {
        let fixture = try makeFixture()
        fixture.model.beginBrowsing()
        play("first", on: "A", model: fixture.model)
        fixture.model.cancelBrowsing()
        XCTAssertNil(fixture.player.activeAssignments["A"])
        XCTAssertNotEqual(fixture.model.displayAssignments["A"]?.isPlaying, true)
    }

    func testAcceptedChoicesStayAfterTheWindowCloses() throws {
        let fixture = try makeFixture()
        fixture.model.beginBrowsing()
        play("first", on: "A", model: fixture.model)
        fixture.model.endBrowsing()
        fixture.model.cancelBrowsing()
        XCTAssertEqual(fixture.player.activeAssignments["A"]?.assetID, "first")
    }

    func testStoppedAndDisconnectedAssignmentsSurviveRelaunchWithoutRestartingStoppedDisplay() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fill)
        fixture.model.stopSelectedPlayback()
        play("second", on: "B", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.fit)
        let assignments = fixture.model.displayAssignments
        let player = MultiDisplayPlayerSpy()

        let disconnected = makeModel(
            store: fixture.store, defaults: fixture.defaults, player: player,
            displays: [makeDisplay("A")]
        )

        XCTAssertEqual(disconnected.connectedDisplays.map(\.id), ["A"])
        XCTAssertEqual(disconnected.displayAssignments, assignments)
        XCTAssertEqual(try savedAssignments(fixture.defaults), assignments)
        XCTAssertFalse(player.playCalls.contains { $0.displayIDs.contains("A") })
        let reconnectedPlayer = MultiDisplayPlayerSpy()
        let reconnected = makeModel(store: fixture.store, defaults: fixture.defaults, player: reconnectedPlayer)
        XCTAssertEqual(reconnected.displayAssignments, assignments)
        XCTAssertEqual(reconnectedPlayer.playCalls, [
            .init(assetID: "second", displayIDs: ["B"], mode: .fit)
        ])
        XCTAssertNil(reconnectedPlayer.activeAssignments["A"])
    }

    func testLegacyLastPlayedWallpaperMigratesToConnectedDisplayAssignments() throws {
        let store = try makeStore()
        let defaults = try makeUserDefaults()
        defaults.set("second", forKey: "lastPlayedAssetId")
        defaults.set(WallpaperDisplayMode.fill.rawValue, forKey: "displayMode")
        let player = MultiDisplayPlayerSpy()

        let model = makeModel(store: store, defaults: defaults, player: player)

        XCTAssertEqual(player.activeAssignments, [
            "A": assignment("second", mode: .fill), "B": assignment("second", mode: .fill)
        ])
        XCTAssertEqual(model.displayAssignments, [
            "A": assignment("second", mode: .fill), "B": assignment("second", mode: .fill)
        ])
        XCTAssertEqual(try savedAssignments(defaults), model.displayAssignments)
        XCTAssertTrue(model.displayPlaylists.isEmpty)
        XCTAssertEqual(player.activeAssignments, model.displayAssignments)
    }

    func testAnEarlierVersionsRotationBecomesAPlaylistOnce() throws {
        let store = try makeStore()
        let defaults = try makeUserDefaults()
        defaults.set(true, forKey: "rotationEnabled")
        defaults.set(900, forKey: "rotationInterval")
        defaults.set(["A"], forKey: "rotationDisplayIDs")
        let model = makeModel(store: store, defaults: defaults, player: MultiDisplayPlayerSpy())
        XCTAssertEqual(Set(model.displayPlaylists.keys), ["A"])
        let playlist = try XCTUnwrap(model.displayPlaylists["A"])
        XCTAssertEqual(Set(playlist.items), ["first", "second", "third"])
        XCTAssertEqual(playlist.options.timing, .timer)
        XCTAssertEqual(playlist.options.minutes, 15)
        XCTAssertFalse(playlist.options.isShuffled)

        let restored = makeModel(store: store, defaults: defaults, player: MultiDisplayPlayerSpy())
        XCTAssertEqual(restored.displayPlaylists, model.displayPlaylists)
    }

    func testAnEarlierVersionsIdlePlaylistDoesNotStartByItself() throws {
        let store = try makeStore()
        let defaults = try makeUserDefaults()
        defaults.set(try JSONEncoder().encode(["second", "first"]), forKey: "playlist")
        let player = MultiDisplayPlayerSpy()
        let model = makeModel(store: store, defaults: defaults, player: player)
        XCTAssertEqual(model.playlist, ["second", "first"])
        XCTAssertEqual(model.currentPlaylist.options.timing, .never)
        model.checkPlaylists(now: .distantFuture)
        XCTAssertLessThanOrEqual(player.playCalls.count, 1)
    }

    func testFailedManualPlaybackPreservesAssignmentsAndPlaylist() throws {
        let fixture = try makeFixture()
        usePlaylist(["first", "second"], on: "", model: fixture.model)
        play("first", on: "", model: fixture.model)
        let assignments = fixture.model.displayAssignments
        fixture.player.failingAssetIDs = ["third"]

        play("third", on: "B", model: fixture.model)

        XCTAssertEqual(fixture.model.status, "playback failed")
        XCTAssertEqual(fixture.model.displayAssignments, assignments)
        XCTAssertEqual(try savedAssignments(fixture.defaults), assignments)
        XCTAssertEqual(fixture.defaults.string(forKey: "lastPlayedAssetId"), "first")
        fixture.model.checkPlaylists(now: Date().addingTimeInterval(3601))
        XCTAssertEqual(fixture.player.activeAssignments, ["A": assignment("second"), "B": assignment("second")])
    }

    func testUnassignedDisplaysRememberModesBeforeFirstPlayAndAcrossRelaunch() throws {
        let fixture = try makeFixture()
        fixture.model.selectedDisplayID = "A"
        fixture.model.applySelectedDisplayMode(.fill)
        fixture.model.selectedDisplayID = "B"
        fixture.model.applySelectedDisplayMode(.fit)
        fixture.model.selectedDisplayID = "A"
        XCTAssertEqual(fixture.model.selectedDisplayMode, .fill)
        XCTAssertEqual(fixture.player.playCalls, [])

        let player = MultiDisplayPlayerSpy()
        let restored = makeModel(store: fixture.store, defaults: fixture.defaults, player: player)
        restored.selectedDisplayID = "A"
        XCTAssertEqual(restored.selectedDisplayMode, .fill)
        restored.selectedDisplayID = "B"
        XCTAssertEqual(restored.selectedDisplayMode, .fit)
        XCTAssertEqual(player.playCalls, [], "A saved display mode is not a playback assignment.")
        play("first", on: "A", model: restored)
        XCTAssertEqual(player.activeAssignments["A"], assignment("first", mode: .fill))
    }

    func testRelaunchRestoresGlobalScreenSaverAssetIndependentlyOfDisplayOrder() throws {
        let fixture = try makeFixture()
        let saver = MultiDisplayScreenSaverSpy()
        let model = makeModel(store: fixture.store, defaults: fixture.defaults, player: fixture.player, screenSaver: saver)
        play("second", on: "A", model: model)
        model.lockScreenAnimationEnabled = true
        play("third", on: "B", model: model)
        XCTAssertEqual(saver.updatedAssetIDs.last, "third")
        let restoredSaver = MultiDisplayScreenSaverSpy()

        let restored = makeModel(store: fixture.store, defaults: fixture.defaults,
            player: MultiDisplayPlayerSpy(), displays: [makeDisplay("B"), makeDisplay("A")], screenSaver: restoredSaver)

        XCTAssertEqual(restored.selectedLibraryAssetId, "third")
        XCTAssertEqual(restoredSaver.enabledAssetIDs, ["third"])
        XCTAssertEqual(restored.displayAssignments["A"]?.assetID, "second")
        XCTAssertEqual(restored.displayAssignments["B"]?.assetID, "third")
    }

    func testPlaylistUpdatesAndRemembersGlobalScreenSaverAsset() throws {
        let fixture = try makeFixture()
        let saver = MultiDisplayScreenSaverSpy()
        let model = makeModel(store: fixture.store, defaults: fixture.defaults, player: fixture.player, screenSaver: saver)
        play("first", on: "A", model: model)
        model.lockScreenAnimationEnabled = true
        usePlaylist(["first", "second"], on: "A", model: model)

        model.checkPlaylists(now: Date().addingTimeInterval(3601))

        XCTAssertEqual(saver.updatedAssetIDs.last, "second")
        XCTAssertEqual(fixture.defaults.string(forKey: "lastPlayedAssetId"), "second")
        model.handleSceneVideoRenderCompletion(assetId: "first")
        XCTAssertEqual(saver.updatedAssetIDs.last, "second", "A late render must not change the global active wallpaper.")
    }

    func testPendingFirstDisplaySurvivesSecondDisplaySelectionPlayFailureAndStop() throws {
        for action in ["select", "play", "fail", "stop"] {
            let fixture = try makeFixture()
            play("first", on: "A", model: fixture.model)
            fixture.player.defersReadiness = true
            play("second", on: "A", model: fixture.model)
            XCTAssertEqual(fixture.model.displayAssignments["A"]?.assetID, "first")
            fixture.model.selectedDisplayID = "B"
            switch action {
            case "play", "fail":
                play("third", on: "B", model: fixture.model)
                fixture.player.finish(1, failing: action == "fail")
            case "stop": fixture.model.stopSelectedPlayback()
            default: break
            }

            fixture.player.finish(0)

            XCTAssertEqual(fixture.model.displayAssignments["A"]?.assetID, "second", action)
            XCTAssertEqual(fixture.model.displayAssignments["B"]?.assetID, action == "play" ? "third" : nil, action)
            XCTAssertEqual(try savedAssignments(fixture.defaults), fixture.model.displayAssignments)
        }
    }

    func testPartialBatchReadinessCannotOverwriteNewerSecondDisplayWallpaper() throws {
        let fixture = try makeFixture()
        fixture.player.defersReadiness = true
        play("first", on: "", model: fixture.model)
        play("second", on: "B", model: fixture.model)
        fixture.player.finish(1)

        fixture.player.finish(0)

        XCTAssertEqual(fixture.model.displayAssignments["A"]?.assetID, "first")
        XCTAssertEqual(fixture.model.displayAssignments["B"]?.assetID, "second")
        XCTAssertEqual(fixture.defaults.string(forKey: "lastPlayedAssetId"), "second")
        XCTAssertEqual(try savedAssignments(fixture.defaults), fixture.model.displayAssignments)
    }

    func testFailedAsynchronousReplacementPreservesAssignmentsAndPreferences() throws {
        let fixture = try makeFixture()
        play("first", on: "", model: fixture.model)
        let assignments = fixture.model.displayAssignments
        fixture.player.defersReadiness = true
        play("third", on: "B", model: fixture.model)

        fixture.player.finish(0, failing: true)

        XCTAssertEqual(fixture.model.displayAssignments, assignments)
        XCTAssertEqual(try savedAssignments(fixture.defaults), assignments)
        XCTAssertEqual(fixture.defaults.string(forKey: "lastPlayedAssetId"), "first")
    }

    func testReadinessKeepsModeChosenWhilePreparingAndRejectsStaleCallbacks() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        fixture.player.defersReadiness = true
        play("second", on: "A", model: fixture.model)
        let stale = fixture.player.pendingRequests[0].completion
        play("third", on: "A", model: fixture.model)
        fixture.model.applySelectedDisplayMode(.stretch)

        stale(.success(["A"]))
        stale(.failure(MultiDisplayPlaybackError.failure))
        XCTAssertEqual(fixture.model.displayAssignments["A"], assignment("first", mode: .stretch))
        fixture.player.finish(1)

        XCTAssertEqual(fixture.model.displayAssignments["A"], assignment("third", mode: .stretch))
        XCTAssertEqual(fixture.player.activeAssignments["A"], assignment("third", mode: .stretch))
        XCTAssertEqual(try savedAssignments(fixture.defaults), fixture.model.displayAssignments)
    }

    func testChangingDisplayInvalidatesWorkshopIntentWithoutChangingSavedAssignments() throws {
        let fixture = try makeFixture()
        play("first", on: "A", model: fixture.model)
        let intent = fixture.model.beginApplicationIntent()
        let saved = fixture.defaults.data(forKey: "displayWallpaperAssignments")

        fixture.model.selectedDisplayID = "B"

        XCTAssertNotEqual(fixture.model.applicationIntentID, intent)
        XCTAssertEqual(fixture.defaults.data(forKey: "displayWallpaperAssignments"), saved)
        XCTAssertEqual(fixture.model.displayAssignments["A"], assignment("first"))
        XCTAssertNil(fixture.model.displayAssignments["B"])
    }

    private struct Fixture {
        let store: LibraryStore
        let defaults: UserDefaults
        let player: MultiDisplayPlayerSpy
        let model: AppViewModel
    }

    private func makeFixture() throws -> Fixture {
        let store = try makeStore()
        let defaults = try makeUserDefaults()
        let player = MultiDisplayPlayerSpy()
        return Fixture(store: store, defaults: defaults, player: player,
                       model: makeModel(store: store, defaults: defaults, player: player))
    }

    private func makeModel(
        store: LibraryStore, defaults: UserDefaults, player: MultiDisplayPlayerSpy,
        displays: [WallpaperDisplay]? = nil,
        screenSaver: LockScreenAnimationManaging = MultiDisplayScreenSaverSpy()
    ) -> AppViewModel {
        let connected = displays ?? [makeDisplay("A"), makeDisplay("B")]
        let model = AppViewModel(
            store: store,
            loginItemController: MultiDisplayLoginItemStub(),
            lockScreenAnimationController: screenSaver,
            wallpaperPlayer: player,
            userDefaults: defaults,
            displaysProvider: { connected }
        )
        model.startPlaylistTimer(false)
        return model
    }

    private func play(_ assetID: String, on displayID: String, model: AppViewModel) {
        model.selectedDisplayID = displayID
        model.selectedLibraryAssetId = assetID
        model.playSelected()
    }

    private func usePlaylist(_ ids: [String], on displayID: String, model: AppViewModel) {
        model.selectedDisplayID = displayID
        model.editPlaylist {
            $0.items = ids
            $0.options.isShuffled = false
        }
        model.startPlaylistTimer(false)
    }

    private func assignment(
        _ assetID: String, mode: WallpaperDisplayMode = .fill, playing: Bool = true
    ) -> DisplayWallpaperAssignment {
        DisplayWallpaperAssignment(assetID: assetID, displayMode: mode, isPlaying: playing)
    }

    private func savedAssignments(_ defaults: UserDefaults) throws -> [String: DisplayWallpaperAssignment] {
        let data = try XCTUnwrap(defaults.data(forKey: "displayWallpaperAssignments"))
        return try JSONDecoder().decode([String: DisplayWallpaperAssignment].self, from: data)
    }

    private func makeDisplay(_ id: String) -> WallpaperDisplay {
        WallpaperDisplay(
            id: id, name: "Display \(id)",
            frame: CGRect(x: id == "A" ? 0 : 1920, y: 0, width: 1920, height: 1080),
            scale: 1, isPrimary: id == "A"
        )
    }

    private func makeStore() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        for id in ["first", "second", "third"] {
            let directory = root.appending(path: id)
            try store.replaceAsset(WallpaperAsset(
                id: id, title: "Asset \(id)", kind: .video, supportStatus: .playable,
                source: .localSteamWorkshop, projectDirectory: directory.path,
                entrypoint: directory.appending(path: "loop.mp4").path,
                thumbnail: nil, workshopId: id, redistributionAllowed: false, issues: []
            ))
        }
        return store
    }

    private func makeUserDefaults() throws -> UserDefaults {
        let suiteName = "MultiDisplayAppViewModelTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "automaticallyCheckForUpdates")
        defaults.set(false, forKey: "rotationShuffle")
        return defaults
    }
}

@MainActor
private final class MultiDisplayLoginItemStub: LoginItemManaging {
    var isEnabled = false
    func setEnabled(_ enabled: Bool) throws { isEnabled = enabled }
    func openSystemSettings() {}
}

@MainActor
private final class MultiDisplayPlayerSpy: WallpaperPlaying {
    struct PlayCall: Equatable {
        let assetID: String
        let displayIDs: Set<String>
        let mode: WallpaperDisplayMode
    }

    struct ModeCall: Equatable {
        let mode: WallpaperDisplayMode
        let displayIDs: Set<String>
    }

    struct PendingRequest {
        let asset: WallpaperAsset
        var displayIDs: Set<String>
        let mode: WallpaperDisplayMode
        let completion: (Result<Set<String>, Error>) -> Void
    }
    var defersReadiness = false
    var pendingRequests: [PendingRequest] = []
    var failingAssetIDs: Set<String> = []
    private(set) var playCalls: [PlayCall] = []
    private(set) var stopTargets: [Set<String>] = []
    private(set) var modeCalls: [ModeCall] = []
    private(set) var activeAssignments: [String: DisplayWallpaperAssignment] = [:]
    private(set) var globalStopCount = 0

    func play(
        asset: WallpaperAsset, on displayIDs: Set<String>,
        displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?
    ) throws {
        playCalls.append(.init(assetID: asset.id, displayIDs: displayIDs, mode: displayMode))
        if failingAssetIDs.contains(asset.id) { throw MultiDisplayPlaybackError.failure }
        for id in displayIDs {
            activeAssignments[id] = DisplayWallpaperAssignment(
                assetID: asset.id, displayMode: displayMode, isPlaying: true
            )
        }
    }

    func play(
        asset: WallpaperAsset, on displayIDs: Set<String>,
        displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?,
        completion: @escaping (Result<Set<String>, Error>) -> Void
    ) throws {
        if defersReadiness {
            pendingRequests.append(PendingRequest(asset: asset, displayIDs: displayIDs, mode: displayMode, completion: completion))
        } else {
            try play(asset: asset, on: displayIDs,
                     displayMode: displayMode, audioEnabled: audioEnabled, audioVolume: audioVolume)
            completion(.success(displayIDs))
        }
    }

    func cancelPendingPlayback(on displayIDs: Set<String>) {
        for index in pendingRequests.indices { pendingRequests[index].displayIDs.subtract(displayIDs) }
    }

    func finish(_ index: Int, failing: Bool = false) {
        let request = pendingRequests[index]
        guard !request.displayIDs.isEmpty else { return }
        pendingRequests[index].displayIDs = []
        if failing {
            request.completion(.failure(MultiDisplayPlaybackError.failure))
        } else {
            for id in request.displayIDs {
                activeAssignments[id] = DisplayWallpaperAssignment(assetID: request.asset.id, displayMode: request.mode, isPlaying: true)
            }
            request.completion(.success(request.displayIDs))
        }
    }

    func play(
        asset: WallpaperAsset,
        displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?
    ) throws {
        XCTFail("Playback must specify its target displays")
    }

    func stop(on displayIDs: Set<String>) {
        stopTargets.append(displayIDs)
        for id in displayIDs { activeAssignments.removeValue(forKey: id) }
    }

    func stop() {
        globalStopCount += 1
        activeAssignments.removeAll()
    }

    func setDisplayMode(_ mode: WallpaperDisplayMode, on displayIDs: Set<String>) {
        modeCalls.append(.init(mode: mode, displayIDs: displayIDs))
        for id in displayIDs { activeAssignments[id]?.displayMode = mode }
    }

    func setDisplayMode(_ mode: WallpaperDisplayMode) {
        XCTFail("Display mode changes must specify their target displays")
    }


}

@MainActor
private final class MultiDisplayScreenSaverSpy: LockScreenAnimationManaging {
    var enabledAssetIDs: [String?] = []
    var updatedAssetIDs: [String?] = []
    func setEnabled(_ enabled: Bool, activeAsset: WallpaperAsset?, displayMode: WallpaperDisplayMode) throws {
        if enabled { enabledAssetIDs.append(activeAsset?.id) }
    }
    func updateActiveAsset(_ asset: WallpaperAsset?, displayMode: WallpaperDisplayMode) throws {
        updatedAssetIDs.append(asset?.id)
    }
    func openScreenSaverSettings() throws {}
}

private enum MultiDisplayPlaybackError: LocalizedError {
    case failure
    var errorDescription: String? { "playback failed" }
}

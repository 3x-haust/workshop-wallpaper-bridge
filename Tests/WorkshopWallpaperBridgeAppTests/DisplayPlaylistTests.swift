import AppKit
import Metal
import XCTest
@testable import WorkshopWallpaperBridgeApp
import WorkshopWallpaperCore

@MainActor
final class DisplayPlaylistTests: XCTestCase {
    private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 9))! // A Sunday.
    private func after(minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    // MARK: Order

    func testSortedPlaylistGoesAroundInOrder() {
        var run = PlaylistRun(last: "b"), options = PlaylistOptions()
        options.isShuffled = false
        XCTAssertEqual((0..<4).map { _ in run.next(of: ["a", "b", "c"], options) }, ["c", "a", "b", "c"])
    }

    func testShufflePlaysEachOnceBeforeAnyRepeatsAndNeverTwiceInARow() {
        var run = PlaylistRun()
        let items = ["a", "b", "c", "d"]
        let played = (0..<200).compactMap { _ in run.next(of: items, PlaylistOptions()) }
        for round in stride(from: 0, to: 200, by: 4) { XCTAssertEqual(Set(played[round..<round + 4]), Set(items)) }
        XCTAssertFalse(zip(played, played.dropFirst()).contains { $0 == $1 })
    }

    func testBeginningWithTheFirstWallpaperOnlyAtLaunch() {
        var options = PlaylistOptions(), run = PlaylistRun(last: "c")
        options.startsWithFirst = true
        options.isShuffled = false
        XCTAssertEqual(run.next(of: ["a", "b", "c"], options, isLaunch: true), "a")
        options.playsFirstOnlyAtLaunch = true
        XCTAssertEqual((0..<3).map { _ in run.next(of: ["a", "b", "c"], options) }, ["b", "c", "b"])
    }

    // MARK: Clock and calendar

    func testDayAndWeekAreSharedEvenly() {
        XCTAssertEqual(DisplayPlaylist.starts(2, sharing: 1440), [0, 720])
        XCTAssertEqual(DisplayPlaylist.starts(2, sharing: 7), [0, 3])
        XCTAssertEqual(DisplayPlaylist.starts(3, sharing: 7), [0, 2, 4])
        var playlist = DisplayPlaylist()
        playlist.options.timing = .timeOfDay
        XCTAssertEqual([0, 179, 180, 899].map { playlist.scheduled(["a", "b"], at: after(minutes: $0)) }, ["a", "a", "b", "b"])
        playlist.options.timing = .weekday
        XCTAssertEqual((0..<7).map { playlist.scheduled(["a", "b"], at: after(minutes: Double($0) * 1440)) }, ["a", "a", "a", "b", "b", "b", "b"])
        XCTAssertNil(playlist.scheduled([], at: start))
        XCTAssertEqual(playlist.scheduled((0..<9).map(String.init), at: after(minutes: 6 * 1440)), "6")
    }

    func testDayAndNightFollowTheirHoursOrTheAppearance() {
        var playlist = DisplayPlaylist(items: ["day"], nightItems: [])
        playlist.options.timing = .dayAndNight
        XCTAssertEqual([0, 659, 660, 900, 1319, 1320].map { playlist.isDay(at: after(minutes: $0), isDark: true) }, [true, true, false, false, false, true])
        XCTAssertEqual(playlist.items(isDay: false), ["day"], "An empty night keeps the day's wallpapers")
        playlist.nightItems = ["night"]
        XCTAssertEqual(playlist.items(isDay: false), ["night"])
        (playlist.options.sunrise, playlist.options.sunset) = (22 * 60, 6 * 60)
        XCTAssertFalse(playlist.isDay(at: start, isDark: false))
        playlist.options.daylight = .appearance
        XCTAssertTrue(playlist.isDay(at: start, isDark: false))
        XCTAssertFalse(playlist.isDay(at: start, isDark: true))
    }

    // MARK: Playing

    func testTimerChangesTheWallpaperWithTheChosenTransition() throws {
        let (model, player) = try launch(["a", "b", "c"])
        edit(model) { $0.items = ["c", "a"]; $0.options.minutes = 10; $0.options.transition = .circle; $0.options.transitionMilliseconds = 700 }
        model.updatePlaylistRuns(now: start)
        model.checkPlaylists(now: after(minutes: 9))
        XCTAssertEqual(player.played, [])
        model.checkPlaylists(now: after(minutes: 10))
        XCTAssertEqual(player.played, ["c"])
        XCTAssertEqual(player.transitions.map(\.kind), [.circle])
        XCTAssertEqual(player.transitions.map(\.duration), [0.7])
        model.checkPlaylists(now: after(minutes: 19))
        model.checkPlaylists(now: after(minutes: 20))
        XCTAssertEqual(player.played, ["c", "a"])
    }

    func testChoosingAWallpaperByHandKeepsThePlaylistGoing() throws {
        let (model, player) = try launch(["a", "b", "c"])
        edit(model) { $0.items = ["a", "b"] }
        model.updatePlaylistRuns(now: start)
        model.selectAndApplyLibraryAsset("c")
        XCTAssertEqual(model.recentAssetIDs, ["c"])
        model.checkPlaylists(now: after(minutes: 60))
        XCTAssertEqual(player.played, ["c", "a"])
        XCTAssertEqual(model.selectedLibraryAssetId, "c")
        XCTAssertEqual(model.recentAssetIDs, ["c"])
    }

    func testAPausedDesktopChangesOnlyOnceItMovesAgainUnlessAllowed() throws {
        let (model, player) = try launch(["a", "b"])
        edit(model) { $0.items = ["a", "b"] }
        model.updatePlaylistRuns(now: start)
        player.pausedDisplayIDs = ["A"]
        model.checkPlaylists(now: after(minutes: 60))
        model.checkPlaylists(now: after(minutes: 300))
        XCTAssertEqual(player.played, [])
        player.pausedDisplayIDs = []
        model.checkPlaylists(now: after(minutes: 301))
        model.checkPlaylists(now: after(minutes: 302))
        XCTAssertEqual(player.played, ["a"])

        edit(model) { $0.options.changesWhilePaused = true }
        model.updatePlaylistRuns(now: after(minutes: 302))
        player.pausedDisplayIDs = ["A"]
        model.checkPlaylists(now: .distantFuture)
        XCTAssertEqual(player.played, ["a", "b"])
    }

    func testAVideoThatEndsChangesTheWallpaperOnlyWhenAsked() throws {
        let (model, player) = try launch(["a", "b"])
        edit(model) { $0.items = ["a", "b"] }
        model.updatePlaylistRuns(now: start)
        model.selectAndApplyLibraryAsset("a")
        model.videoEnded("a", now: start)
        XCTAssertEqual(player.played, ["a"])
        edit(model) { $0.options.changesWhenVideoEnds = true }
        model.updatePlaylistRuns(now: start)
        model.checkPlaylists(now: after(minutes: 60))
        XCTAssertEqual(player.played, ["a"], "The video plays to its end first")
        model.videoEnded("other", now: after(minutes: 61))
        XCTAssertEqual(player.played, ["a"])
        model.videoEnded("a", now: after(minutes: 61))
        XCTAssertEqual(player.played, ["a", "b"])
    }

    func testNightfallSwitchesGroupsAtOnce() throws {
        let (model, player) = try launch(["a", "b", "c"])
        edit(model) { $0.items = ["a"]; $0.nightItems = ["b", "c"]; $0.options.timing = .dayAndNight; $0.options.groupTiming = .never }
        model.updatePlaylistRuns(now: start)
        model.selectAndApplyLibraryAsset("a")
        model.checkPlaylists(now: start)
        model.checkPlaylists(now: after(minutes: 659))
        XCTAssertEqual(player.played, ["a"])
        model.checkPlaylists(now: after(minutes: 660))
        XCTAssertEqual(player.played, ["a", "b"])
        model.checkPlaylists(now: after(minutes: 900))
        XCTAssertEqual(player.played, ["a", "b"])
        model.checkPlaylists(now: after(minutes: 1320))
        XCTAssertEqual(player.played, ["a", "b", "a"])
    }

    func testTimeOfDayShowsTheWallpaperWhoseTurnItIs() throws {
        let (model, player) = try launch(["a", "b"])
        edit(model) { $0.items = ["a", "b"]; $0.options.timing = .timeOfDay }
        model.playlistRuns = [:]
        model.updatePlaylistRuns(now: start)
        model.checkPlaylists(now: start)
        model.checkPlaylists(now: after(minutes: 100))
        XCTAssertEqual(player.played, ["a"])
        model.checkPlaylists(now: after(minutes: 180))
        XCTAssertEqual(player.played, ["a", "b"])
    }

    func testAPlaylistThatNeverChangesAndOneWithASingleWallpaperStayStill() throws {
        let (model, player) = try launch(["a", "b"])
        edit(model) { $0.items = ["a"] }
        model.checkPlaylists(now: .distantFuture)
        XCTAssertTrue(model.activePlaylists.isEmpty)
        edit(model) { $0.items = ["a", "b"]; $0.options.timing = .never }
        model.checkPlaylists(now: .distantFuture)
        XCTAssertEqual(player.played, [])
    }

    func testOneThatCannotBePlayedIsSkippedAndAllFailingDoesNotLoop() throws {
        let (model, player) = try launch(["bad", "good", "worse"])
        player.failing = ["bad", "worse"]
        edit(model) { $0.items = ["bad", "good"] }
        model.updatePlaylistRuns(now: start)
        model.checkPlaylists(now: after(minutes: 60))
        XCTAssertEqual(player.played, ["bad", "good"])
        edit(model) { $0.items = ["bad", "worse"] }
        model.updatePlaylistRuns(now: start)
        model.checkPlaylists(now: after(minutes: 130))
        XCTAssertEqual(player.played.count, 4)
    }

    func testPlaylistsAndTheirOptionsAreSavedWithTheirName() throws {
        let (model, _) = try launch(["a", "b"])
        edit(model) { $0.items = ["b", "a"]; $0.options.minutes = 5; $0.options.transition = .crt }
        model.savePlaylist(named: " Evening ")
        model.setPlaylist([])
        model.setPlaylistOptions(PlaylistOptions())
        model.loadPlaylist(try XCTUnwrap(model.savedPlaylists.first))
        XCTAssertEqual(model.playlist, ["b", "a"])
        XCTAssertEqual(model.currentPlaylist.options.minutes, 5)
        XCTAssertEqual(model.currentPlaylist.options.transition, .crt)
        let old = try JSONDecoder().decode(WallpaperPlaylist.self, from: Data(#"{"name":"Old","assetIDs":["a"]}"#.utf8))
        model.loadPlaylist(old)
        XCTAssertEqual(model.playlist, ["a"])
        XCTAssertEqual(model.currentPlaylist.options.minutes, 5)
    }

    func testDroppedWallpapersTakeTheirNewPlace() throws {
        let (model, _) = try launch(["a", "b", "c"])
        edit(model) { $0.items = ["a", "b", "c"] }
        model.movePlaylistItem("a", before: "c", isNight: false)
        XCTAssertEqual(model.playlist, ["b", "c", "a"])
        model.movePlaylistItem("a", before: "b", isNight: false)
        XCTAssertEqual(model.playlist, ["a", "b", "c"])
        XCTAssertFalse(model.movePlaylistItem("unknown", before: nil, isNight: false))
        edit(model) { $0.options.timing = .dayAndNight }
        model.movePlaylistItem("b", before: nil, isNight: true)
        XCTAssertEqual(model.currentPlaylist.nightItems, ["b"])
        XCTAssertEqual(model.playlist, ["b"], "What is added next goes to the night")
    }

    // MARK: Transitions

    func testEveryTransitionBeginsWithTheOldPictureAndEndsWithTheNewOne() throws {
        let renderer = try XCTUnwrap(WallpaperTransitionRenderer.shared), width = 192, height = 108
        func picture(_ color: @escaping (Int, Int) -> [UInt8]) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
            var bytes: [UInt8] = []
            for y in 0..<height { for x in 0..<width { bytes += color(x, y) + [255] } }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
            return texture
        }
        let old = try picture { x, y in [UInt8(x), 40, UInt8(y * 2)] }, new = try picture { x, y in [200, UInt8(255 - x), UInt8(y)] }
        let target = try picture { _, _ in [0, 0, 0] }
        func bytes(_ texture: any MTLTexture) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&result, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return result
        }
        for kind in WallpaperTransition.allCases where !kind.isInstant && kind != .random {
            XCTAssertTrue(renderer.prepare(kind), "\(kind)")
            func difference(_ progress: Double, from picture: any MTLTexture) throws -> Double {
                let buffer = try XCTUnwrap(renderer.draw(kind, progress: progress, from: old, to: new, into: target))
                buffer.waitUntilCompleted()
                XCTAssertEqual(buffer.status, .completed, "\(kind)")
                let sum = zip(bytes(target), bytes(picture)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                return Double(sum) / Double(width * height * 3)
            }
            XCTAssertLessThan(try difference(0, from: old), 1.5, "\(kind) starts")
            XCTAssertGreaterThan(try difference(0.85, from: old), 8, "\(kind) moves")
            XCTAssertLessThan(try difference(1, from: new), 1.5, "\(kind) ends")
        }
        XCTAssertFalse([.none, .noneSteady, .random].contains(WallpaperTransition.random.resolved))
    }

    func testAPassageAlwaysEndsWithTheNewWindowAndCanBeCutShort() async throws {
        for (kind, isCut) in [(WallpaperTransition.fade, false), (.glass, false), (.circle, true), (.none, false)] {
            let windows = (0..<2).map { _ in
                let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 160, height: 90), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                return window
            }
            var ends = 0
            let finished = expectation(description: kind.rawValue)
            let stage = WallpaperTransitionStage(kind, from: windows[0], to: windows[1], duration: 0.05) { ends += 1; finished.fulfill() }
            if isCut { stage.finish() }
            await fulfillment(of: [finished], timeout: 5)
            stage.finish()
            XCTAssertEqual(ends, 1)
            XCTAssertTrue(windows[1].isVisible)
            XCTAssertEqual(windows[1].alphaValue, 1)
            windows.forEach { $0.close() }
        }
    }

    // MARK: Helpers

    private func edit(_ model: AppViewModel, _ change: (inout DisplayPlaylist) -> Void) {
        model.editPlaylist {
            $0.options.isShuffled = false
            change(&$0)
        }
        // The run began at the real time.
        model.playlistRuns = [:]
        model.startPlaylistTimer(false)
    }

    private func launch(_ ids: [String]) throws -> (AppViewModel, PlaylistPlayer) {
        let suite = "WorkshopWallpaperBridgePlaylistTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(false, forKey: "automaticallyCheckForUpdates")
        let player = PlaylistPlayer()
        let display = WallpaperDisplay(id: "A", name: "A", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 1, isPrimary: true)
        let model = AppViewModel(
            store: LibraryStore(root: root), loginItemController: PlaylistLoginItem(), wallpaperPlayer: player,
            userDefaults: defaults, displaysProvider: { [display] }
        )
        model.libraryAssets = ids.map { id in
            WallpaperAsset(id: id, title: id, kind: .video, supportStatus: .playable, source: .localSteamWorkshop, projectDirectory: "/tmp/\(id)",
                           entrypoint: "/tmp/\(id)/loop.mp4", thumbnail: nil, workshopId: nil, redistributionAllowed: false, issues: [])
        }
        return (model, player)
    }
}

@MainActor
private final class PlaylistLoginItem: LoginItemManaging {
    var isEnabled = false
    func setEnabled(_ enabled: Bool) throws { isEnabled = enabled }
    func openSystemSettings() {}
}

@MainActor
private final class PlaylistPlayer: WallpaperPlaying {
    var failing: Set<String> = []
    var pausedDisplayIDs: Set<String> = []
    private(set) var played: [String] = []
    private(set) var transitions: [(kind: WallpaperTransition, duration: TimeInterval)] = []

    func play(asset: WallpaperAsset, displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?) throws {
        played.append(asset.id)
        if failing.contains(asset.id) { throw CocoaError(.fileReadCorruptFile) }
    }
    func setNextTransition(_ transition: WallpaperTransition, duration: TimeInterval, on displayIDs: Set<String>) { transitions.append((transition, duration)) }
    func stop() {}
    func setDisplayMode(_ mode: WallpaperDisplayMode) {}
    
}

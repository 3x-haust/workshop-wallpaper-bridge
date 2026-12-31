import AppKit
import XCTest
import WorkshopWallpaperCore
@testable import WorkshopWallpaperBridgeApp

@MainActor
final class PlaybackRulesTests: XCTestCase {
    private let left = CGRect(x: 0, y: 0, width: 1512, height: 982), right = CGRect(x: 1512, y: 0, width: 1920, height: 1080)

    private func situation(_ windows: [(Int, CGRect)] = [], focused: Int? = nil, menuBars: Set<String> = ["left", "right"], sounds: [DesktopSituation.Sound] = []) -> DesktopSituation {
        DesktopSituation(displays: [
            .init(id: "left", frame: left, usable: CGRect(x: 0, y: 33, width: 1512, height: 870), hasMenuBar: menuBars.contains("left")),
            .init(id: "right", frame: right, usable: CGRect(x: 1512, y: 25, width: 1920, height: 1055), hasMenuBar: menuBars.contains("right"))
        ], windows: windows.map { .init(process: $0.0, bounds: $0.1) }, focused: focused,
           apps: [.init(process: 7, names: ["Safari"], bundleID: "com.apple.Safari"), .init(process: 8, names: ["Google Chrome"], bundleID: "com.google.Chrome")], sounds: sounds)
    }

    private let filling = CGRect(x: 1512, y: 25, width: 1920, height: 1050), small = CGRect(x: 100, y: 100, width: 700, height: 500)

    func testOnlyTheDisplayBehindAFillingWindowPauses() {
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(), situation([(7, small)], focused: 7)), PlaybackVerdict())
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(), situation([(7, small), (8, filling)])).paused, ["right"])
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(maximized: .pauseAll), situation([(8, filling)])).paused, ["left", "right"])
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(maximized: .stop), situation([(8, filling)])).stopped, ["left", "right"])
    }

    func testAFullscreenAppFollowsItsOwnRule() {
        let alone = situation([(8, right.insetBy(dx: 0, dy: 0))], menuBars: ["left"])
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(maximized: .run, fullscreen: .pause), alone).paused, ["right"])
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(maximized: .pause, fullscreen: .mute), alone).paused, [])
        XCTAssertTrue(PlaybackVerdict(PlaybackRules(fullscreen: .mute), alone).isMuted)
        // Without a menu bar and without a window it is only the desktop.
        XCTAssertEqual(PlaybackVerdict(PlaybackRules(), situation(menuBars: [])), PlaybackVerdict())
    }

    func testTheFocusedAppCountsOnlyWithAWindow() {
        let rules = PlaybackRules(focused: .pause)
        XCTAssertEqual(PlaybackVerdict(rules, situation([(8, small.offsetBy(dx: 1600, dy: 0)), (7, small)], focused: 7)).paused, ["left"])
        XCTAssertEqual(PlaybackVerdict(rules, situation([(8, small)], focused: 7)).paused, [])
    }

    func testSoundOfOtherApps() {
        XCTAssertTrue(PlaybackVerdict(PlaybackRules(audio: .mute), situation(sounds: [.init(process: 99, bundleID: nil)])).isMuted)
        XCTAssertFalse(PlaybackVerdict(PlaybackRules(audio: .mute), situation()).isMuted)
    }

    func testRulesOfOneApp() {
        func verdict(_ rule: AppRule, _ situation: DesktopSituation) -> PlaybackVerdict { PlaybackVerdict(PlaybackRules(apps: [rule]), situation) }
        XCTAssertEqual(verdict(AppRule(app: "safari.app", action: .pause), situation()).paused, ["left", "right"])
        XCTAssertEqual(verdict(AppRule(app: "Notes", action: .pause), situation()).paused, [])
        XCTAssertEqual(verdict(AppRule(app: "Safari", condition: .focused, action: .stop), situation([(8, small)], focused: 8)).stopped, [])
        XCTAssertEqual(verdict(AppRule(app: "Google Chrome", condition: .focused, action: .stop), situation([(8, small)], focused: 8)).stopped, ["left", "right"])
        // Browsers play through helpers of their own.
        let playing = situation(sounds: [.init(process: 99, bundleID: "com.google.Chrome.helper")])
        XCTAssertTrue(verdict(AppRule(app: "Google Chrome", condition: .audio, action: .mute), playing).isMuted)
        XCTAssertFalse(verdict(AppRule(app: "Safari", condition: .audio, action: .mute), playing).isMuted)
        let load = AppRule(app: "Safari", action: .wallpaper, target: "one")
        XCTAssertEqual(verdict(load, situation()).loads, [load])
    }

    func testThePlayerFollowsTheRules() throws {
        var now = DesktopSituation(), windows: [RuleWindow] = [], loads: [[AppRule]] = []
        let player = WallpaperPlayer(screenFrames: { [CGRect(x: 0, y: 0, width: 100, height: 100)] }, makeWindow: { _, _, _, _, _, _ in
            let window = RuleWindow(); windows.append(window); return window
        }, look: { displays, _ in
            now.displays = displays.map { .init(id: $0.id, frame: $0.frame, usable: $0.frame) }
            return now
        })
        defer { player.setPlaybackRules(PlaybackRules()); player.stop() }
        player.ruleLoadHandler = { loads.append($0) }
        let asset = WallpaperAsset(id: "a", title: "a", kind: .video, supportStatus: .playable, source: .localSteamWorkshop, projectDirectory: "/fixtures",
                                   entrypoint: "/fixtures/a", thumbnail: nil, workshopId: nil, redistributionAllowed: false, issues: [])
        try player.play(asset: asset, displayMode: .fit, audioEnabled: true)
        XCTAssertEqual(windows.last?.isSuspended, false)
        XCTAssertEqual(windows.last?.isAudible, true)
        now.windows = [.init(process: 7, bounds: CGRect(x: 0, y: 0, width: 100, height: 100))]
        player.restoreVisibleWindowsAfterAppWindowChange()
        XCTAssertEqual(windows.last?.isSuspended, true)
        player.setPlaybackRules(PlaybackRules(maximized: .mute))
        XCTAssertEqual(windows.last?.isSuspended, false)
        XCTAssertEqual(windows.last?.isAudible, false)
        player.setPlaybackRules(PlaybackRules(maximized: .stop))
        XCTAssertEqual(windows.last?.isClosed, true)
        now.windows = []
        player.restoreVisibleWindowsAfterAppWindowChange()
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows.last?.isClosed, false)
        now.apps = [.init(process: 7, names: ["Game"], bundleID: nil)]
        let rule = AppRule(app: "Game", action: .wallpaper, target: "b")
        player.setPlaybackRules(PlaybackRules(apps: [rule]))
        now.apps = []
        player.restoreVisibleWindowsAfterAppWindowChange()
        XCTAssertEqual(loads, [[], [rule], []])
    }

    func testShortcutsNeedMoreThanShift() {
        XCTAssertTrue(Shortcut(keyCode: 11, flags: [.shift, .command], key: "B").isValid)
        XCTAssertEqual(Shortcut(keyCode: 11, flags: [.shift, .command], key: "B").label, "⇧⌘B")
        XCTAssertFalse(Shortcut(keyCode: 11, flags: [], key: "B").isValid)
        XCTAssertFalse(Shortcut(keyCode: 11, flags: .shift, key: "B").isValid)
        XCTAssertTrue(Shortcut(keyCode: 122, flags: .shift, key: "F1").isValid)
    }
}

@MainActor
private final class RuleWindow: DisplayWallpaperWindow {
    var isClosed = false, isSuspended = false, isAudible = false
    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) { completion(.success(())) }
    func show() {}
    func close() { isClosed = true }
    func setSuspended(_ suspended: Bool) { isSuspended = suspended }
    func setDisplayMode(_ mode: WallpaperDisplayMode) {}
    func setAudio(enabled: Bool, volume: Double) { isAudible = enabled }
    func reassertDesktopOrder() {}
}

import AppKit
import XCTest
@testable import WorkshopWallpaperCore
@testable import WorkshopWallpaperBridgeApp

final class WallpaperAdjustmentsTests: XCTestCase {
    @MainActor
    func testNeutralAdjustmentsAddNoFiltersAndColorOptionsOnlyApplyWhenShown() {
        var adjustments = WallpaperAdjustments()
        XCTAssertTrue(adjustments.coreImageFilters.isEmpty)
        adjustments.brightness = 80
        XCTAssertTrue(adjustments.coreImageFilters.isEmpty)
        adjustments.showsColorOptions = true
        adjustments.hue = 10
        XCTAssertEqual(adjustments.coreImageFilters.map(\.name), ["CIColorControls", "CIHueAdjust"])
    }

    @MainActor
    func testEveryImageFilterResolves() {
        for filter in WallpaperImageFilter.allCases {
            XCTAssertEqual(filter.coreImageFilters.isEmpty, filter == .none, filter.rawValue)
            for language in [AppLanguage.english, .korean, .simplifiedChinese] {
                let key = "library.adjust.filter.\(filter.rawValue)"
                XCTAssertNotEqual(Localization.string(key, language: language), key)
            }
        }
    }

    @MainActor
    func testMirroredContentStaysInsideTheScreenAfterResizing() throws {
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        content.wantsLayer = true
        let window = NSWindow(contentRect: content.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let container = WallpaperAdjustmentView(content: content)
        window.contentView = container
        var adjustments = WallpaperAdjustments()
        adjustments.isFlipped = true
        container.apply(adjustments)
        for width in [200.0, 320.0] {
            window.setContentSize(CGSize(width: width, height: 100))
            container.layoutSubtreeIfNeeded()
            let layer = try XCTUnwrap(container.layer)
            let anchor = layer.anchorPoint.x * width
            let transform = CATransform3DGetAffineTransform(layer.sublayerTransform)
            XCTAssertEqual(CGPoint(x: 10 - anchor, y: 20).applying(transform).x + anchor, width - 10)
        }
    }

    func testSharedTextKeepsEverythingAndStaysWithinTheSliders() throws {
        var adjustments = WallpaperAdjustments()
        adjustments.speed = 150
        adjustments.displayMode = .center
        XCTAssertEqual(WallpaperAdjustments(sharedText: adjustments.sharedText), adjustments)

        let wild = try XCTUnwrap(WallpaperAdjustments(sharedText: #"{"speed": 9000, "zoom": -3, "hue": 400, "displayMode": "sideways"}"#))
        XCTAssertEqual([wild.speed, wild.zoom, wild.hue], [200, 0, 100])
        XCTAssertNil(wild.displayMode)
        XCTAssertNil(WallpaperAdjustments(sharedText: "not settings"))
        XCTAssertNil(WallpaperAdjustments(sharedText: String(repeating: " ", count: 262_145)))
    }

    func testPositionMovesOnlyTheOverflowingAxisOfFill() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        func frame(_ size: CGSize, _ position: Double) -> CGRect {
            WallpaperContentLayout.scaledContentFrame(for: size, in: bounds, displayMode: .fill, placement: WallpaperPlacement(position: position))
        }
        XCTAssertEqual(frame(CGSize(width: 200, height: 100), 0), CGRect(x: -100, y: 0, width: 200, height: 100))
        XCTAssertEqual(frame(CGSize(width: 200, height: 100), 50), CGRect(x: -50, y: 0, width: 200, height: 100))
        XCTAssertEqual(frame(CGSize(width: 200, height: 100), 100), CGRect(x: 0, y: 0, width: 200, height: 100))
        // Zero keeps the top edge, which is the highest y on screen.
        XCTAssertEqual(frame(CGSize(width: 100, height: 200), 0).maxY, 100)
        XCTAssertEqual(frame(CGSize(width: 100, height: 200), 100).minY, 0)
    }

    func testCenterShowsThePictureAtItsOwnPixelSize() {
        let frame = WallpaperContentLayout.scaledContentFrame(
            for: CGSize(width: 80, height: 40), in: CGRect(x: 0, y: 0, width: 100, height: 100), displayMode: .center, pixelScale: 2
        )
        XCTAssertEqual(frame, CGRect(x: 30, y: 40, width: 40, height: 20))
    }

    func testFreeStartsAtItsOwnSizeThenScalesAndLeavesTheScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        func frame(_ placement: WallpaperPlacement) -> CGRect {
            WallpaperContentLayout.scaledContentFrame(for: CGSize(width: 200, height: 100), in: bounds, displayMode: .free, placement: placement)
        }
        XCTAssertEqual(frame(WallpaperPlacement()), CGRect(x: -50, y: 0, width: 200, height: 100))
        let small = frame(WallpaperPlacement(zoom: 50))
        XCTAssertEqual(small.width, 200 / pow(1.5, 4), accuracy: 0.001); XCTAssertEqual(small.midX, 50, accuracy: 0.001); XCTAssertEqual(small.midY, 50, accuracy: 0.001)
        // Right, and down because screen coordinates grow upwards.
        let away = frame(WallpaperPlacement(horizontal: 100, vertical: 100, zoom: 50))
        XCTAssertEqual(away.minX, 100, accuracy: 0.001); XCTAssertEqual(away.maxY, 0, accuracy: 0.001)
    }

    func testFlippedPictureStillMovesTheWayTheSliderPoints() {
        var adjustments = WallpaperAdjustments()
        adjustments.horizontal = 80
        func part() -> CGRect { WallpaperContentLayout.visiblePart(of: CGSize(width: 200, height: 100), on: CGSize(width: 100, height: 100), displayMode: .center, placement: adjustments.placement) }
        let plain = part()
        adjustments.isFlipped = true
        XCTAssertEqual(part().minX, 200 - plain.maxX, accuracy: 0.001)
    }

    func testSettingsSavedBeforeANewOneExistedAreKept() throws {
        let saved = Data(#"{"speed":40,"isFlipped":true,"filter":"unknown"}"#.utf8)
        let adjustments = try JSONDecoder().decode(WallpaperAdjustments.self, from: saved)
        XCTAssertEqual(adjustments.speed, 40)
        XCTAssertTrue(adjustments.isFlipped)
        XCTAssertEqual(adjustments.filter, .none)
        XCTAssertEqual(adjustments.zoom, 100)
    }

    func testClockRunsAtThePlaybackSpeed() {
        var clock = SceneTickClock()
        clock.rate = 0.5
        XCTAssertEqual(clock.advance(by: 1)?.elapsedTime, 0.5)
        clock.rate = 0
        XCTAssertNil(clock.advance(by: 1))
        XCTAssertEqual(clock.elapsedTime, 0.5)
    }

    func testChangedPropertiesReachTheRendererAndItsCacheName() {
        let properties: [String: WallpaperPropertyValue] = ["b": .bool(true), "a": .number(0.25), "c": .string("1 0 0")]
        let configuration = SceneVideoRenderConfiguration(
            assetId: "1", projectDirectory: URL(filePath: "/p"), assetsDirectory: URL(filePath: "/a"),
            rendererURL: URL(filePath: "/r"), size: CGSize(width: 10, height: 10), properties: properties
        )
        XCTAssertEqual(configuration.propertyArguments, ["--set-property", "a=0.25", "--set-property", "b=1", "--set-property", "c=1 0 0"])
        XCTAssertEqual([String: WallpaperPropertyValue]().cacheSuffix, "")
        XCTAssertNotEqual(properties.cacheSuffix, ["a": WallpaperPropertyValue.number(0.5)].cacheSuffix)
    }

    @MainActor
    func testProjectPropertiesUseChangedValues() throws {
        let directory = try makeProject(#"{"general":{"properties":{"speed":{"type":"slider","value":1},"on":{"type":"bool","value":true}}}}"#)
        WallpaperPropertyOverrides.shared.set(["speed": .number(3)], projectDirectory: directory.path)
        defer { WallpaperPropertyOverrides.shared.set([:], projectDirectory: directory.path) }
        let properties = SceneScriptSession.projectProperties(at: directory)
        XCTAssertEqual(properties["speed"] as? Double, 3)
        XCTAssertEqual(properties["on"] as? Bool, true)
    }

    func testDefinitionsAreOrderedLocalizedAndConditional() throws {
        let directory = try makeProject("""
        {"general":{"localization":{"en-us":{"ui_clock":"Clock"},"ko-kr":{"ui_clock":"<b>시계</b>"}},"properties":{
        "size":{"type":"slider","order":2,"min":1,"max":5,"value":2,"text":"Size","condition":"clock.value == true && style.value != 'off'"},
        "clock":{"type":"bool","order":1,"value":true,"text":"ui_clock"},
        "style":{"type":"combo","order":3,"value":"on","options":[{"label":"On","value":"on"},{"label":"Off","value":"off"}]},
        "broken":{"type":"slider","order":4,"min":5,"max":1}}}}
        """)
        let definitions = WallpaperPropertyDefinition.load(projectDirectory: directory, languageCode: "ko")
        XCTAssertEqual(definitions.map(\.id), ["clock", "size", "style"])
        XCTAssertEqual(definitions[0].label, "시계")
        XCTAssertEqual(definitions[1].control, .slider(range: 1...5, step: 1))
        XCTAssertTrue(definitions[1].isVisible(values: ["clock": .bool(true), "style": .string("on")]))
        XCTAssertFalse(definitions[1].isVisible(values: ["clock": .bool(false), "style": .string("on")]))
        XCTAssertFalse(definitions[1].isVisible(values: ["clock": .bool(true), "style": .string("off")]))
    }

    func testSliderStepWiderThanItsRangeStillMoves() throws {
        let directory = try makeProject(#"{"general":{"properties":{"a":{"type":"slider","min":0.25,"max":0.75,"step":1,"value":0.75}}}}"#)
        XCTAssertEqual(WallpaperPropertyDefinition.load(projectDirectory: directory, languageCode: "en").first?.control, .slider(range: 0.25...0.75, step: 0.005))
    }

    /// Library folders come from saved path strings, whose URLs may or may not end in a slash.
    func testDefinitionsLoadHoweverTheFolderURLIsWrittenButNeverThroughALink() throws {
        let directory = try makeProject(#"{"general":{"properties":{"on":{"type":"bool","value":true}}}}"#)
        for hint in [URL.DirectoryHint.isDirectory, .notDirectory, .inferFromPath] {
            let url = URL(filePath: directory.path, directoryHint: hint)
            XCTAssertEqual(WallpaperPropertyDefinition.load(projectDirectory: url).map(\.id), ["on"])
        }
        let linked = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: linked) }
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "project.json"), withDestinationURL: directory.appending(path: "project.json"))
        XCTAssertTrue(WallpaperPropertyDefinition.load(projectDirectory: linked).isEmpty)
    }

    @MainActor
    func testSliderShowsAsManyDigitsAsItsStepNeeds() {
        XCTAssertEqual([5, 1, 0.5, 0.1, 0.01, 0.005, 0.000001].map(WallpaperSettingsSection.digits), [0, 0, 1, 1, 2, 3, 4])
    }

    func testPropertyValuesSurviveSaving() throws {
        let values: [String: WallpaperPropertyValue] = ["a": .bool(true), "b": .number(1), "c": .string("x")]
        XCTAssertEqual(try JSONDecoder().decode([String: WallpaperPropertyValue].self, from: JSONEncoder().encode(values)), values)
    }

    private func makeProject(_ json: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try Data(json.utf8).write(to: directory.appending(path: "project.json"))
        return directory
    }

    func testConditionsReadLikeTheOriginals() {
        let values: [String: WallpaperPropertyValue] = ["clock": .bool(true), "style": .string("digital"), "size": .number(3), "url": .string("https://a.b/c"), "pick": .string("2")]
        func shows(_ condition: String) -> Bool? { WallpaperCondition.evaluate(condition, values: values) }
        XCTAssertEqual(shows("clock.value == true"), true)
        XCTAssertEqual(shows("clock.value && (style.value != 'digital' || size.value >= 3)"), true)
        XCTAssertEqual(shows("!(clock.value)"), false)
        XCTAssertEqual(shows("size.value > 1 ? style.value === \"analog\" : true"), false)
        XCTAssertEqual(shows("url.value.startsWith('https://') && url.value.split('/').length == 4"), true)
        XCTAssertEqual(shows("pick.value == 2"), true)
        XCTAssertEqual(shows("pick.value === 2"), false)
        XCTAssertEqual(shows("clok.value == true"), false, "A misspelled setting has no value")
        XCTAssertNil(shows("Math.max(1, 2)"))
        XCTAssertNil(shows("clock.value =="))
    }
}

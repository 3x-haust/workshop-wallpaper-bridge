import XCTest
@testable import WorkshopWallpaperBridgeApp

/// What scripts hear and may do, with one text at the end that says what the others noted.
final class SceneScriptRulesTests: XCTestCase {
    private final class Stage {
        let runtime: SceneScriptWorkerRuntime
        var output: [String: Any] = [:], errors: [String] = []

        init(_ layers: [[String: Any]], _ more: [String: Any] = [:]) throws {
            runtime = try SceneScriptWorkerRuntime()
            let note: [String: Any] = ["id": 99, "kind": "text", "name": "note", "values": ["text": ""], "scripts": [["property": "text", "source": "export function update() { const said = (shared.said || []).join(' '); shared.said = []; return said; }"]]]
            try send(["configure": ["canvasSize": [200, 100], "scene": ["values": [:]], "userProperties": [:], "layers": layers + [note]].merging(more) { $1 }, "frame": ["time": 0]])
        }

        @discardableResult func send(_ request: [String: Any]) throws -> String {
            output = try XCTUnwrap(JSONSerialization.jsonObject(with: runtime.respond(to: JSONSerialization.data(withJSONObject: request))) as? [String: Any])
            errors += (output["errors"] as? [Any] ?? []).map { "\($0)" }
            return values(99)["text"] as? String ?? ""
        }
        func values(_ id: Int) -> [String: Any] { (output["layers"] as? [[String: Any]])?.first { $0["id"] as? Int == id }?["values"] as? [String: Any] ?? [:] }
        func said(_ time: Double, _ frame: [String: Any] = [:]) throws -> String { try send(["frame": ["time": time].merging(frame) { $1 }]) }
    }

    private static let say = "function say(what) { (shared.said ??= []).push(what); } "
    private func layer(_ id: Int, _ kind: String = "image", _ values: [String: Any] = [:], _ more: [String: Any] = [:], script: String) -> [String: Any] {
        ["id": id, "kind": kind, "name": "l\(id)", "size": [40, 40], "values": ["origin": "100 50 0"].merging(values) { $1 }, "scripts": [["property": "visible", "source": Self.say + script]]].merging(more) { $1 }
    }

    // MARK: Pointer

    private func listener(_ id: Int, at origin: String, _ values: [String: Any] = [:]) -> [String: Any] {
        layer(id, "image", ["origin": origin].merging(values) { $1 }, script: ["Enter", "Leave", "Move", "Down", "Up", "Click"].map { "export function cursor\($0)() { say('\(id)\($0)'); }" }.joined(separator: " "))
    }
    private func pointer(_ x: Double, _ y: Double = 50, down: Bool = false) -> [String: Any] { ["cursor": [x, y, 0], "cursorInside": true, "leftDown": down] }

    func testOnlyWhatIsPressedHearsOfThePointerWhileTheButtonIsDown() throws {
        let stage = try Stage([listener(1, at: "50 50 0"), listener(2, at: "150 50 0")])
        XCTAssertEqual(try stage.said(0.1, pointer(50)), "1Enter 1Move")
        XCTAssertEqual(try stage.said(0.2, pointer(50, down: true)), "1Down")
        XCTAssertEqual(try stage.said(0.3, pointer(150, down: true)), "1Move")
        XCTAssertEqual(try stage.said(0.4, pointer(150)), "2Enter 2Up 1Up 1Leave")
        XCTAssertEqual(try stage.said(0.5, pointer(150, down: true)), "2Down")
        XCTAssertEqual(try stage.said(0.6, pointer(150)), "2Up 2Click")
    }

    func testWhatLiesBehindACoverHearsNothing() throws {
        let stage = try Stage([listener(1, at: "50 50 0"), listener(2, at: "70 50 0", ["disablepropagation": true])])
        XCTAssertEqual(try stage.said(0.1, pointer(40)), "1Enter 1Move")
        XCTAssertEqual(try stage.said(0.2, pointer(60)), "2Enter 2Move")
        XCTAssertEqual(try stage.said(0.3, pointer(195)), "2Leave 1Leave")
    }

    func testOneClickOpensOneThing() throws {
        let open = "function open(when) { try { say(when + engine.openUserShortcut('go')); } catch (error) { say(error.message.includes('more than one') ? when + 'twice' : when + 'outside'); } }"
        let script = "\(open) export function cursorDown() { open('down'); } export function cursorClick() { open('click'); } export function cursorMove() { open('move'); }"
        let stage = try Stage([layer(1, script: script)], ["userProperties": ["go": ["isbound": true, "commandtype": "website", "file": "example.com"]], "propertyTypes": ["go": "usershortcut"]])
        XCTAssertEqual(try stage.said(0.1, pointer(100)), "moveoutside")
        XCTAssertEqual(try stage.said(0.2, pointer(100, down: true)), "downtrue")
        XCTAssertEqual((stage.output["commands"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["go"])
        XCTAssertEqual(try stage.said(0.3, pointer(100)), "clicktwice")
        XCTAssertEqual(try stage.said(0.4, pointer(100, down: true)), "downtrue")
    }

    // MARK: Clocks

    private func animation(_ property: String, clock: Int = 0, mode: String = "loop", rate: Double = 1, events: [[String: Any]] = []) -> [String: Any] {
        ["property": property, "name": property, "frames": 10, "fps": 10, "mode": mode, "rate": rate, "start": 0, "clock": clock, "since": 0, "events": events, "curves": [[[0, 0, false, false, false], [10, 1, false, false, false]]]]
    }

    func testPropertiesOnOneClockStopAndJumpTogether() throws {
        let lead = layer(1, "image", [:], ["animations": [animation("alpha", clock: 3)]], script: """
        let turn = 0;
        export function update() { const a = thisLayer.getAnimation('alpha'); turn++; if (turn === 2) { a.rate = 5; a.pause(); } if (turn === 4) a.setFrame(50); if (turn === 5) a.play(); say(a.getFrame().toFixed(1)); }
        """)
        let other = layer(2, "image", [:], ["animations": [animation("alpha", clock: 3)]], script: "export function update() { say(thisLayer.alpha.toFixed(2) + thisLayer.getAnimation('alpha').isPlaying()); }")
        let stage = try Stage([lead, other])
        XCTAssertEqual(try stage.said(0.2), "2.0 0.20true")
        XCTAssertEqual(try stage.said(0.4), "4.0 0.40false")
        XCTAssertEqual(try stage.said(0.6), "4.0 0.40false"); XCTAssertEqual(stage.values(2)["frame:alpha"] as? Double, 4)
        XCTAssertEqual(try stage.said(0.8), "10.0 0.40false")
        XCTAssertEqual(try stage.said(1), "10.0 1.00true")
        XCTAssertEqual(try stage.said(1.3), "3.0 0.30true")
    }

    func testNamesOnFramesAreHeardBothWays() throws {
        func heard(_ mode: String, _ rate: Double, _ times: [Double]) throws -> [String] {
            let events = [0, 5, 10].map { ["frame": $0, "name": "f\($0)"] as [String: Any] }
            let stage = try Stage([layer(1, "image", [:], ["animations": [animation("alpha", mode: mode, rate: rate, events: events)]], script: "export function animationEvent(e) { say(e.name); }")])
            return try times.map { try stage.said($0) }
        }
        XCTAssertEqual(try heard("loop", 1, [0.3, 0.5, 0.7, 1.1]), ["f0", "", "f5", "f0 f10"])
        XCTAssertEqual(try heard("single", 1, [0.7, 1.5, 2]), ["f0 f5", "f10", ""])
        XCTAssertEqual(try heard("mirror", 1, [0.7, 1.2, 1.7, 2.1]), ["f0 f5", "f10", "f5", "f0"])
        XCTAssertEqual(try heard("loop", -1, [0.3, 0.7])[1], "f5")
    }

    // MARK: Cameras

    private func path(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": "p" + id, "visible": true, "frames": 10, "fps": 10, "mode": "single", "rate": 1, "start": 0, "paused": false, "clock": 0, "events": []].merging(more) { $1 }
    }
    private let camera = "export function cameraEvent(e) { say(e.type.replace('path', '').replace('camera', '') + (e.path || '')); } "

    func testACameraTellsOfItsPaths() throws {
        let more = ["paths": [path("a", ["events": [["frame": 5, "name": "half"]]]), path("b")]]
        let stage = try Stage([layer(1, "camera", ["queuemode": "sequential", "origin": "0 0 0"], more, script: camera + "export function animationEvent(e) { say(e.name); }")])
        XCTAssertEqual(try stage.said(0), "startedpa activated")
        XCTAssertEqual(try stage.said(0.6), "half"); XCTAssertEqual((stage.values(1)["path"] as? [Double])?.last ?? 0, 0.6, accuracy: 1e-9)
        XCTAssertEqual(try stage.said(1.1), "completedpa")
        XCTAssertEqual(try stage.said(1.2), "startedpb"); XCTAssertEqual((stage.values(1)["path"] as? [Double])?.first, 1)
        XCTAssertEqual(try stage.said(3), "completedpb"); XCTAssertEqual(try stage.said(3.1), "startedpa")
    }

    func testARoundThatDoesNotRepeatEndsOnce() throws {
        let stage = try Stage([layer(1, "camera", ["queuemode": "sequential", "repeatsequence": false, "disableaftercompletion": true], ["paths": [path("a")]], script: camera + "export function update() { say(String(thisLayer.isSequenceFinished())); }")])
        XCTAssertEqual(try stage.said(0), "startedpa activated false")
        XCTAssertEqual(try stage.said(2), "completedpa false")
        XCTAssertEqual(try stage.said(2.1), "allscompleted true"); XCTAssertEqual(stage.values(1)["visible"] as? Bool, false)
        XCTAssertEqual(try stage.said(2.2), "deactivated true"); XCTAssertEqual(try stage.said(2.3), "true")
    }

    func testScriptsChooseThePaths() throws {
        let script = camera + """
        let turn = 0;
        export function update() {
            turn++;
            if (turn === 1) say([thisLayer.getPathCount(), thisLayer.playPath('pc'), thisLayer.queuePath(0), thisLayer.queuePath('pb'), thisLayer.getPath({id: 'b'}).name, thisLayer.getPath('b')].join());
            if (turn === 2) { const p = thisLayer.getCurrentPath(); p.pause(); say(p.name + p.isPlaying() + p.clockSource); p.setFrame(99); say(p.getFrame()); p.play(); }
            if (turn === 4) { thisLayer.getPath(2).visible = true; say(thisLayer.playPath('pc')); }
            if (turn === 6) thisLayer.skipPath();
        }
        """
        let stage = try Stage([layer(1, "camera", ["queuemode": "sequential"], ["paths": [path("a"), path("b", ["mode": "loop"]), path("c", ["visible": false])]], script: script)])
        XCTAssertEqual(try stage.said(0), "startedpa activated 3,false,true,true,pb,")
        XCTAssertEqual(try stage.said(0.1), "pafalselocal 10")
        XCTAssertEqual(try stage.said(0.2), "completedpa")
        XCTAssertEqual(try stage.said(0.3), "startedpb true")
        XCTAssertEqual(try stage.said(0.4), "startedpc")
        XCTAssertEqual(try stage.said(0.5), "")
        XCTAssertEqual(try stage.said(0.6), "startedpa")
    }

    func testTheLastCameraThatIsShownIsLookedThrough() throws {
        let one = layer(1, "camera", script: "export function update() { say(thisScene.getActiveCamera().name); if (engine.runtime === 1) thisScene.setActiveCamera(thisLayer); if (engine.runtime === 2) thisLayer.visible = false; }")
        let stage = try Stage([one, layer(2, "camera", script: "")])
        XCTAssertEqual(try stage.said(0.5), "l2"); XCTAssertEqual(try stage.said(1), "l2"); XCTAssertEqual(try stage.said(2), "l1"); _ = try stage.said(3)
        XCTAssertEqual((stage.output["scene"] as? [String: Any]).map { $0["activecamera"] is NSNull }, true)
        XCTAssertEqual(stage.errors, [])
    }
}

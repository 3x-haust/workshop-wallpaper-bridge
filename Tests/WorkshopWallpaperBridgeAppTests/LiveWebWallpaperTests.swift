import AppKit
import WebKit
import XCTest
@testable import WorkshopWallpaperBridgeApp

@MainActor
final class LiveWebWallpaperTests: XCTestCase {
    func testOccludedWebAnimationFramesAndCSSTransitionsAdvanceAndPause() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:"web-clock-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path:"index.html")
        try """
        <style>#tile{width:40px;height:40px;background:red;transition:transform .2s}</style><div id=tile></div>
        <script>window.ticks=0;window.cancelledRan=false;
        const cancelled=requestAnimationFrame(()=>window.cancelledRan=true);cancelAnimationFrame(cancelled);
        function frame(){ticks++;requestAnimationFrame(frame);}requestAnimationFrame(frame);
        setTimeout(()=>document.querySelector('#tile').style.transform='scale(3)',150);</script>
        """.write(to:url,atomically:true,encoding:.utf8)
        let view = RestrictedWebWallpaperView(url:url,readAccessURL:root,frame:CGRect(x:0,y:0,width:600,height:400))
        let window = DesktopWallpaperWindow(contentRect:CGRect(x:-10000,y:-10000,width:600,height:400),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { view.prepareForClose();window.contentView=nil;window.close() }
        let deadline=Date().addingTimeInterval(5)
        var advanced=false
        while Date()<deadline {
            advanced=(try? await view.webView.evaluateJavaScript("ticks > 5 && document.querySelector('#tile').getBoundingClientRect().width > 110")) as? Bool == true
            if advanced {break}
            try await Task.sleep(for:.milliseconds(40))
        }
        XCTAssertTrue(advanced,"Occluded wallpapers must advance both JavaScript frames and CSS transitions")
        let cancelled = try await view.webView.evaluateJavaScript("cancelledRan") as? Bool
        XCTAssertEqual(cancelled,false)
        view.setPlaybackSuspended(true)
        try await Task.sleep(for:.milliseconds(100))
        let paused = try await view.webView.evaluateJavaScript("ticks") as? Int
        try await Task.sleep(for:.milliseconds(200))
        let stillPaused = try await view.webView.evaluateJavaScript("ticks") as? Int
        XCTAssertEqual(paused,stillPaused)
        view.setPlaybackSuspended(false)
        try await Task.sleep(for:.milliseconds(200))
        let resumed = try await view.webView.evaluateJavaScript("ticks") as? Int
        XCTAssertGreaterThan(try XCTUnwrap(resumed),try XCTUnwrap(paused))
    }

    private func open(_ html: String, files: [String: Data] = [:], size: CGSize = CGSize(width: 600, height: 400)) throws -> (RestrictedWebWallpaperView, DesktopWallpaperWindow) {
        let root = FileManager.default.temporaryDirectory.appending(path: "web-desktop-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for (name, data) in files { try data.write(to: root.appending(path: name)) }
        let url = root.appending(path: "index.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        let view = RestrictedWebWallpaperView(url: url, readAccessURL: root, frame: CGRect(origin: .zero, size: size))
        let window = DesktopWallpaperWindow(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return (view, window)
    }

    private func becomesTrue(_ view: RestrictedWebWallpaperView, _ expression: String) async throws -> Bool {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if (try? await view.webView.evaluateJavaScript(expression)) as? Bool == true { return true }
            try await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    /// Games read their pictures back from the canvas; other files stay out of reach.
    func testAPageDrawsWithItsOwnFilesAndReadsNoOthers() async throws {
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        let outside = URL(filePath: "/private/tmp/wwb-outside-\(UUID()).txt")
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let (view, window) = try open("""
        <script>window.result={};
        const read=(name,url)=>{const x=new XMLHttpRequest();x.open('GET',url);x.onload=()=>result[name]=x.responseText;x.onerror=()=>result[name]='blocked';x.send();};
        read('own','a%20(1).txt');read('outside','\(outside.absoluteString)');
        const system=new Image();system.onload=()=>result.system='loaded';system.onerror=()=>result.system='blocked';system.src='file:///System/Library/CoreServices/DefaultDesktop.heic';
        const picture=new Image();picture.onload=()=>{const c=document.createElement('canvas').getContext('2d');c.drawImage(picture,0,0);
        try{result.pixel=c.getImageData(0,0,1,1).data[0]>200?'red':'other'}catch(e){result.pixel=String(e)}};picture.src='p.png';</script>
        """, files: ["a (1).txt": Data("mine".utf8), "p.png": try XCTUnwrap(image.representation(using: .png, properties: [:]))])
        defer { view.prepareForClose(); window.contentView = nil; window.close() }
        _ = try await becomesTrue(view, "Object.keys(result).length === 4")
        let result = try await view.webView.evaluateJavaScript("result") as? [String: String]
        XCTAssertEqual(result, ["own": "mine", "outside": "blocked", "system": "blocked", "pixel": "red"])
    }

    func testAPageGetsEverythingTheOriginalTellsIt() async throws {
        let photos = FileManager.default.temporaryDirectory.appending(path: "web-photos-\(UUID())")
        try FileManager.default.createDirectory(at: photos.appending(path: "more"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: photos) }
        for name in ["a #1.png", "more/b.png", "notes.txt"] { try Data("x".utf8).write(to: photos.appending(path: name)) }
        let project = """
        {"general":{"properties":{
        "size":{"type":"slider","text":"Size","value":3,"min":0,"max":9},
        "picture":{"type":"file","text":"Picture","value":"","fileType":"image"},
        "all":{"type":"directory","text":"All","value":"","mode":"fetchall"},
        "some":{"type":"directory","text":"Some","value":"","mode":"ondemand"}}}}
        """
        let (view, window) = try open("""
        <script>window.log=[];window.told={};window.picked=[];
        window.wallpaperPropertyListener={
          applyUserProperties(p){log.push('user');Object.assign(told,p)},applyGeneralProperties(p){log.push('general');told.general=p},
          setPaused(p){log.push('paused '+p)},
          userDirectoryFilesAddedOrChanged(n,f){log.push('added '+n+' '+f.length);told.files=f},
          userDirectoryFilesRemoved(n,f){log.push('removed '+n+' '+f.length)}};
        wallpaperRegisterMediaStatusListener(e=>told.status=e.enabled);
        wallpaperRegisterMediaPropertiesListener(e=>told.song=e.title+' '+e.contentType);
        wallpaperRegisterMediaPlaybackListener(e=>told.isPlaying=e.state===wallpaperMediaIntegration.PLAYBACK_PLAYING);
        wallpaperRegisterMediaThumbnailListener(e=>told.cover=e.thumbnail.length>40&&e.primaryColor);
        const ask=()=>wallpaperRequestRandomFileForProperty('some',(n,f)=>picked.push(f));
        const read=async p=>{const i=new Image();return fetch('file:///'+p).then(r=>r.text())};</script>
        """, files: ["project.json": Data(project.utf8)])
        defer { view.prepareForClose(); window.contentView = nil; window.close() }
        let cover = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<8 { for y in 0..<8 { cover.setColor(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), atX: x, y: y) } }
        let artwork = try XCTUnwrap(cover.representation(using: .png, properties: [:]))
        view.mediaProvider = {
            WallpaperMediaSnapshot(enabled: true, state: 1, title: "Song", artist: "Someone", duration: 90, artwork: artwork, artworkRevision: "1", artworkColors: ArtworkColors(artwork))
        }
        let hasStarted = try await becomesTrue(view, "log.includes('general') && told.song === 'Song music' && told.status && told.isPlaying && told.cover === '#0000FF'")
        let first = try await view.webView.evaluateJavaScript("[JSON.stringify(log), JSON.stringify(told.size), JSON.stringify(told.general), String(told.song), String(told.cover)]") as? [String]
        XCTAssertTrue(hasStarted, "\(first ?? [])")
        XCTAssertEqual(first?[0], "[\"user\",\"general\"]")
        XCTAssertTrue(first?[1].contains("\"max\":9") == true && first?[1].contains("\"value\":3") == true, "The page gets the whole definition")
        XCTAssertTrue(first?[2].contains("\"language\"") == true && first?[2].contains("\"fps\"") == true)

        let root = view.webView.url!.deletingLastPathComponent().path
        var adjustments = WallpaperAdjustments()
        adjustments.properties = ["picture": .string(photos.path + "/a #1.png"), "all": .string(photos.path), "some": .string(photos.path)]
        WallpaperPropertyOverrides.shared.set(adjustments.properties, projectDirectory: root)
        view.applyAdjustments(adjustments)
        let isTold = try await becomesTrue(view, "log.includes('added all 2') && log.at(-1) === 'user' && told.picture.value.endsWith('a%20%231.png')")
        XCTAssertTrue(isTold)
        _ = try await view.webView.evaluateJavaScript("ask();ask();read(told.picture.value).then(t=>told.text=t);read(told.files[1]).then(t=>told.second=t);0")
        let isRead = try await becomesTrue(view, "told.text === 'x' && told.second === 'x' && picked.length === 2 && new Set(picked).size === 2 && picked.some(p => p.endsWith('a #1.png'))")
        XCTAssertTrue(isRead)
        adjustments.properties = [:]
        WallpaperPropertyOverrides.shared.set([:], projectDirectory: root)
        view.applyAdjustments(adjustments)
        let isGone = try await becomesTrue(view, "log.includes('removed all 2') && told.picture.value === ''")
        XCTAssertTrue(isGone)
    }

    func testAPageKeepsWhatItSavedForItsDisplay() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "web-kept-\(UUID())"), storage = UUID()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { @MainActor in try? FileManager.default.removeItem(at: root); try? await WKWebsiteDataStore.remove(forIdentifier: storage) }
        let url = root.appending(path: "index.html")
        try "<script>window.before=localStorage.getItem('room');localStorage.setItem('room','kitchen');</script>".write(to: url, atomically: true, encoding: .utf8)
        for (kept, expected) in [(storage, "null"), (storage, "kitchen"), (nil, "null")] as [(UUID?, String)] {
            let view = RestrictedWebWallpaperView(url: url, readAccessURL: root, frame: CGRect(x: 0, y: 0, width: 200, height: 200), storage: kept)
            let isExpected = try await becomesTrue(view, "String(window.before) === '\(expected)' && document.readyState === 'complete'")
            XCTAssertTrue(isExpected, expected)
            try await Task.sleep(for: .milliseconds(700))
            view.prepareForClose()
        }
    }

    func testVolumeAndPauseReachThePagesOwnSound() async throws {
        let (view, window) = try open("""
        <audio id=a></audio><script>
        const made=[],create=AudioContext.prototype.createGain;
        AudioContext.prototype.createGain=function(){const node=create.call(this);made.push(node);return node;};
        a.volume=0.5;const context=new AudioContext();const tone=new OscillatorNode(context);tone.connect(context.destination);tone.start();
        </script>
        """)
        defer { view.prepareForClose(); window.contentView = nil; window.close() }
        let isSilent = try await becomesTrue(view, "made.length === 1 && made[0].gain.value === 0 && a.volume === 0.5")
        XCTAssertTrue(isSilent, "Silent until shown, without the page noticing")
        view.setAudioEnabled(true, volume: 0.25)
        let isQuiet = try await becomesTrue(view, "made[0].gain.value === 0.25 && a.volume === 0.5")
        XCTAssertTrue(isQuiet)
        view.setAudioEnabled(false, volume: 0.25)
        let isMuted = try await becomesTrue(view, "made[0].gain.value === 0")
        XCTAssertTrue(isMuted)
    }

    func testClicksAndDragsOnTheDesktopReachTheWallpaper() async throws {
        let (view, window) = try open("""
        <body style="margin:0"><script>window.log=[];
        for (const name of ['mousedown','mousemove','mouseup','click'])
            addEventListener(name, e => { if (e.isTrusted) log.push([name, Math.round(e.clientX), Math.round(e.clientY)]); });
        window.ready=true;</script></body>
        """)
        defer { window.receivesDesktopClicks = false; view.prepareForClose(); window.contentView = nil; window.close() }
        let ready = try await becomesTrue(view, "window.ready === true")
        XCTAssertTrue(ready)
        func press(_ mirrored: Bool) async throws -> [[AnyHashable]] {
            window.isMirrored = mirrored
            _ = try await view.webView.evaluateJavaScript("log.length = 0")
            for (type, x) in [(NSEvent.EventType.leftMouseDown, 100.0), (.leftMouseDragged, 130), (.leftMouseUp, 130)] {
                window.receiveDesktopEvent(type, at: CGPoint(x: window.frame.minX + x, y: window.frame.minY + 300), clicks: 1)
                XCTAssertEqual(window.isPressedThroughDesktop, window.receivesDesktopClicks && type != .leftMouseUp)
                try await Task.sleep(for: .milliseconds(60))
            }
            return try await view.webView.evaluateJavaScript("log") as? [[AnyHashable]] ?? []
        }
        let ignored = try await press(false)
        XCTAssertTrue(ignored.isEmpty)
        XCTAssertFalse(view.receivesClicks)

        window.receivesDesktopClicks = true
        XCTAssertTrue(view.receivesClicks)
        XCTAssertTrue(window.ignoresMouseEvents, "Finder's desktop must keep working")
        let events = try await press(false)
        XCTAssertEqual(events, [["mousedown", 100, 100], ["mousemove", 130, 100], ["mouseup", 130, 100], ["click", 130, 100]])
        let mirrored = try await press(true)
        XCTAssertEqual(mirrored.first, ["mousedown", 500, 100])
    }

    func testAPictureMadeForASmallerScreenCoversALargerOneButPatternsRepeat() async throws {
        func picture(_ width: Int, _ height: Int) throws -> Data {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3,
                hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let (view, window) = try open("""
        <style>body{margin:0} div{position:absolute;left:0;top:0;width:100%;height:100%}
        #photo{background:url(photo.png)} #pattern{background:url(pattern.png)} #own{background:url(photo.png) no-repeat}
        #small{background:url(photo.png);height:50%}</style><div id=photo></div><div id=pattern></div><div id=own></div><div id=small></div>
        """, files: ["photo.png": picture(1920, 1080), "pattern.png": picture(512, 512)], size: CGSize(width: 1728, height: 1117))
        defer { view.prepareForClose(); window.contentView = nil; window.close() }
        let covers = try await becomesTrue(view, "getComputedStyle(document.querySelector('#photo')).backgroundSize === 'cover'")
        XCTAssertTrue(covers)
        let others = try await view.webView.evaluateJavaScript("['pattern','own','small'].map(id => getComputedStyle(document.getElementById(id)).backgroundSize)") as? [String]
        XCTAssertEqual(others, ["auto", "auto", "auto"])
    }

    func testLocalWebGLClockAndAudioBridgeInActualWebView() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path:"Examples/live-web")
        let view = RestrictedWebWallpaperView(url:root.appending(path:"index.html"),readAccessURL:root,frame:CGRect(x:0,y:0,width:960,height:600))
        let window = NSWindow(contentRect:CGRect(x:-10000,y:-10000,width:960,height:600),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { view.prepareForClose();window.contentView=nil;window.close() }
        let deadline = Date().addingTimeInterval(8)
        var ready = false
        while Date() < deadline {
            ready = (try? await view.webView.evaluateJavaScript("document.querySelector('time')?.textContent?.length > 0")) as? Bool == true
            if ready { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertTrue(ready)
        let result = try await view.webView.callAsyncJavaScript("""
        window.__wwbFrame(Array(128).fill(0.5), [0.5,0.5], true);
        return {webgl:gl.getError()===gl.NO_ERROR, audio:audio.length, level:audio[64], clock:document.querySelector('time').textContent};
        """, in:nil, contentWorld:.page) as? [String:Any]
        XCTAssertEqual(result?["webgl"] as? Bool,true)
        XCTAssertEqual(result?["audio"] as? Int,128)
        XCTAssertEqual(result?["level"] as? Double,0.5)
        XCTAssertFalse((result?["clock"] as? String ?? "").isEmpty)
        let originalValue = try await view.webView.evaluateJavaScript("ry")
        let originalRotation = try XCTUnwrap(originalValue as? Double)
        for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].enumerated() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:CGPoint(x:480 + index * 50,y:300),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:index,clickCount:1,pressure:1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(80))
        }
        // The page hears of the mouse in its own process, which can take a while on a busy Mac.
        _ = try await becomesTrue(view, "ry !== \(originalRotation)")
        let draggedValue = try await view.webView.evaluateJavaScript("ry")
        let draggedRotation = try XCTUnwrap(draggedValue as? Double)
        XCTAssertNotEqual(draggedRotation, originalRotation, "Native mouse dragging must rotate the WebGL cube")
        if let output = ProcessInfo.processInfo.environment["WWB_WEB_SNAPSHOT"] {
            let image = try await view.webView.takeSnapshot(configuration:nil)
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:URL(filePath:output))
        }
    }
}

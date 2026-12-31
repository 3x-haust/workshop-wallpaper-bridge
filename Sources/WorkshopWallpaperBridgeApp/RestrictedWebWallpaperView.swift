import AppKit
import WebKit
import WorkshopWallpaperCore

@MainActor
private final class ClickAcceptingWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class WallpaperGestureObserver: NSObject, WKScriptMessageHandler {
    var receive: ((WKScriptMessage) -> Void)?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) { receive?(message) }
}

/// What the page asks the app for.
@MainActor
private final class WallpaperPageMessages: NSObject, WKScriptMessageHandlerWithReply {
    weak var view: RestrictedWebWallpaperView?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let view, message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { replyHandler("", nil); return }
        switch body["kind"] as? String {
        case "media": view.listenToMedia(); replyHandler("", nil)
        case "file":
            let name = body["property"] as? String ?? ""
            Task { replyHandler(await view.randomFile(for: name), nil) }
        default: replyHandler("", nil)
        }
    }
}

extension Notification.Name { static let wallpaperGeneralSettingsChanged = Notification.Name("dev.3xhaust.wwb.general-settings-changed") }

@MainActor
final class RestrictedWebWallpaperView: NSView, WKNavigationDelegate, WKUIDelegate, PausableWallpaperContent, WallpaperContentLifecycle, WallpaperContentPreparing, AdjustableWallpaperContent,
    AudioControllableWallpaperContent {
    private(set) var webView: WKWebView
    private var frameTimer: Timer?
    private var audioConsumer: UUID?
    private var isSuspended = false
    private var closed = false
    private var appliedProperties: [String: WallpaperPropertyValue] = [:]
    private var readinessHandler: ((Result<Void, Error>) -> Void)?
    private var readinessResult: Result<Void, Error>?
    private var frameInFlight = false
    /// Silent until the wallpaper is shown.
    private var loudness = 0.0
    private struct Folder { let kind: WallpaperUserFileKind, isWhole: Bool }
    private let files: WebWallpaperFiles
    private var folders: [String: Folder] = [:]
    private var folderTimer: Timer?
    private var telling: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?
    var mediaProvider: () -> WallpaperMediaSnapshot = { MusicMetadataSource.shared.snapshot }
    private var mediaConsumer: UUID?
    private var isMediaWanted = false
    private var toldArtwork: String?
    private var frameCount = 0
    private let url: URL
    private let readAccessURL: URL
    private var lastUserGesture = Date.distantPast
    private(set) var pendingExternalURL: URL?
    private var externalLinkBar: NSView?
    var externalURLOpener: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// All web wallpapers of a display share what they keep between starts; without a `storage` nothing is kept.
    init(url: URL, readAccessURL: URL, frame: CGRect, storage: UUID? = nil) {
        files = WebWallpaperFiles(project: readAccessURL)
        self.url = url
        self.readAccessURL = readAccessURL
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = storage.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Desktop windows are often considered inactive/occluded by WebKit.
        // Keep wallpaper scripts progressing; our playback controls own pause.
        configuration.preferences.inactiveSchedulingPolicy = .none
        // Without it a page may show its own pictures but not draw with them, which leaves games and canvases black.
        // The sandbox still keeps it to its folder, and `rules` to that folder and off the network.
        if configuration.preferences.responds(to: NSSelectorFromString("_setAllowFileAccessFromFileURLs:")) {
            configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.bridgeSource, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        webView = ClickAcceptingWebView(frame: frame, configuration: configuration)
        super.init(frame: frame)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        let gestureObserver = WallpaperGestureObserver()
        gestureObserver.receive = { [weak self] message in
            guard let self, !self.closed, let source = message.frameInfo.request.url, self.isLocalProjectURL(source) else { return }
            self.lastUserGesture = Date()
        }
        configuration.userContentController.add(gestureObserver, contentWorld:.defaultClient, name:"wallpaperGesture")
        configuration.userContentController.addUserScript(WKUserScript(source:"""
        addEventListener('click', event => {
            if (event.isTrusted) window.webkit.messageHandlers.wallpaperGesture.postMessage(null);
        }, true);
        """,injectionTime:.atDocumentStart,forMainFrameOnly:false,in:.defaultClient))
        let pageMessages = WallpaperPageMessages()
        pageMessages.view = self
        configuration.userContentController.addScriptMessageHandler(pageMessages, contentWorld: .page, name: "wallpaperBridge")
        settingsObserver = NotificationCenter.default.addObserver(forName: .wallpaperGeneralSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.frameTimer != nil else { return }
                Task { await self.tellGeneral() }
            }
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.backdropSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient
        ))
        addSubview(webView)
        installRemoteBlockerAndLoad()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        webView.frame = bounds
        if let externalLinkBar {
            externalLinkBar.setFrameOrigin(CGPoint(x:12,y:bounds.height-externalLinkBar.frame.height-12))
        }
    }

    func setPlaybackSuspended(_ suspended: Bool) {
        isSuspended = suspended
        webView.configuration.preferences.inactiveSchedulingPolicy = suspended ? .suspend : .none
        webView.callAsyncJavaScript("window.__wwbSetPaused?.(paused);", arguments:["paused":suspended], in:nil, in:.page) { _ in }
        if suspended {
            if let audioConsumer { SystemAudioAnalysis.shared.release(audioConsumer) }
            audioConsumer = nil
            if let mediaConsumer { MusicMetadataSource.shared.release(mediaConsumer) }
            mediaConsumer = nil
        } else {
            if frameTimer != nil, audioConsumer == nil { audioConsumer = SystemAudioAnalysis.shared.acquire() }
            if isMediaWanted, mediaConsumer == nil { mediaConsumer = MusicMetadataSource.shared.acquire() }
        }
        let command = suspended
            ? "document.querySelectorAll('video,audio').forEach((item) => item.pause())"
            : "document.querySelectorAll('video,audio').forEach((item) => item.play().catch(() => {}))"
        webView.evaluateJavaScript(command)
    }

    func setAudioEnabled(_ enabled: Bool, volume: Double) {
        loudness = enabled ? min(1, max(0, volume)) : 0
        webView.callAsyncJavaScript("window.__wwbSetLoudness?.(value);", arguments: ["value": loudness], in: nil, in: .page) { _ in }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let targetURL = navigationAction.request.url
        let allowed = targetURL.map(isLocalProjectURL) ?? false
        if !allowed {
            offerExternalPage(navigationAction)
            if navigationAction.targetFrame?.isMainFrame == true {
                finishReadiness(.failure(WallpaperPreparationError(message: "The web entrypoint is outside the local project.")))
            }
        }
        decisionHandler(allowed ? .allow : .cancel)
    }

    private func isLocalProjectURL(_ candidate: URL) -> Bool {
        let root = readAccessURL.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return candidate.isFileURL && candidate.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        offerExternalPage(navigationAction)
        return nil
    }

    private func offerExternalPage(_ action: WKNavigationAction) {
        guard !closed, let url = action.request.url, ["https","http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, url.user == nil, url.password == nil,
              action.navigationType == .linkActivated || Date().timeIntervalSince(lastUserGesture) < 1 else { return }
        lastUserGesture = .distantPast
        pendingExternalURL = url
        externalLinkBar?.removeFromSuperview()
        let language = AppLanguage(rawValue: UserDefaults.standard.string(forKey:"language") ?? "") ?? .system
        let button = NSButton(title:String(format:Localization.string("web.openExternal",language:language),host),target:self,action:#selector(openRequestedExternalPage))
        button.bezelStyle = .rounded
        let dismiss = NSButton(title:Localization.string("common.cancel",language:language),target:self,action:#selector(dismissExternalPage))
        let stack = NSStackView(views:[button,dismiss])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top:8,left:8,bottom:8,right:8)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        stack.layer?.cornerRadius = 8
        stack.setFrameSize(stack.fittingSize)
        externalLinkBar = stack
        addSubview(stack)
        needsLayout = true
    }

    @objc func openRequestedExternalPage() {
        guard let pendingExternalURL else { return }
        externalURLOpener(pendingExternalURL)
        dismissExternalPage()
    }

    @objc private func dismissExternalPage() {
        pendingExternalURL = nil
        externalLinkBar?.removeFromSuperview()
        externalLinkBar = nil
    }

    func applyAdjustments(_ adjustments: WallpaperAdjustments) {
        guard adjustments.properties != appliedProperties else { return }
        let previous = appliedProperties
        appliedProperties = adjustments.properties
        guard frameTimer != nil else { return }
        // Only what changed, as the wallpaper would receive it from its settings panel.
        tell(Set(previous.keys).union(appliedProperties.keys).filter { previous[$0] != appliedProperties[$0] })
    }

    // MARK: What the page is told

    /// One after another, so that a later change never overtakes an earlier one. `nil` tells everything, after loading.
    private func tell(_ names: Set<String>?) {
        let before = telling
        telling = Task { [weak self] in
            await before?.value
            await self?.send(names)
        }
    }

    private func send(_ names: Set<String>?) async {
        let values = SceneScriptSession.projectProperties(at: readAccessURL)
        var properties = (WallpaperProjectFile.general(at: readAccessURL)["properties"] as? [String: [String: Any]] ?? [:])
            .filter { names?.contains($0.key) ?? true }
        for (name, property) in properties {
            guard let value = values[name] else { continue }
            properties[name]!["value"] = value
            let kind = WallpaperUserFileKind(property["fileType"] ?? property["filetype"]), path = value as? String ?? ""
            switch (property["type"] as? String)?.lowercased() {
            case "file":
                // Files the author ships are named from the page's own folder.
                properties[name]!["value"] = path.isEmpty ? "" : path.hasPrefix("/") ? await files.file(path, for: name)
                    : WebWallpaperFiles.escaped(readAccessURL.appending(path: path))
            case "directory":
                let isWhole = (property["mode"] as? String)?.lowercased() == "fetchall"
                if isWhole { await call("userDirectoryFilesRemoved", name, await files.forget(name)) }
                await files.open(path, for: name)
                folders[name] = Folder(kind: kind, isWhole: isWhole && !path.isEmpty)
                if isWhole { await call("userDirectoryFilesAddedOrChanged", name, await files.changes(for: name, kind: kind).added) }
                properties[name]!["value"] = path.isEmpty ? "" : WebWallpaperFiles.escaped(URL(filePath: path))
            default: break
            }
        }
        guard !closed else { return }
        if names == nil || !properties.isEmpty {
            await run("window.wallpaperPropertyListener?.applyUserProperties?.(properties);", ["properties": properties])
        }
        guard names == nil else { return }
        await tellGeneral()
        await run("window.__wwbSetPaused?.(paused, true); window.__wwbSetLoudness?.(loudness);", ["paused": isSuspended, "loudness": loudness])
        watchFolders()
        finishReadiness(.success(()))
    }

    private func tellGeneral() async {
        await run("window.wallpaperPropertyListener?.applyGeneralProperties?.(general);",
                  ["general": ["fps": Int(RenderQuality.current.framesPerSecond.rounded()), "language": AppLanguage.current.wallpaperCode] as [String: Any]])
    }

    private func call(_ event: String, _ property: String, _ names: [String]) async {
        for start in stride(from: 0, to: names.count, by: 200) {
            await run("window.wallpaperPropertyListener?.[event]?.(property, files);",
                      ["event": event, "property": property, "files": Array(names[start..<min(start + 200, names.count)])])
        }
    }

    private func run(_ script: String, _ arguments: [String: Any]) async {
        guard !closed else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { _ in done.resume() }
        }
    }

    private func watchFolders() {
        folderTimer?.invalidate()
        folderTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.lookIntoFolders() }
        }
    }

    private func lookIntoFolders() {
        guard !closed, !isSuspended, folders.contains(where: { $0.value.isWhole }) else { return }
        let before = telling
        telling = Task { [weak self] in
            await before?.value
            guard let self else { return }
            for (name, folder) in self.folders where folder.isWhole {
                let change = await self.files.changes(for: name, kind: folder.kind)
                await self.call("userDirectoryFilesRemoved", name, change.removed)
                await self.call("userDirectoryFilesAddedOrChanged", name, change.added)
            }
        }
    }

    fileprivate func randomFile(for name: String) async -> String {
        guard !closed, let folder = folders[name] else { return "" }
        return await files.random(for: name, kind: folder.kind)
    }

    fileprivate func listenToMedia() {
        guard !closed else { return }
        isMediaWanted = true; toldArtwork = nil
        if mediaConsumer == nil, !isSuspended { mediaConsumer = MusicMetadataSource.shared.acquire() }
        tellMedia()
    }

    private func tellMedia() {
        guard isMediaWanted, !closed, !isSuspended else { return }
        let media = mediaProvider(), frame = media.frame()
        var state: [String: Any] = [
            "status": ["enabled": media.enabled],
            "properties": ["title": media.title, "artist": media.artist, "subTitle": "", "albumTitle": media.albumTitle,
                           "albumArtist": media.albumArtist, "genres": "", "contentType": media.title.isEmpty ? "" : "music"],
            "playback": ["state": media.state]
        ]
        if media.duration > 0 { state["timeline"] = ["position": Int(frame["position"] as? Double ?? 0), "duration": Int(media.duration)] }
        if toldArtwork != media.artworkRevision {
            toldArtwork = media.artworkRevision
            let picture = media.artwork.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
            var thumbnail = ["thumbnail": "data:image/png;base64," + (picture?.base64EncodedString() ?? "")]
            for (name, color) in zip(["primaryColor", "secondaryColor", "tertiaryColor", "textColor", "highContrastColor"], media.artworkColors.all) {
                thumbnail[name] = ArtworkColors.hex(color)
            }
            state["thumbnail"] = thumbnail
        }
        webView.callAsyncJavaScript("window.__wwbMedia?.(state);", arguments: ["state": state], in: nil, in: .page) { _ in }
    }

    /// The page asks for neither the camera nor the microphone.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !closed else { return }
        if !isSuspended, audioConsumer == nil { audioConsumer = SystemAudioAnalysis.shared.acquire() }
        frameTimer?.invalidate()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sendFrame() }
        }
        if let frameTimer { RunLoop.main.add(frameTimer, forMode: .common) }
        tell(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishReadiness(.failure(error))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishReadiness(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishReadiness(.failure(WallpaperPreparationError(message: "The web wallpaper process terminated during loading.")))
    }

    private func sendFrame() {
        frameCount += 1
        if frameCount % 15 == 0 { tellMedia() }
        guard !closed, !isSuspended, !frameInFlight else { return }
        frameInFlight = true
        let audio = SystemAudioAnalysis.shared.isListening ? SystemAudioAnalysis.shared.currentSpectrum : nil
        let local = pointerLocation ?? .zero
        let isPressed = (window as? DesktopWallpaperWindow)?.isPressedThroughDesktop == true
        let cursor: [Double] = [Double(local.x / max(1,bounds.width)), Double(1 - local.y / max(1,bounds.height))]
        webView.callAsyncJavaScript("window.__wwbFrame?.(audio, cursor, passive);",
            arguments: ["audio": audio.map { $0.left + $0.right } ?? [], "cursor": cursor,
                        "passive": window?.ignoresMouseEvents == true && bounds.contains(local) && !isPressed],
            in: nil, in: .page
        ) { [weak self] _ in self?.frameInFlight = false }
    }

    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) {
        guard !closed else { return }
        if let readinessResult { completion(readinessResult) } else { readinessHandler = completion }
    }

    private func finishReadiness(_ result: Result<Void, Error>) {
        guard !closed, readinessResult == nil else { return }
        readinessResult = result
        let handler = readinessHandler
        readinessHandler = nil
        handler?(result)
    }

    func prepareForClose() {
        closed = true
        readinessHandler = nil
        frameTimer?.invalidate()
        frameTimer = nil
        folderTimer?.invalidate()
        folderTimer = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        if let mediaConsumer { MusicMetadataSource.shared.release(mediaConsumer) }
        mediaConsumer = nil
        if let audioConsumer { SystemAudioAnalysis.shared.release(audioConsumer) }
        audioConsumer = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName:"wallpaperGesture",contentWorld:.defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "wallpaperBridge", contentWorld: .page)
        dismissExternalPage()
    }

    /// Pages made for a 1080p screen often fill it with one picture that simply repeats on anything larger.
    /// Only a picture that size, on something as large as the screen, is stretched to cover it; patterns still repeat.
    static let backdropSource = #"""
    (() => {
        const stretched = new Set();
        async function cover() {
            for (const element of [...document.querySelectorAll('html, body, body *')].slice(0, 2000)) {
                const isPage = element === document.documentElement || element === document.body;
                if (stretched.has(element)) { element.style.backgroundSize = ''; stretched.delete(element); }
                const style = getComputedStyle(element), url = /^url\("([^"]+)"\)$/.exec(style.backgroundImage)?.[1];
                if (!url || style.backgroundRepeat !== 'repeat' || style.backgroundSize !== 'auto') continue;
                const box = element.getBoundingClientRect(), width = isPage ? innerWidth : box.width, height = isPage ? innerHeight : box.height;
                if (width < innerWidth || height < innerHeight) continue;
                const picture = new Image();
                picture.src = url;
                try { await picture.decode(); } catch { continue; }
                const isPicture = picture.naturalWidth >= 1280 && picture.naturalWidth >= picture.naturalHeight * 1.2;
                if (!isPicture || (picture.naturalWidth >= width && picture.naturalHeight >= height)) continue;
                element.style.backgroundSize = 'cover';
                stretched.add(element);
            }
        }
        addEventListener('load', cover);
        addEventListener('resize', cover);
    })();
    """#

    static let bridgeSource = #"""
    (() => {
        let audioListener, lastX, lastY;
        let paused = false, nextFrameID = 1;
        const nativeRequestFrame = window.requestAnimationFrame.bind(window);
        const nativeCancelFrame = window.cancelAnimationFrame.bind(window);
        const frames = new Map();
        const hiddenAnimations = new Map();
        function runFrame(id, timestamp) {
            const entry = frames.get(id);
            if (!entry || paused) return;
            frames.delete(id);
            entry.callback(timestamp);
        }
        window.requestAnimationFrame = callback => {
            if (typeof callback !== 'function') throw new TypeError('Animation callback must be a function');
            const id = nextFrameID++;
            const entry = {callback, nativeID: null};
            frames.set(id, entry);
            if (!paused) entry.nativeID = nativeRequestFrame(time => runFrame(id, time));
            return id;
        };
        window.cancelAnimationFrame = id => {
            const entry = frames.get(id);
            if (!entry) return;
            if (entry.nativeID !== null) nativeCancelFrame(entry.nativeID);
            frames.delete(id);
        };
        // The app's volume on top of the page's own, for media elements and for sound the page mixes itself.
        let loudness = 0;
        const sounding = HTMLMediaElement.prototype, volume = Object.getOwnPropertyDescriptor(sounding, 'volume');
        const wanted = new WeakMap(), mixed = new WeakSet(), players = new Set(), outputs = new Map(), stopped = new Set();
        const nativePlay = sounding.play;
        function applyLoudness(player) {
            if (!wanted.has(player)) wanted.set(player, volume.get.call(player));
            volume.set.call(player, mixed.has(player) ? wanted.get(player) : wanted.get(player) * loudness);
        }
        function meet(player) {
            if (![...players].some(known => known.deref() === player)) players.add(new WeakRef(player));
            applyLoudness(player);
        }
        Object.defineProperty(sounding, 'volume', {
            configurable: true, enumerable: true,
            get() { return wanted.has(this) ? wanted.get(this) : volume.get.call(this); },
            set(value) {
                if (!(value >= 0 && value <= 1)) { volume.set.call(this, value); return; }
                wanted.set(this, Number(value)); meet(this);
            }
        });
        sounding.play = function () { meet(this); return nativePlay.call(this); };
        addEventListener('play', event => { if (event.target instanceof HTMLMediaElement) meet(event.target); }, true);
        if (window.AudioNode) {
            const connect = AudioNode.prototype.connect, disconnect = AudioNode.prototype.disconnect;
            const isOutput = node => node instanceof AudioDestinationNode && !(window.OfflineAudioContext && node.context instanceof OfflineAudioContext);
            const output = context => {
                if (!outputs.has(context)) {
                    const gain = context.createGain();
                    gain.gain.value = loudness;
                    connect.call(gain, context.destination);
                    outputs.set(context, gain);
                    if (paused && context.state === 'running') { stopped.add(context); context.suspend(); }
                }
                return outputs.get(context);
            };
            AudioNode.prototype.connect = function (target, ...rest) {
                if (!isOutput(target)) return connect.call(this, target, ...rest);
                connect.call(this, output(target.context), ...rest.slice(0, 1));
                return target;
            };
            AudioNode.prototype.disconnect = function (target, ...rest) {
                return isOutput(target) ? disconnect.call(this, output(target.context), ...rest) : disconnect.call(this, ...arguments);
            };
            const fromMedia = AudioContext.prototype.createMediaElementSource;
            AudioContext.prototype.createMediaElementSource = function (player) {
                const source = fromMedia.call(this, player);
                mixed.add(player); applyLoudness(player);
                return source;
            };
        }
        window.__wwbSetLoudness = value => {
            loudness = value;
            document.querySelectorAll('video,audio').forEach(meet);
            for (const known of players) { const player = known.deref(); if (player) applyLoudness(player); else players.delete(known); }
            for (const gain of outputs.values()) gain.gain.value = value;
        };
        window.__wwbSetPaused = (value, isStart) => {
            const isNews = paused !== !!value;
            paused = !!value;
            if (paused) {
                for (const context of outputs.keys()) if (context.state === 'running') { stopped.add(context); context.suspend(); }
            } else {
                for (const context of stopped) context.resume();
                stopped.clear();
            }
            hiddenAnimations.clear();
            for (const [id, entry] of frames) {
                if (entry.nativeID !== null) nativeCancelFrame(entry.nativeID);
                entry.nativeID = paused ? null : nativeRequestFrame(time => runFrame(id, time));
            }
            if (isStart ? paused : isNews) window.wallpaperPropertyListener?.setPaused?.(paused);
        };
        function runHiddenFrames() {
            if (paused || document.visibilityState !== 'hidden') { hiddenAnimations.clear(); return; }
            const timestamp = performance.now();
            // Snapshot before invoking callbacks so frames requested from a
            // callback wait until the next native tick, like browser RAF.
            for (const [id, entry] of Array.from(frames)) {
                if (entry.nativeID !== null) nativeCancelFrame(entry.nativeID);
                try { runFrame(id, timestamp); } catch (error) { console.error(error); }
            }
            // WebKit can also stall the document timeline for CSS transitions
            // in an occluded wallpaper. Advance only clocks that did not move
            // on their own; preserve deliberate pauses, seeks and scroll timelines.
            const active = new Set(document.getAnimations());
            for (const animation of active) {
                if (animation.playState !== 'running' || animation.timeline !== document.timeline) {
                    hiddenAnimations.delete(animation); continue;
                }
                let current = animation.currentTime ?? 0;
                if (typeof current !== 'number') continue;
                const previous = hiddenAnimations.get(animation);
                if (previous && Math.abs(current - previous.time) < 0.01) {
                    current += Math.max(0, timestamp - previous.timestamp) * animation.playbackRate;
                    animation.currentTime = current;
                }
                hiddenAnimations.set(animation, {time:current, timestamp});
            }
            for (const animation of hiddenAnimations.keys()) if (!active.has(animation)) hiddenAnimations.delete(animation);
        }
        const ask = message => window.webkit.messageHandlers.wallpaperBridge.postMessage(message).catch(() => '');
        window.wallpaperGetUtilities = () => ({isScreensaver: () => false, isWallpaper: () => true});
        window.wallpaperRequestRandomFileForProperty = (property, callback) => {
            if (typeof callback === 'function') ask({kind: 'file', property: String(property)}).then(path => callback(property, path || ''));
        };
        window.wallpaperMediaIntegration = Object.freeze({PLAYBACK_STOPPED: 0, PLAYBACK_PLAYING: 1, PLAYBACK_PAUSED: 2,
            playback: Object.freeze({STOPPED: 0, PLAYING: 1, PAUSED: 2})});
        const media = {}, mediaListeners = {}, told = {};
        function tellMedia(kind) {
            const event = media[kind], text = JSON.stringify(event);
            if (!event || !mediaListeners[kind] || told[kind] === text) return;
            const isFirst = told[kind] === undefined;
            told[kind] = text;
            if (kind === 'playback' && isFirst && event.state === 0) return;
            try { mediaListeners[kind](event); } catch (error) { console.error(error); }
        }
        for (const [name, kind] of [['Status', 'status'], ['Properties', 'properties'], ['Thumbnail', 'thumbnail'], ['Playback', 'playback'], ['Timeline', 'timeline']]) {
            window[`wallpaperRegisterMedia${name}Listener`] = callback => {
                if (typeof callback !== 'function') throw new TypeError('Media listener must be a function');
                mediaListeners[kind] = callback; delete told[kind];
                ask({kind: 'media'});
            };
        }
        window.__wwbMedia = state => { Object.assign(media, state); Object.keys(state).forEach(tellMedia); };
        // An image that is not there yet is drawn as nothing; elsewhere this stops the page.
        for (const type of [window.WebGLRenderingContext, window.WebGL2RenderingContext]) {
            const draw = type?.prototype.texImage2D;
            if (draw) type.prototype.texImage2D = function (...values) { if (values.length !== 6 || values[5] != null) return draw.apply(this, values); };
        }
        window.wallpaperRegisterAudioListener = callback => {
            if (typeof callback !== 'function') throw new TypeError('Audio listener must be a function');
            audioListener = callback;
        };
        window.__wwbFrame = (audio, cursor, passive) => {
            runHiddenFrames();
            if (audioListener && audio.length) { try { audioListener(audio); } catch (_) {} }
            if (!passive) return;
            const x = cursor[0] * innerWidth, y = cursor[1] * innerHeight;
            if (x === lastX && y === lastY) return;
            const target = document.elementFromPoint(x,y) || document;
            target.dispatchEvent(new MouseEvent('mousemove', {clientX:x, clientY:y, bubbles:true}));
            target.dispatchEvent(new PointerEvent('pointermove', {clientX:x, clientY:y, bubbles:true, pointerId:1, pointerType:'mouse'}));
            lastX=x; lastY=y;
        };
    })();
    """#

    /// Of the files only the wallpaper's own.
    static func rules(for folder: URL) -> String {
        let special = Set(#"\.^$|?*+()[]{}"#)
        let folders = Set([folder.standardizedFileURL, folder.standardizedFileURL.resolvingSymlinksInPath(), folder]
            .map { URL(filePath: $0.path, directoryHint: .isDirectory).absoluteString })
        func rule(_ filter: String, _ action: String) -> [String: Any] {
            ["trigger": ["url-filter": filter, "url-filter-is-case-sensitive": true], "action": ["type": action]]
        }
        let own = folders.sorted().map { address in
            rule("^" + address.map { special.contains($0) ? "\\\($0)" : String($0) }.joined(), "ignore-previous-rules")
        }
        let rules = [rule("^file:", "block")] + own
        return (try? JSONSerialization.data(withJSONObject: rules)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private func installRemoteBlockerAndLoad() {
        let rules = Self.rules(for: readAccessURL)
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "dev.3xhaust.WorkshopWallpaperBridge.OwnFiles",
            encodedContentRuleList: rules
        ) { [weak self] ruleList, error in
            DispatchQueue.main.async {
                guard let self, !self.closed else {
                    return
                }
                guard error == nil, let ruleList else {
                    self.finishReadiness(.failure(error ?? WallpaperPreparationError(message: "The web wallpaper content rules could not be loaded.")))
                    return
                }
                self.webView.configuration.userContentController.add(ruleList)
                self.webView.loadFileURL(self.url, allowingReadAccessTo: self.readAccessURL)
            }
        }
    }
}

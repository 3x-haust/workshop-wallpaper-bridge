import SwiftUI
import WorkshopWallpaperCore

private enum SettingsPage: String, CaseIterable { case performance, general, about }

struct SettingsTabView: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject private var workshop: WorkshopViewModel
    @ObservedObject private var audioAnalysis = SystemAudioAnalysis.shared
    @ObservedObject private var hearing = DesktopObserver.hearing
    @ObservedObject private var musicMetadata = MusicMetadataSource.shared
    let onClose: () -> Void
    @State private var page = SettingsPage.performance
    /// Nothing changes before OK.
    @State private var draft: EngineSettings
    @State private var editor: Editor?
    @State private var asksToReset = false

    private enum Editor { case rules, shortcuts }

    init(model: AppViewModel, onClose: @escaping () -> Void) {
        self.model = model
        workshop = model.workshop
        self.onClose = onClose
        _draft = State(initialValue: model.engineSettings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowserTitle(text: model.L("app.title") + " " + model.L("settings.window")).padding(.leading, 60).padding(.top, 2).frame(height: 33.5)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(SettingsPage.allCases, id: \.self) { item in
                    BrowserTab(title: model.L("settings.tab.\(item.rawValue)"), isSelected: page == item) { page = item }
                }
                Spacer()
            }
            .padding(.horizontal, 13).frame(height: 34, alignment: .bottom)
            Rectangle().fill(BrowserPalette.accent).frame(height: 3)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    switch page {
                    case .performance: performance
                    case .general: general
                    case .about: about
                    }
                }
                .browserScroller()
                .padding(.top, 18).padding(.bottom, 2).padding(.trailing, page == .performance ? 0 : 10)
            }
            HStack(spacing: 9) {
                Spacer()
                Button(model.L("common.ok")) { model.apply(draft); onClose() }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).keyboardShortcut(editor == nil ? .defaultAction : nil)
                Button(model.L("common.cancel")) { onClose() }
                    .buttonStyle(BrowserButtonStyle(fills: true)).frame(width: 100).keyboardShortcut(editor == nil ? .cancelAction : nil)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 18).padding(.bottom, 17)
        .blur(radius: editor == nil ? 0 : 24)
        .allowsHitTesting(editor == nil)
        .accessibilityHidden(editor != nil)
        .overlay {
            switch editor {
            case .rules: AppRulesEditor(model: model, rules: $draft.rules.apps) { editor = nil }
            case .shortcuts: ShortcutsEditor(model: model, shortcuts: $draft.shortcuts) { editor = nil }
            case nil: EmptyView()
            }
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .ignoresSafeArea()
        .modifier(BrowserDialogStyle())
        .onAppear { audioAnalysis.refreshPermission() }
        .alert(model.L("settings.reset.title"), isPresented: $asksToReset) {
            Button(model.L("settings.reset"), role: .destructive) { model.resetSettings(); draft = model.engineSettings }
            Button(model.L("common.cancel"), role: .cancel) {}
        } message: { Text(model.L("settings.reset.message")) }
    }

    // MARK: Performance

    @ViewBuilder
    private var performance: some View {
        BrowserFieldset(title: model.L("settings.playback.title"), symbol: .play) {
            answers("focused", $draft.rules.focused, [.run, .mute, .pause, .pauseAll])
            answers("maximized", $draft.rules.maximized, [.run, .mute, .pause, .pauseAll, .stop])
            answers("fullscreen", $draft.rules.fullscreen, [.run, .mute, .pause, .pauseAll, .stop])
            answers("audio", $draft.rules.audio, [.run, .mute, .pauseAll])
            answers("asleep", $draft.rules.asleep, [.run, .pauseAll, .stop])
            row("settings.rules") { edit(.rules) }
            if draft.rules.listens, !CGPreflightScreenCaptureAccess() {
                notice(model.L("settings.other.audio.permission"))
                row(nil) {
                    button("settings.audioReactive.authorize") {
                        DesktopObserver.listen(true)
                        hearing.authorize()
                    }
                }
            }
        }
        BrowserFieldset(title: model.L("settings.quality"), symbol: .award) {
            HStack(spacing: 1) {
                ForEach(RenderQuality.Preset.allCases, id: \.self) { preset in
                    Button(model.L("settings.level.\(preset.rawValue)")) { draft.quality = preset.quality }
                        .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                }
            }
            .background(BrowserPalette.accent.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
            .padding(.top, 3)
            row("settings.fps") {
                HStack(spacing: 10) {
                    BrowserSlider(label: model.L("settings.fps"), value: Binding { draft.quality.framesPerSecond } set: { draft.quality.framesPerSecond = $0.rounded() }, range: 10...mostFrames)
                    number(draft.quality.framesPerSecond)
                }
            }
            choice("settings.postProcessing", $draft.quality.processing, ScenePostProcessing.allCases, "postProcessing",
                   warning: draft.quality.processing == .ultra)
            choice("settings.antialiasing", $draft.quality.antialiasing, RenderQuality.Antialiasing.allCases, "antialiasing")
            choice("settings.textures", $draft.quality.textures, RenderQuality.Textures.allCases, "textures")
            choice("settings.shadows", $draft.quality.shadows, RenderQuality.Level.allCases, "level", warning: draft.quality.shadows == .ultra)
            row("settings.softShadows", severe: draft.quality.softensShadows) {
                Toggle(model.L("settings.softShadows"), isOn: Binding { draft.quality.softensShadows } set: { draft.quality.softShadows = $0 })
                    .labelsHidden().toggleStyle(BrowserBareCheckboxStyle()).disabled(draft.quality.shadows.step < RenderQuality.Level.high.step)
            }
            choice("settings.occlusion", $draft.quality.occlusion, [.off, .medium, .high, .ultra], "level", warning: draft.quality.occlusion.step >= RenderQuality.Level.high.step)
            choice("settings.volumetrics", $draft.quality.volumetrics, RenderQuality.Level.allCases, "level")
            check("settings.reflections", $draft.quality.reflections)
        }
    }

    private var mostFrames: Double { Double(max(60, NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60)) }

    private func answers(_ name: String, _ selection: Binding<PlaybackAnswer>, _ offered: [PlaybackAnswer]) -> some View {
        choice("settings.other.\(name)", selection, offered, ["audio", "asleep"].contains(name) ? "answer.whole" : "answer")
    }

    // MARK: General

    @ViewBuilder
    private var general: some View {
        BrowserFieldset(title: model.L("settings.autostart"), symbol: .star) { check("settings.openAtLogin", $draft.opensAtLogin) }
        BrowserFieldset(title: model.L("settings.basics.title"), symbol: .gear) {
            row("settings.language.title") {
                BrowserDropdown(title: model.L("settings.language.title"), selection: $draft.language, options: [
                    (.system, model.L("settings.language.system")), (.korean, model.L("settings.language.korean")),
                    (.simplifiedChinese, model.L("settings.language.simplifiedChinese")), (.english, model.L("settings.language.english"))
                ])
            }
            row("settings.shortcuts") { edit(.shortcuts) }
        }
        BrowserFieldset(title: "macOS", symbol: .apple) {
            check("settings.hideDesktopItems.toggle", $draft.hidesDesktopItems, help: "settings.hideDesktopItems.help")
            if SystemWallpaperMode.isAvailable {
                check("settings.desktopPicture.toggle", $draft.matchesDesktopPicture, help: "settings.desktopPicture.help")
                check("settings.systemWallpaper.toggle", $draft.usesSystemWallpaper, help: "settings.systemWallpaper.help")
            }
            check("settings.animateScreenSaver", $draft.animatesScreenSaver)
            row("library.screenSaverSettings") { button("settings.open") { model.openScreenSaverSettings() } }
            check("settings.media.toggle", $draft.showsMedia, help: "settings.media.help")
            if model.mediaIntegrationEnabled, !musicMetadata.status.isEmpty { notice(musicMetadata.status) }
        }
        BrowserFieldset(title: model.L("settings.audio.title"), symbol: .volume) {
            check("settings.audio.toggle", $draft.playsSound, help: "settings.audio.help.body")
            row("settings.audio.volume") {
                HStack(spacing: 10) {
                    BrowserSlider(label: model.L("settings.audio.volume"), value: $draft.volume, range: 0...1)
                    number(draft.volume * 100)
                }
                .disabled(!draft.playsSound).opacity(draft.playsSound ? 1 : 0.45)
            }
            check("settings.audioReactive.toggle", $draft.hearsSystemSound, help: "settings.audioReactive.help")
            if model.audioReactiveEnabled && audioAnalysis.needsPermission {
                notice(model.L("settings.audioReactive.permission"))
                row(nil) { button("settings.audioReactive.authorize") { audioAnalysis.authorize() } }
            } else if model.audioReactiveEnabled && !audioAnalysis.status.isEmpty {
                notice(model.L(audioAnalysis.status))
                row(nil) { button("settings.audioReactive.retry") { audioAnalysis.retryCapture() } }
            }
        }
        BrowserFieldset(title: model.L("settings.scenes"), symbol: .tools) {
            check("settings.liveScenes.toggle", $draft.prefersLiveScenes, help: "settings.liveScenes.help")
            row("settings.scene.title", help: "settings.scene.help.body") {
                if workshop.isAuthenticated {
                    button("settings.scene.steam") { workshop.fetchSceneAssets() }.disabled(workshop.isBusy)
                } else { sceneAssetsFolder }
            }
            if workshop.isAuthenticated { row(nil) { sceneAssetsFolder } }
            notice(assetsStatus).textSelection(.enabled)
        }
        BrowserFieldset(title: model.L("settings.reset"), symbol: .warning) {
            row("settings.reset.configuration") {
                Button(model.L("settings.reset")) { asksToReset = true }.buttonStyle(BrowserButtonStyle(kind: .destructive, fills: true))
            }
        }
    }

    private var sceneAssetsFolder: some View {
        HStack(spacing: 6) {
            Button(model.L("settings.scene.choose")) { model.chooseSceneAssetsFolder() }
                .buttonStyle(BrowserButtonStyle(kind: workshop.isAuthenticated ? .secondary : .primary, fills: true))
            if !model.sceneAssetsDirectory.isEmpty {
                Button(model.L("settings.scene.reset")) { model.clearSceneAssetsFolder() }.buttonStyle(BrowserButtonStyle())
            }
        }
    }

    private var assetsStatus: String {
        if workshop.operation == "assets" {
            return model.L("workshop.working.assets") + " \(WorkshopInspector.byteCount(workshop.completedBytes)) / \(WorkshopInspector.byteCount(workshop.totalBytes))"
        }
        return workshop.statusKey.hasPrefix("workshop.error.assets") ? model.L(workshop.statusKey) : model.sceneAssetsStatus
    }

    private var about: some View {
        BrowserFieldset(title: model.L("app.title"), symbol: .info) {
            row("settings.version") { Text(AppVersionProvider.currentVersion()).font(.browser(14)) }
            check("settings.autoCheckUpdates", $draft.checksForUpdates)
            row(nil) { button("settings.checkUpdates") { model.checkForUpdates() }.disabled(model.isCheckingForUpdates) }
            if model.availableUpdate != nil { row(nil) { button("settings.downloadUpdate") { model.openAvailableUpdate() } } }
            row("menu.support") { button("settings.open") { NSWorkspace.shared.open(SupportPage.url) } }
        }
    }

    // MARK: Rows

    private func row<Control: View>(_ key: String?, help: String? = nil, warning: Bool = false, severe: Bool = false, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 6) {
            Text(key.map { model.L($0) + ":" } ?? "").font(.browser(12.6)).foregroundStyle(BrowserPalette.dimmed)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if warning || severe {
                BrowserIcon(.warning).foregroundStyle(severe ? BrowserPalette.destructive : BrowserPalette.caution)
                    .help(model.L("settings.heavy")).accessibilityLabel(model.L("settings.heavy"))
            }
            if let help { HelpPopoverButton(title: key.map(model.L) ?? "", message: model.L(help)) }
            control().frame(width: page == .performance ? 281 : 271, alignment: .leading)
        }
        .frame(minHeight: 28)
    }

    private func choice<Value: Hashable & RawRepresentable>(_ key: String, _ selection: Binding<Value>, _ offered: [Value], _ names: String, warning: Bool = false) -> some View
    where Value.RawValue == String {
        row(key, warning: warning) {
            BrowserDropdown(title: model.L(key), selection: selection, options: offered.map { ($0, model.L("settings.\(names).\($0.rawValue)")) })
        }
    }

    private func check(_ key: String, _ isOn: Binding<Bool>, help: String? = nil) -> some View {
        row(key, help: help) { Toggle(model.L(key), isOn: isOn).labelsHidden().toggleStyle(BrowserBareCheckboxStyle()) }
    }

    private func button(_ key: String, perform: @escaping () -> Void) -> some View {
        Button(model.L(key), action: perform).buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
    }

    private func edit(_ what: Editor) -> some View { button("settings.edit") { editor = what } }

    private func number(_ value: Double) -> some View {
        Text(value, format: .number.precision(.fractionLength(0))).font(.browser(14)).frame(width: 24, alignment: .trailing)
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.browser(14)).foregroundStyle(BrowserPalette.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

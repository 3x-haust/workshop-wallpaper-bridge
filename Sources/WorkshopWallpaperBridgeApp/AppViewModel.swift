import AppKit
import Foundation
import Combine
import UniformTypeIdentifiers
import WorkshopWallpaperCore

struct UpdateAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Drives the "Remove" confirmation dialog: holds the assets awaiting the
/// user's confirmation before `AppViewModel.removeSelectedLibraryAssets()`
/// actually moves their library folders to the Trash.
struct PendingLibraryRemoval: Identifiable {
    let id = UUID()
    let assetIds: Set<WallpaperAsset.ID>
    let title: String
}

struct ImportProgress: Equatable {
    let completed: Int
    let total: Int
    var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
}

enum ScannedAssetSortOrder: String, CaseIterable, Identifiable {
    case dateAdded
    case name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateAdded:
            "Date Added"
        case .name:
            "Name"
        }
    }
}

@MainActor
protocol WallpaperPlaying: AnyObject {
    func play(
        asset: WallpaperAsset,
        displayMode: WallpaperDisplayMode,
        audioEnabled: Bool?,
        audioVolume: Double?
    ) throws
    func play(asset: WallpaperAsset, on displayIDs: Set<String>,
              displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?) throws
    func stop(on displayIDs: Set<String>)
    func setDisplayMode(_ mode: WallpaperDisplayMode, on displayIDs: Set<String>)
    func setAudioSettings(enabled: Bool, volume: Double)
    func stop()
    func setDisplayMode(_ mode: WallpaperDisplayMode)
    func setPlaybackRules(_ rules: PlaybackRules)
    /// Closed by the person until the same key brings them back.
    func setStopped(_ stopped: Bool)
    /// Scenes on screen are loaded again, as after a change of quality.
    func reloadScenes()
    /// Paused by the person, whatever covers the desktop.
    func setPaused(_ paused: Bool)
    /// Displays whose wallpaper stays silent.
    func setMuted(_ displayIDs: Set<String>)
    /// The displays were cut up or joined differently.
    func rearrangeDisplays()
    /// Displays whose wallpaper stands still now.
    var pausedDisplayIDs: Set<String> { get }
    /// What a display's wallpaper shows at this moment.
    func picture(on displayID: String) async -> CGImage?
    /// How the next wallpaper appears on these displays.
    func setNextTransition(_ transition: WallpaperTransition, duration: TimeInterval, on displayIDs: Set<String>)
    func setCoversDesktopItems(_ covers: Bool)
    func setAdjustments(_ adjustments: WallpaperAdjustments, for asset: WallpaperAsset)
    func setPlaybackStatusHandler(_ handler: @escaping (WallpaperPlaybackEvent) -> Void)
    func cancelPendingPlayback()
    func cancelPendingPlayback(on displayIDs: Set<String>)
    func play(asset: WallpaperAsset, on displayIDs: Set<String>,
              displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?,
              completion: @escaping (Result<Set<String>, Error>) -> Void) throws
}

extension WallpaperPlaying {
    func setPlaybackRules(_ rules: PlaybackRules) {}
    func setStopped(_ stopped: Bool) {}
    func reloadScenes() {}
    func setPaused(_ paused: Bool) {}
    func setMuted(_ displayIDs: Set<String>) {}
    func rearrangeDisplays() {}
    var pausedDisplayIDs: Set<String> { [] }
    func picture(on displayID: String) async -> CGImage? { nil }
    func setNextTransition(_ transition: WallpaperTransition, duration: TimeInterval, on displayIDs: Set<String>) {}
    func setCoversDesktopItems(_ covers: Bool) {}
    func setAdjustments(_ adjustments: WallpaperAdjustments, for asset: WallpaperAsset) {}
    func setAudioSettings(enabled: Bool, volume: Double) {}
    func play(asset: WallpaperAsset, on displayIDs: Set<String>,
              displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?) throws {
        try play(asset: asset, displayMode: displayMode,
                 audioEnabled: audioEnabled, audioVolume: audioVolume)
    }
    func stop(on displayIDs: Set<String>) {
        if !displayIDs.isEmpty { stop() }
    }
    func setDisplayMode(_ mode: WallpaperDisplayMode, on displayIDs: Set<String>) { setDisplayMode(mode) }
    func setPlaybackStatusHandler(_ handler: @escaping (WallpaperPlaybackEvent) -> Void) {}
    func cancelPendingPlayback() {}
    func cancelPendingPlayback(on displayIDs: Set<String>) {
        if !displayIDs.isEmpty { cancelPendingPlayback() }
    }
    func play(asset: WallpaperAsset, on displayIDs: Set<String>,
              displayMode: WallpaperDisplayMode, audioEnabled: Bool?, audioVolume: Double?,
              completion: @escaping (Result<Set<String>, Error>) -> Void) throws {
        try play(asset: asset, on: displayIDs,
                 displayMode: displayMode, audioEnabled: audioEnabled, audioVolume: audioVolume)
        completion(.success(displayIDs))
    }
}

extension WallpaperPlayer: WallpaperPlaying {}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var sourcePath = ""
    @Published var scannedAssets: [WallpaperAsset] = []
    @Published var libraryAssets: [WallpaperAsset] = []
    @Published private(set) var selectedScannedAssetIds: Set<WallpaperAsset.ID> = []
    @Published private(set) var selectedLibraryAssetIds: Set<WallpaperAsset.ID> = []
    @Published var status = "" { didSet { failureMessage = nil } }
    /// Shown until the next thing happens or it is dismissed.
    @Published private(set) var failureMessage: String?
    /// The scene being recorded for playback, 0...1.
    @Published private(set) var sceneRender: (assetID: String, progress: Double)?
    @Published var isWorking = false
    @Published private(set) var activeWallpaperAssetID: String?
    @Published private(set) var playbackEvent: WallpaperPlaybackEvent?
    @Published private(set) var sceneAssetsDirectory = ""
    /// Bumped whenever a scene's background video render completes. Library
    /// rows read this alongside the asset itself so their body actually
    /// re-evaluates: SwiftUI skips re-invoking a child view's body when its
    /// input properties are structurally unchanged, even if the enclosing
    /// `@ObservedObject` published an unrelated change (e.g. `status`), so
    /// without this the "renders on first play" badge never flips to
    /// "playable" until something else forces the asset itself to change.
    @Published private(set) var sceneVideoRenderRevision = 0
    @Published var pendingLibraryRemoval: PendingLibraryRemoval?
    @Published private(set) var importProgress: ImportProgress?
    @Published private(set) var connectedDisplays: [WallpaperDisplay] = []
    @Published private(set) var displayAssignments: [String: DisplayWallpaperAssignment] = [:]
    @Published var selectedDisplayID = "" {
        didSet {
            guard selectedDisplayID != oldValue else { return }
            // Looking at a display must not stop what is still loading on it, such as the wallpaper from last time.
            if !oldValue.isEmpty { applicationIntentID = UUID() }
            if let id = displayAssignments[selectedDisplayID]?.assetID, libraryAssets.contains(where: { $0.id == id }) { selectedLibraryAssetIds = [id] }
        }
    }
    private var displayObservation: AnyCancellable?
    private var displaysProvider: () -> [WallpaperDisplay] = { WallpaperDisplay.connected() }
    private var restoringPreferences = false

    var selectedDisplayIDs: Set<String> {
        selectedDisplayID.isEmpty ? Set(connectedDisplays.map(\.id)) : [selectedDisplayID]
    }

    var selectedDisplayMode: WallpaperDisplayMode? {
        let modes = selectedDisplayIDs.map { displayAssignments[$0]?.displayMode ?? displayMode }
        guard let first = modes.first, modes.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func applySelectedDisplayMode(_ mode: WallpaperDisplayMode?) {
        guard let mode else { return }
        displayMode = mode
        for id in Set(selectedDisplayIDs.compactMap { requestedPlayback[$0]?.asset.id ?? displayAssignments[$0]?.assetID }) {
            adjustments[id, default: WallpaperAdjustments()].displayMode = mode
        }
        store(adjustments, forKey: PreferenceKey.wallpaperAdjustments)
    }

    /// Every wallpaper keeps its own; one that has none does not take over what was chosen for the wallpaper before it.
    private func displayMode(of asset: WallpaperAsset, on id: String) -> WallpaperDisplayMode {
        if let own = adjustments[asset.id]?.displayMode { return own }
        guard let before = displayAssignments[id] else { return displayMode }
        if let last = before.assetID, last != asset.id, adjustments[last]?.displayMode != nil { return .fill }
        return before.displayMode
    }

    private func shownDisplayMode(of asset: WallpaperAsset?) -> WallpaperDisplayMode {
        displayAssignments.values.first { $0.isPlaying && $0.assetID == asset?.id }?.displayMode ?? displayMode
    }

    @Published var displayArrangement = DisplayArrangement() {
        didSet {
            guard displayArrangement != oldValue else { return }
            WallpaperDisplay.arrangement = displayArrangement
            store(displayArrangement, forKey: PreferenceKey.displayArrangement)
            let before = Set(connectedDisplays.map(\.id))
            refreshConnectedDisplays()
            if !restoringPreferences {
                // What a place showed before it went away is no longer running there.
                for display in connectedDisplays where !before.contains(display.id) { displayAssignments[display.id]?.isPlaying = false }
            }
            if !selectedDisplayID.isEmpty { chooseDisplay() }
            wallpaperPlayer.rearrangeDisplays()
        }
    }

    @Published var mutedDisplayIDs: Set<String> = [] {
        didSet {
            wallpaperPlayer.setMuted(mutedDisplayIDs)
            store(mutedDisplayIDs, forKey: PreferenceKey.mutedDisplayIDs)
        }
    }

    @Published var displayMode: WallpaperDisplayMode = .fill {
        didSet {
            guard !restoringPreferences else { return }
            wallpaperPlayer.setDisplayMode(displayMode, on: selectedDisplayIDs)
            for id in selectedDisplayIDs {
                if displayAssignments[id] == nil {
                    displayAssignments[id] = DisplayWallpaperAssignment(assetID: nil, displayMode: displayMode, isPlaying: false)
                } else {
                    displayAssignments[id]?.displayMode = displayMode
                }
            }
            saveDisplayAssignments()
            userDefaults.set(displayMode.rawValue, forKey: PreferenceKey.displayMode)
            if lockScreenAnimationEnabled, let asset = lastActiveWallpaper {
                _ = refreshLockScreenAnimationConfiguration(asset: asset)
            }
        }
    }
    /// When wallpapers rest because of other apps.
    @Published var playbackRules = PlaybackRules() {
        didSet {
            wallpaperPlayer.setPlaybackRules(playbackRules)
            store(playbackRules, forKey: PreferenceKey.playbackRules)
        }
    }
    @Published var shortcuts: [ShortcutAction: Shortcut] = [:] {
        didSet {
            useShortcuts()
            store(shortcuts, forKey: PreferenceKey.shortcuts)
        }
    }
    /// What lies over the window.
    @Published var dialog: BrowserDialogKind?
    /// Actions whose keys another app already holds.
    @Published private(set) var refusedShortcuts: Set<ShortcutAction> = []
    /// What the displays showed before a rule put something else there; kept, as the app may quit meanwhile.
    var beforeRules: DisplayProfile? {
        didSet {
            if let beforeRules { store(beforeRules, forKey: PreferenceKey.beforeRules) } else { userDefaults.removeObject(forKey: PreferenceKey.beforeRules) }
        }
    }
    /// The playing wallpaper covers desktop icons and widgets. Only window levels change,
    /// so quitting the app always brings them back.
    @Published var hideDesktopItems = false {
        didSet {
            wallpaperPlayer.setCoversDesktopItems(hideDesktopItems)
            userDefaults.set(hideDesktopItems, forKey: PreferenceKey.hideDesktopItems)
        }
    }
    @Published var preferLiveScenes = true {
        didSet {
            SceneWallpaperContentFactory.prefersLivePlayback = preferLiveScenes
            userDefaults.set(preferLiveScenes, forKey: PreferenceKey.preferLiveScenes)
        }
    }
    @Published var renderQuality = RenderQuality() {
        didSet {
            store(renderQuality, forKey: PreferenceKey.renderQuality)
            var before = RenderQuality.current
            RenderQuality.current = renderQuality
            if before.framesPerSecond != renderQuality.framesPerSecond { NotificationCenter.default.post(name: .wallpaperGeneralSettingsChanged, object: nil) }
            before.framesPerSecond = renderQuality.framesPerSecond
            // The rate changes while a scene runs; the rest is decided when it loads.
            if before != renderQuality, !restoringPreferences { wallpaperPlayer.reloadScenes() }
        }
    }
    @Published var audioReactiveEnabled = false {
        didSet {
            SystemAudioAnalysis.shared.setEnabled(audioReactiveEnabled)
            userDefaults.set(audioReactiveEnabled, forKey: PreferenceKey.audioReactiveEnabled)
        }
    }
    @Published var mediaIntegrationEnabled = false {
        didSet {
            MusicMetadataSource.shared.setEnabled(mediaIntegrationEnabled)
            userDefaults.set(mediaIntegrationEnabled, forKey: PreferenceKey.mediaIntegrationEnabled)
        }
    }
    /// Existing users retain silent playback until they opt in.
    @Published var wallpaperAudioEnabled = false {
        didSet {
            wallpaperPlayer.setAudioSettings(enabled: isAudible, volume: wallpaperAudioVolume)
            userDefaults.set(wallpaperAudioEnabled, forKey: PreferenceKey.wallpaperAudioEnabled)
        }
    }
    @Published var wallpaperAudioVolume = 0.5 {
        didSet {
            wallpaperPlayer.setAudioSettings(enabled: isAudible, volume: wallpaperAudioVolume)
            userDefaults.set(wallpaperAudioVolume, forKey: PreferenceKey.wallpaperAudioVolume)
        }
    }
    /// Until the app quits; the settings keep whether wallpapers have sound at all.
    @Published var isMuted = false {
        didSet { wallpaperPlayer.setAudioSettings(enabled: isAudible, volume: wallpaperAudioVolume) }
    }
    private var isAudible: Bool { wallpaperAudioEnabled && !isMuted }
    @Published var isPaused = false {
        didSet { wallpaperPlayer.setPaused(isPaused) }
    }
    @Published var isStopped = false {
        didSet { wallpaperPlayer.setStopped(isStopped) }
    }
    @Published var lockScreenAnimationEnabled = false {
        didSet {
            guard !isSyncingLockScreenAnimation, lockScreenAnimationEnabled != oldValue else {
                return
            }
            setLockScreenAnimation(lockScreenAnimationEnabled)
        }
    }
    /// macOS 26+: the bundled wallpaper extension plays the wallpaper as the system
    /// wallpaper, so it keeps moving while macOS hides windows (dragging a widget).
    @Published var systemWallpaperEnabled = false {
        didSet {
            guard systemWallpaperEnabled != oldValue, !isSyncingSystemWallpaperPreference else { return }
            userDefaults.set(systemWallpaperEnabled, forKey: PreferenceKey.systemWallpaperEnabled)
            scheduleSystemWallpaperSync()
        }
    }
    /// macOS takes the colors of Stage Manager, windows and the menu bar from its own picture, so that shows the wallpaper too.
    @Published var matchesDesktopPicture = true {
        didSet {
            guard matchesDesktopPicture != oldValue, !isSyncingSystemWallpaperPreference else { return }
            userDefaults.set(matchesDesktopPicture, forKey: PreferenceKey.matchesDesktopPicture)
            scheduleSystemWallpaperSync()
        }
    }
    @Published var automaticallyCheckForUpdates = true {
        didSet {
            guard automaticallyCheckForUpdates != oldValue else {
                return
            }
            userDefaults.set(automaticallyCheckForUpdates, forKey: PreferenceKey.automaticallyCheckForUpdates)
            if automaticallyCheckForUpdates {
                scheduleAutomaticUpdateCheck(force: true)
            }
        }
    }
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var availableUpdate: UpdateRelease?
    @Published var updateAlert: UpdateAlert?
    @Published var launchAtLogin = false {
        didSet {
            guard !isSyncingLaunchAtLogin, launchAtLogin != oldValue else {
                return
            }
            setLaunchAtLogin(launchAtLogin)
        }
    }
    @Published var language: AppLanguage = .system {
        didSet {
            guard language != oldValue else {
                return
            }
            userDefaults.set(language.rawValue, forKey: PreferenceKey.language)
            NotificationCenter.default.post(name: .wallpaperGeneralSettingsChanged, object: nil)
        }
    }

    @Published private(set) var adjustments: [WallpaperAsset.ID: WallpaperAdjustments] = [:]
    @Published private(set) var presets: [WallpaperAsset.ID: [WallpaperPreset]] = [:]
    @Published var displayPlaylists: [String: DisplayPlaylist] = [:]
    @Published var editsNightPlaylist = false
    @Published private(set) var favorites: Set<WallpaperAsset.ID> = [] {
        didSet { store(favorites, forKey: PreferenceKey.favorites) }
    }
    @Published var savedPlaylists: [WallpaperPlaylist] = [] {
        didSet { if savedPlaylists.map(\.shortcut) != oldValue.map(\.shortcut) { useShortcuts() } }
    }
    var playlistRuns: [UUID: PlaylistRun] = [:]
    var playlistTimers: [UUID: PlaylistOptions] = [:]
    var isSystemDark: () -> Bool = { NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    var pausedDisplayIDs: Set<String> { wallpaperPlayer.pausedDisplayIDs }
    /// The wallpapers the person chose last, newest first.
    @Published private(set) var recentAssetIDs: [WallpaperAsset.ID] = []
    /// What the browser window should open at, asked for from the menu bar.
    @Published var requestedPage: BrowserRequest?
    private var browsingStart: BrowsingState?
    @Published private(set) var displayProfiles: [DisplayProfile] = []

    @Published var scannedSortOrder: ScannedAssetSortOrder = .dateAdded {
        didSet {
            guard scannedSortOrder != oldValue else {
                return
            }
            userDefaults.set(scannedSortOrder.rawValue, forKey: PreferenceKey.scannedSortOrder)
            sortScannedAssets()
        }
    }

    lazy var workshop = WorkshopViewModel(library: self, root: store.root, userDefaults: userDefaults)
    weak var activeWorkshop: WorkshopViewModel?

    private let scanner = WallpaperScanner()
    private let converter = VideoConverter()
    private let systemWallpaperSetter = SystemWallpaperSetter()
    private let store: LibraryStore
    private let loginItemController: LoginItemManaging
    private let lockScreenAnimationController: LockScreenAnimationManaging
    private let userDefaults: UserDefaults
    private let updateChecker: UpdateChecking
    private let updateURLOpener: UpdateURLOpening
    private let wallpaperPlayer: WallpaperPlaying
    private let scenePreparer: (@MainActor (WallpaperAsset, @escaping @MainActor (Double) -> Void) async throws -> Void)?
    private var preparingWorkshopAssets: [String: Int] = [:]
    private let currentVersionProvider: () -> String
    private var isSyncingLaunchAtLogin = false
    private var isSyncingLockScreenAnimation = false
    private var isSyncingSystemWallpaperPreference = false
    private lazy var systemWallpaperMode = SystemWallpaperMode()
    private var systemWallpaperSyncTask: Task<Void, Never>?
    private var settingsFollowUp: Task<Void, Never>?
    private var systemWallpaperSyncAgain = false
    private var playlistTimer: Timer?
    private(set) var applicationIntentID = UUID()
    /// The last scene played while the shared files of Wallpaper Engine were missing.
    private var sceneWithoutAssets: (asset: WallpaperAsset, displays: Set<String>, intent: UUID)?
    private var sceneAssetsIntentID: UUID?
    /// Just asked for and not received; the play that follows does not ask again.
    private var sceneAssetsRefusedID: String?
    private var requestedPlayback: [String: (asset: WallpaperAsset, requestID: UUID)] = [:]

    @discardableResult
    func beginApplicationIntent() -> UUID {
        applicationIntentID = UUID()
        for id in selectedDisplayIDs { requestedPlayback[id] = nil }
        SceneWallpaperContentFactory.cancelWorkshopPreparations()
        wallpaperPlayer.cancelPendingPlayback(on: selectedDisplayIDs)
        return applicationIntentID
    }

    init() {
        userDefaults = .standard
        loginItemController = LoginItemController()
        lockScreenAnimationController = LockScreenAnimationController()
        updateChecker = GitHubReleaseUpdateChecker()
        updateURLOpener = WorkspaceUpdateURLOpener()
        wallpaperPlayer = WallpaperPlayer.shared
        scenePreparer = nil
        currentVersionProvider = { AppVersionProvider.currentVersion() }
        do {
            store = try LibraryStore.defaultStore()
            configureDisplays()
            restorePreferences()
            loadLibrary()
            playLastWallpaperIfAvailable()
            restoreLockScreenAnimationIfNeeded()
            startPlaylists()
        } catch {
            store = LibraryStore(
                root: FileManager.default.temporaryDirectory.appending(path: "WorkshopWallpaperBridge")
            )
            configureDisplays()
            fail(error)
        }
        syncLaunchAtLoginStatus()
        scheduleAutomaticUpdateCheck()
        VideoWallpaperView.endHandler = { [weak self] assetID in self?.videoEnded(assetID) }
        SceneWallpaperContentFactory.statusHandler = { [weak self] message in
            self?.status = message
        }
        SceneWallpaperContentFactory.renderProgressHandler = { [weak self] assetID, progress in
            guard let self else { return }
            if let progress { self.sceneRender = (assetID, progress) } else if self.sceneRender?.assetID == assetID { self.sceneRender = nil }
        }
        SceneWallpaperContentFactory.renderFailureHandler = { [weak self] error in
            guard let self else { return }
            self.fail("status.scene.failed", self.describe(error))
        }
        SceneWallpaperContentFactory.sceneVideoRenderCompletionHandler = { [weak self] assetId in
            self?.handleSceneVideoRenderCompletion(assetId: assetId)
        }
    }

    init(
        store: LibraryStore,
        loginItemController: LoginItemManaging = LoginItemController(),
        lockScreenAnimationController: LockScreenAnimationManaging = LockScreenAnimationController(),
        updateChecker: UpdateChecking = DisabledUpdateChecker(),
        updateURLOpener: UpdateURLOpening = WorkspaceUpdateURLOpener(),
        wallpaperPlayer: WallpaperPlaying = WallpaperPlayer.shared,
        currentVersionProvider: @escaping () -> String = { "0.0.0" },
        userDefaults: UserDefaults = .standard,
        displaysProvider: @escaping () -> [WallpaperDisplay] = { WallpaperDisplay.connected() },
        scenePreparer: (@MainActor (WallpaperAsset, @escaping @MainActor (Double) -> Void) async throws -> Void)? = nil
    ) {
        self.store = store
        self.loginItemController = loginItemController
        self.lockScreenAnimationController = lockScreenAnimationController
        self.updateChecker = updateChecker
        self.updateURLOpener = updateURLOpener
        self.wallpaperPlayer = wallpaperPlayer
        self.scenePreparer = scenePreparer
        self.currentVersionProvider = currentVersionProvider
        self.userDefaults = userDefaults
        self.displaysProvider = displaysProvider
        configureDisplays()
        restorePreferences()
        loadLibrary()
        playLastWallpaperIfAvailable()
        restoreLockScreenAnimationIfNeeded()
        startPlaylists()
        syncLaunchAtLoginStatus()
    }

    var selectedScannedAsset: WallpaperAsset? {
        selectedScannedAssets.first
    }

    var selectedScannedAssetId: WallpaperAsset.ID? {
        get {
            selectedScannedAsset?.id
        }
        set {
            selectedScannedAssetIds = newValue.map { Set([$0]) } ?? []
        }
    }

    var selectedScannedAssetCount: Int {
        selectedScannedAssets.count
    }

    var selectedScannedAssets: [WallpaperAsset] {
        scannedAssets.filter { selectedScannedAssetIds.contains($0.id) }
    }

    var selectedLibraryAsset: WallpaperAsset? {
        libraryAssets.first { selectedLibraryAssetIds.contains($0.id) }
    }

    var selectedLibraryAssetId: WallpaperAsset.ID? {
        get {
            selectedLibraryAsset?.id
        }
        set {
            beginApplicationIntent()
            selectedLibraryAssetIds = newValue.map { Set([$0]) } ?? []
        }
    }

    var selectedLibraryAssetCount: Int {
        selectedLibraryAssets.count
    }

    var selectedLibraryAssets: [WallpaperAsset] {
        libraryAssets.filter { selectedLibraryAssetIds.contains($0.id) }
    }

    var sceneAssetsStatus: String {
        if let envPath = ProcessInfo.processInfo.environment[SceneEngineRendererConfiguration.assetsEnvironmentVariableName],
           !envPath.isEmpty {
            let envURL = URL(filePath: envPath).standardizedFileURL
            return SceneEngineRendererConfiguration.isValidAssetsDirectory(envURL)
                ? String(format: L("settings.scene.status.envReady"), envURL.path)
                : L("settings.scene.status.envIncomplete")
        }
        guard !sceneAssetsDirectory.isEmpty else {
            return L("settings.scene.status.unset")
        }
        let url = URL(filePath: sceneAssetsDirectory).standardizedFileURL
        return SceneEngineRendererConfiguration.isValidAssetsDirectory(url)
            ? String(format: L("settings.scene.status.ready"), url.path)
            : String(format: L("settings.scene.status.incomplete"), url.path)
    }

    @discardableResult
    func selectAndApplyLibraryAsset(_ id: String) -> Bool {
        selectLibraryAssets([id])
        guard !isWorking, let asset = selectedLibraryAsset, asset.supportStatus == .playable else {
            status = L(isWorking ? "workshop.error.busy" : "workshop.play.unsupported")
            return false
        }
        return playSelected()
    }

    func selectLibraryAssets(_ ids: Set<WallpaperAsset.ID>) {
        beginApplicationIntent()
        selectedLibraryAssetIds = ids
        normalizeLibrarySelection(allowEmpty: true)
    }

    func selectScannedAssets(_ ids: Set<WallpaperAsset.ID>) {
        selectedScannedAssetIds = ids
        normalizeScannedSelection(allowEmpty: true)
    }

    /// Looks up a localized UI chrome string for the currently selected
    /// `language`. Views observe `language` via `@ObservedObject`, so calling
    /// this from the view body re-resolves and redraws immediately when the
    /// user switches languages.
    func L(_ key: String) -> String {
        Localization.string(key, language: language)
    }

    private func text(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: L(key), arguments: arguments)
    }

    private func say(_ key: String, _ arguments: CVarArg...) {
        status = String(format: L(key), arguments: arguments)
    }

    private func fail(_ key: String, _ arguments: CVarArg...) {
        fail(message: String(format: L(key), arguments: arguments))
    }

    private func fail(_ error: Error) { fail(message: describe(error)) }

    private func fail(message: String) {
        status = message
        failureMessage = message
    }

    func dismissFailure() { failureMessage = nil }

    private func describe(_ error: Error) -> String {
        switch error as? PlaybackError {
        case .missingEntrypoint: return L("playback.error.missingEntrypoint")
        case .invalidImage: return L("playback.error.invalidImage")
        case .noScreens: return L("playback.error.noScreens")
        case .notPlayable: return L("playback.error.notPlayable")
        case nil: break
        }
        switch error {
        case is SceneEngineError: return L("playback.error.sceneUnsupported")
        case is SceneVideoRenderError, ScenePreparationError.incomplete: return L("playback.error.sceneRender")
        case ScenePreparationError.unavailable:
            return L(SceneEngineRendererConfiguration.assetsDirectoryURL() == nil ? "playback.error.sceneAssets" : "playback.error.sceneUnsupported")
        default: return error.localizedDescription
        }
    }

    /// Why a wallpaper does not play, in words for people rather than the scanner's own report.
    func unplayableReason(for asset: WallpaperAsset) -> String? {
        guard asset.supportStatus == .unsupported || asset.supportStatus == .previewOnly else { return nil }
        let codes = Set(asset.issues.map(\.code))
        if codes.contains("no_supported_entrypoint") || codes.contains("scene_package_missing") { return L("library.unplayable.missingFile") }
        if codes.contains("scene_package_unreadable") || codes.contains("malformed_project_json") { return L("library.unplayable.unreadable") }
        return L(asset.kind == .scene ? "library.unplayable.scene" : "library.unplayable.other")
    }

    /// The recording of a scene that is on a display now.
    var visibleSceneRender: Double? {
        guard let sceneRender, displayAssignments.values.contains(where: { $0.isPlaying && $0.assetID == sceneRender.assetID })
        else { return nil }
        return sceneRender.progress
    }
}

extension AppViewModel {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            sourcePath = url.path
            scanSource()
        }
    }

    func chooseSceneAssetsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L("settings.scene.choose.message")
        if panel.runModal() == .OK, let url = panel.url {
            setSceneAssetsFolder(url)
        }
    }

    func setSceneAssetsFolder(_ url: URL) {
        let standardizedURL = url.standardizedFileURL
        guard SceneEngineRendererConfiguration.isValidAssetsDirectory(standardizedURL) else {
            status = L("settings.scene.status.invalid")
            return
        }
        let localURL: URL
        do {
            localURL = try copySceneAssetsToDefaultLocation(from: standardizedURL)
        } catch {
            status = String(format: L("settings.scene.status.copyFailed"), error.localizedDescription)
            return
        }
        useSceneAssets(at: localURL)
        status = L("settings.scene.status.copied")
    }

    func clearSceneAssetsFolder() {
        sceneAssetsDirectory = ""
        userDefaults.removeObject(forKey: PreferenceKey.sceneEngineAssetsDirectory)
        SceneEngineRendererConfiguration.overrideAssetsPath = nil
        status = L("settings.scene.status.reset")
    }

    /// Takes over the files a signed-in account downloaded for itself, then shows what waited for them.
    func installSceneAssets(from downloadedURL: URL) throws {
        guard SceneEngineRendererConfiguration.isValidAssetsDirectory(downloadedURL) else { throw CocoaError(.fileReadCorruptFile) }
        useSceneAssets(at: try copySceneAssetsToDefaultLocation(from: downloadedURL, moving: true))
        wallpaperPlayer.reloadScenes()
        guard let (asset, ids, intent) = sceneWithoutAssets, intent == applicationIntentID else { return }
        sceneWithoutAssets = nil
        let missing = ids.filter { displayAssignments[$0]?.assetID != asset.id || displayAssignments[$0]?.isPlaying != true }
        guard !missing.isEmpty else { return }
        do { try applyWallpaper(asset, on: missing) } catch { fail(error) }
    }

    var needsSceneAssets: Bool { sceneWithoutAssets.map { $0.intent != sceneAssetsIntentID } ?? false }

    /// Asked once for each scene somebody plays, so that a refusal is not repeated by itself.
    func sceneAssetsWereRequested() { sceneAssetsIntentID = applicationIntentID }

    func sceneAssetsWereRefused(for assetID: String) { sceneAssetsRefusedID = assetID }

    private func useSceneAssets(at localURL: URL) {
        sceneAssetsDirectory = localURL.path
        userDefaults.set(sceneAssetsDirectory, forKey: PreferenceKey.sceneEngineAssetsDirectory)
        SceneEngineRendererConfiguration.overrideAssetsPath = sceneAssetsDirectory
    }

    private func copySceneAssetsToDefaultLocation(from sourceURL: URL, moving: Bool = false) throws -> URL {
        guard let destinationURL = SceneEngineRendererConfiguration.defaultAssetsDirectoryURL() else {
            throw CocoaError(.fileNoSuchFile)
        }
        if sourceURL.standardizedFileURL.resolvingSymlinksInPath().path
            == destinationURL.standardizedFileURL.resolvingSymlinksInPath().path {
            return destinationURL
        }

        let fileManager = FileManager.default
        let parentURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let tempURL = parentURL.appending(
            path: ".wallpaper-engine-assets-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        if moving { try fileManager.moveItem(at: sourceURL, to: tempURL) } else { try fileManager.copyItem(at: sourceURL, to: tempURL) }
        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.moveItem(at: tempURL, to: destinationURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
        return destinationURL.standardizedFileURL
    }

    func scanSource() {
        guard !sourcePath.isEmpty else {
            fail("status.folder.missing")
            return
        }
        do {
            let result = try scanner.scan(root: URL(filePath: sourcePath))
            scannedAssets = sortedScannedAssets(result.assets)
            selectedScannedAssetIds = scannedAssets.first.map { Set([$0.id]) } ?? []
            say("status.folder.found", result.assets.count)
        } catch {
            fail(error)
        }
    }

    @discardableResult
    func importSelected() -> Task<Void, Never> {
        guard !isWorking else {
            fail("status.busy")
            return Task {}
        }
        let assets = selectedScannedAssets
        guard !assets.isEmpty else {
            fail("status.scan.unselected")
            return Task {}
        }
        return Task {
            do {
                _ = try await importAssets(assets)
            } catch {
                fail(error)
            }
        }
    }

    /// A single manifest-write gate shared by local and Workshop imports.
    /// Workshop duplicates select the existing copy, preserving its conversions and caches.
    func importAssets(_ assets: [WallpaperAsset], preservingExisting: Bool = false) async throws -> [WallpaperAsset] {
        guard !isWorking else { throw SteamBridgeError.busy }
        let selectionIntent = applicationIntentID
        isWorking = true
        importProgress = ImportProgress(completed: 0, total: assets.count)
        say("status.importing", 0, assets.count)
        defer {
            loadLibrary(allowEmptySelection: true)
            importProgress = nil
            isWorking = false
        }
        let store = self.store
        let existing = preservingExisting ? try store.load().assets : []
        var importedAssets: [WallpaperAsset] = []
        for asset in assets {
            let imported: WallpaperAsset
            if let retained = existing.first(where: { $0.id == asset.id }) {
                imported = retained
            } else {
                imported = try await Task.detached { try store.importAsset(asset) }.value
            }
            importedAssets.append(imported)
            importProgress = ImportProgress(completed: importedAssets.count, total: assets.count)
            say("status.importing", importedAssets.count, assets.count)
        }
        userDefaults.set(Date(), forKey: PreferenceKey.lastImportAt)
        loadLibrary(allowEmptySelection: true)
        if applicationIntentID == selectionIntent {
            selectedLibraryAssetIds = Set(importedAssets.map(\.id))
            normalizeLibrarySelection(allowEmpty: true)
        }
        if importedAssets.count == 1, let imported = importedAssets.first {
            say("status.imported.one", imported.title)
        } else {
            say("status.imported.many", importedAssets.count)
        }
        return importedAssets
    }

    /// Builds the reusable scene cache only; committing wallpaper windows remains
    /// the caller's responsibility after checking its application intent again.
    func prepareWorkshopAsset(
        _ asset: WallpaperAsset,
        intent: UUID,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard applicationIntentID == intent else { throw CancellationError() }
        preparingWorkshopAssets[asset.id, default: 0] += 1
        defer {
            let remaining = (preparingWorkshopAssets[asset.id] ?? 1) - 1
            preparingWorkshopAssets[asset.id] = remaining > 0 ? remaining : nil
        }
        let report: @MainActor (Double) -> Void = { [weak self] value in
            guard !Task.isCancelled, self?.applicationIntentID == intent else { return }
            progress(value)
        }
        if let scenePreparer {
            try await scenePreparer(asset, report)
        } else if asset.kind == .scene {
            guard let frame = WallpaperScreenFrames.wallpaperFrames(for: NSScreen.screens).first else {
                throw ScenePreparationError.unavailable("display")
            }
            try await SceneWallpaperContentFactory.prepare(asset: asset, frame: frame, progress: report)
        } else if asset.kind == .video, let entrypoint = asset.entrypoint {
            report(0)
            _ = try await VideoPlaybackPreparation.prepare(url: URL(filePath: entrypoint), assetID: asset.id)
            report(1)
        } else {
            report(1)
        }
        try Task.checkCancellation()
        guard applicationIntentID == intent else { throw CancellationError() }
        if asset.kind == .scene { sceneVideoRenderRevision += 1 }
    }

    /// Cancellation releases a caller, not an external process writing its cache.
    /// Deletion must remain disabled until both have finished.
    func isPreparingWorkshopAsset(_ assetID: String) -> Bool {
        preparingWorkshopAssets[assetID, default: 0] > 0
            || SceneWallpaperContentFactory.isRendering(assetID: assetID)
            || VideoPlaybackPreparation.isPreparing(assetID: assetID)
    }

    func chooseVideoFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = Self.videoContentTypes
        panel.message = "Choose a local video file to add to your wallpaper library."
        if panel.runModal() == .OK, let url = panel.url {
            importVideoFile(url)
        }
    }

    @discardableResult
    func importVideoFile(_ url: URL) -> Task<Void, Never> {
        guard !isWorking else {
            fail("status.busy")
            return Task {}
        }
        isWorking = true
        say("status.adding", url.lastPathComponent)
        let store = self.store
        return Task {
            defer {
                isWorking = false
            }
            do {
                let imported = try await Task.detached { try store.importVideoFile(url) }.value
                loadLibrary()
                selectedLibraryAssetId = imported.id
                status = imported.supportStatus == .needsConversion
                    ? "Added \(imported.title). Convert it before playing."
                    : "Added \(imported.title)."
            } catch {
                fail(error)
            }
        }
    }

    @discardableResult
    func playSelected() -> Bool {
        beginApplicationIntent()
        guard let asset = selectedLibraryAsset else {
            fail("status.unselected")
            return false
        }
        do {
            try play(asset: asset, remember: true)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    func setStillWallpaper() {
        guard let asset = selectedLibraryAsset else {
            fail("status.unselected")
            return
        }
        do {
            let result = try systemWallpaperSetter.setStillWallpaper(from: asset)
            if result.lockScreenCacheURL != nil {
                say("status.still.set")
            } else {
                fail("status.still.partial", result.lockScreenErrorDescription ?? "")
            }
        } catch {
            fail(error)
        }
    }

    func removeSelectedLibraryAsset() {
        removeSelectedLibraryAssets()
    }

    /// Prepares the confirmation dialog state for the currently selected
    /// library asset(s). The view presents `.confirmationDialog` bound to
    /// `pendingLibraryRemoval`; only its destructive action actually calls
    /// `removeSelectedLibraryAssets()`.
    func requestRemoveSelectedLibraryAssets() {
        let assets = selectedLibraryAssets
        guard !assets.isEmpty else {
            fail("status.unselected")
            return
        }
        let title = assets.count == 1
            ? assets[0].title
            : "\(assets.count) items"
        pendingLibraryRemoval = PendingLibraryRemoval(assetIds: Set(assets.map(\.id)), title: title)
    }

    func cancelPendingLibraryRemoval() {
        pendingLibraryRemoval = nil
    }

    func removeSelectedLibraryAssets() {
        let assets = selectedLibraryAssets
        guard !isWorking else {
            fail("status.busy")
            return
        }
        guard activeWorkshop?.isChangingLibraryFiles != true,
              !assets.contains(where: { isPreparingWorkshopAsset($0.id) }) else {
            status = L("workshop.error.busy")
            return
        }
        pendingLibraryRemoval = nil
        guard !assets.isEmpty else {
            fail("status.unselected")
            return
        }
        do {
            for asset in assets {
                try store.removeAsset(id: asset.id)
                let pendingDisplays = Set(requestedPlayback.filter { $0.value.asset.id == asset.id }.keys)
                wallpaperPlayer.cancelPendingPlayback(on: pendingDisplays)
                for id in pendingDisplays { requestedPlayback[id] = nil }
                if activeWallpaperAssetID == asset.id {
                    activeWallpaperAssetID = nil
                    playbackEvent = nil
                    userDefaults.removeObject(forKey: PreferenceKey.lastPlayedAssetId)
                }
            }
            loadLibrary()
            activeWorkshop?.refreshDownloads()
            scheduleSystemWallpaperSync()
            if assets.count == 1, let asset = assets.first {
                say("status.removed.one", asset.title)
            } else {
                say("status.removed.many", assets.count)
            }
        } catch {
            loadLibrary()
            activeWorkshop?.refreshDownloads()
            fail(error)
        }
    }

    func convertSelected() {
        guard !isWorking else {
            fail("status.busy")
            return
        }
        guard let asset = selectedLibraryAsset, let entrypoint = asset.entrypoint else {
            fail("status.video.unselected")
            return
        }
        let output = URL(filePath: asset.projectDirectory).appending(path: "wwb-converted.mp4")
        isWorking = true
        say("status.converting", asset.title)
        let converter = self.converter
        Task {
            do {
                try await Task.detached {
                    try converter.convertToPlayableVideo(input: URL(filePath: entrypoint), output: output)
                }.value
                let converted = convertedAsset(asset, output: output)
                try store.replaceAsset(converted)
                loadLibrary()
                selectedLibraryAssetId = converted.id
                say("status.converted", asset.title)
            } catch {
                fail(error)
            }
            isWorking = false
        }
    }

    func stopSelectedPlayback() {
        beginApplicationIntent()
        let ids = selectedDisplayIDs
        wallpaperPlayer.stop(on: ids)
        for id in ids { displayAssignments[id]?.isPlaying = false }
        saveDisplayAssignments()
        for id in ids { displayPlaylists[id] = nil }
        savePlaylists()
        updatePlaylistRuns()
        if !displayAssignments.values.contains(where: { $0.isPlaying && $0.assetID == activeWallpaperAssetID }) {
            activeWallpaperAssetID = nil
            playbackEvent = nil
        }
        scheduleSystemWallpaperSync()
        say("status.stopped.selected")
    }

    func openLoginItemsSettings() {
        loginItemController.openSystemSettings()
    }

    func openScreenSaverSettings() {
        do {
            try lockScreenAnimationController.openScreenSaverSettings()
            say("status.saver.installed")
        } catch {
            fail("status.saver.openFailed", describe(error))
        }
    }

    func checkForUpdates() {
        Task {
            await checkForUpdatesNow(userInitiated: true)
        }
    }

    func checkForUpdatesNow(userInitiated: Bool = true) async {
        guard !isCheckingForUpdates else {
            return
        }
        isCheckingForUpdates = true
        defer {
            isCheckingForUpdates = false
        }
        if userInitiated {
            say("status.update.checking")
        }
        do {
            let result = try await updateChecker.checkForUpdates(currentVersion: currentVersionProvider())
            userDefaults.set(Date(), forKey: PreferenceKey.lastUpdateCheckAt)
            applyUpdateCheckResult(result, userInitiated: userInitiated)
        } catch {
            if userInitiated {
                let message = error.localizedDescription
                say("status.update.failed", message)
                updateAlert = UpdateAlert(
                    title: L("update.alert.failed"),
                    message: message
                )
            }
        }
    }

    func performAutomaticUpdateCheckIfNeeded(force: Bool = false, now: Date = Date()) async {
        guard automaticallyCheckForUpdates else {
            return
        }
        if !force,
           let lastCheck = userDefaults.object(forKey: PreferenceKey.lastUpdateCheckAt) as? Date,
           now.timeIntervalSince(lastCheck) < Self.automaticUpdateCheckInterval {
            return
        }
        await checkForUpdatesNow(userInitiated: false)
    }

    func openAvailableUpdate() {
        guard let update = availableUpdate else {
            say("status.update.none")
            return
        }
        let url = update.downloadURL ?? update.releaseURL
        if updateURLOpener.open(url) {
            say("status.update.opened", update.version)
        } else {
            fail("status.update.openFailed")
        }
    }

    func loadLibrary(allowEmptySelection: Bool = false) {
        do {
            libraryAssets = try store.load().assets
            let removedDisplays = Set(displayAssignments.filter { assignment in
                guard let assetID = assignment.value.assetID else { return false }
                return !libraryAssets.contains(where: { $0.id == assetID })
            }.keys)
            if !removedDisplays.isEmpty {
                wallpaperPlayer.stop(on: removedDisplays)
                for id in removedDisplays {
                    displayAssignments[id]?.assetID = nil
                    displayAssignments[id]?.isPlaying = false
                }
                saveDisplayAssignments()
            }
            normalizeLibrarySelection(allowEmpty: allowEmptySelection)
            loadWallpaperSettings()
            updatePlaylistRuns()
        } catch {
            fail(error)
        }
    }

    private func normalizeLibrarySelection(allowEmpty: Bool) {
        let validIds = Set(libraryAssets.map(\.id))
        selectedLibraryAssetIds = selectedLibraryAssetIds.intersection(validIds)
        if selectedLibraryAssetIds.isEmpty, !allowEmpty, let firstId = libraryAssets.first?.id {
            selectedLibraryAssetIds = [firstId]
        }
    }

    private func normalizeScannedSelection(allowEmpty: Bool) {
        let validIds = Set(scannedAssets.map(\.id))
        selectedScannedAssetIds = selectedScannedAssetIds.intersection(validIds)
        if selectedScannedAssetIds.isEmpty, !allowEmpty, let firstId = scannedAssets.first?.id {
            selectedScannedAssetIds = [firstId]
        }
    }

    private func syncLaunchAtLoginStatus() {
        isSyncingLaunchAtLogin = true
        launchAtLogin = loginItemController.isEnabled
        isSyncingLaunchAtLogin = false
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItemController.setEnabled(enabled)
            syncLaunchAtLoginStatus()
            say(enabled ? "status.login.on" : "status.login.off")
        } catch {
            syncLaunchAtLoginStatus()
            fail("status.login.failed", describe(error))
        }
    }

    private func setLockScreenAnimation(_ enabled: Bool) {
        do {
            try lockScreenAnimationController.setEnabled(
                enabled,
                activeAsset: lastActiveWallpaper,
                displayMode: shownDisplayMode(of: lastActiveWallpaper)
            )
            userDefaults.set(enabled, forKey: PreferenceKey.lockScreenAnimationEnabled)
            if enabled { lastActiveWallpaper.map(SceneWallpaperContentFactory.recordForSystemIfNeeded) }
            say(enabled ? "status.saver.installed" : "status.saver.off")
        } catch {
            isSyncingLockScreenAnimation = true
            lockScreenAnimationEnabled = oldLockScreenAnimationPreference()
            isSyncingLockScreenAnimation = false
            fail("status.saver.changeFailed", describe(error))
        }
    }

    private func configureDisplays() {
        if let saved: DisplayArrangement = load(forKey: PreferenceKey.displayArrangement) { displayArrangement = saved }
        mutedDisplayIDs = load(forKey: PreferenceKey.mutedDisplayIDs) ?? []
        connectedDisplays = displaysProvider()
        displayObservation = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refreshConnectedDisplays() }
            }
        if let player = wallpaperPlayer as? WallpaperPlayer {
            player.errorHandler = { [weak self] message in self?.fail(message: message) }
            player.ruleLoadHandler = { [weak self] in self?.followRuleLoads($0) }
            ShortcutCenter.shared.perform = { [weak self] in self?.perform($0) }
            ShortcutCenter.shared.load = { [weak self] name in
                self?.savedPlaylists.first { $0.name == name }.map { self?.loadPlaylist($0) }
            }
        }
    }

    private func useShortcuts() {
        let playlists = savedPlaylists.compactMap { saved in saved.shortcut.map { (saved.name, $0) } }
        refusedShortcuts = ShortcutCenter.shared.use(shortcuts, playlists: playlists)
    }

    /// The window is always about one display; which one matters only once there are several.
    func chooseDisplay() {
        guard selectedDisplayID.isEmpty || !connectedDisplays.contains(where: { $0.id == selectedDisplayID }) else { return }
        selectedDisplayID = (connectedDisplays.first(where: \.isPrimary) ?? connectedDisplays.first)?.id ?? ""
    }

    func refreshConnectedDisplays() { connectedDisplays = displaysProvider() }

    private func saveDisplayAssignments() {
        guard let data = try? JSONEncoder().encode(displayAssignments) else { return }
        userDefaults.set(data, forKey: PreferenceKey.displayAssignments)
    }

    private func restorePreferences() {
        restoringPreferences = true
        defer { restoringPreferences = false }
        if let data = userDefaults.data(forKey: PreferenceKey.displayAssignments),
           let saved = try? JSONDecoder().decode([String: DisplayWallpaperAssignment].self, from: data) {
            displayAssignments = saved
        }
        recentAssetIDs = userDefaults.stringArray(forKey: PreferenceKey.recentAssetIDs) ?? []
        if let rawDisplayMode = userDefaults.string(forKey: PreferenceKey.displayMode),
           let storedDisplayMode = WallpaperDisplayMode(rawValue: rawDisplayMode) {
            displayMode = storedDisplayMode
        }
        if let rules: PlaybackRules = load(forKey: PreferenceKey.playbackRules) {
            playbackRules = rules
        } else if userDefaults.bool(forKey: "autoPauseWhenCovered") {
            // Earlier versions had one switch, for any window at all.
            playbackRules.focused = .pause
        }
        shortcuts = load(forKey: PreferenceKey.shortcuts) ?? [:]
        beforeRules = load(forKey: PreferenceKey.beforeRules)
        preferLiveScenes = userDefaults.object(forKey: PreferenceKey.preferLiveScenes) as? Bool ?? true
        if let quality: RenderQuality = load(forKey: PreferenceKey.renderQuality) {
            renderQuality = quality
        } else {
            renderQuality = RenderQuality(processing: userDefaults.string(forKey: "scenePostProcessing").flatMap(ScenePostProcessing.init) ?? .standard)
        }
        hideDesktopItems = userDefaults.bool(forKey: PreferenceKey.hideDesktopItems)
        audioReactiveEnabled = userDefaults.bool(forKey: PreferenceKey.audioReactiveEnabled)
        mediaIntegrationEnabled = userDefaults.bool(forKey: PreferenceKey.mediaIntegrationEnabled)
        if userDefaults.object(forKey: PreferenceKey.wallpaperAudioEnabled) != nil {
            wallpaperAudioEnabled = userDefaults.bool(forKey: PreferenceKey.wallpaperAudioEnabled)
        }
        if userDefaults.object(forKey: PreferenceKey.wallpaperAudioVolume) != nil {
            wallpaperAudioVolume = userDefaults.double(forKey: PreferenceKey.wallpaperAudioVolume)
        }
        if userDefaults.object(forKey: PreferenceKey.lockScreenAnimationEnabled) != nil {
            isSyncingLockScreenAnimation = true
            lockScreenAnimationEnabled = userDefaults.bool(forKey: PreferenceKey.lockScreenAnimationEnabled)
            isSyncingLockScreenAnimation = false
        }
        if userDefaults.object(forKey: PreferenceKey.automaticallyCheckForUpdates) != nil {
            automaticallyCheckForUpdates = userDefaults.bool(forKey: PreferenceKey.automaticallyCheckForUpdates)
        }
        isSyncingSystemWallpaperPreference = true
        systemWallpaperEnabled = SystemWallpaperMode.isAvailable
            && userDefaults.bool(forKey: PreferenceKey.systemWallpaperEnabled)
        matchesDesktopPicture = userDefaults.object(forKey: PreferenceKey.matchesDesktopPicture) as? Bool ?? true
        isSyncingSystemWallpaperPreference = false
        sceneAssetsDirectory = restoredSceneAssetsDirectory()
        SceneEngineRendererConfiguration.overrideAssetsPath = sceneAssetsDirectory.isEmpty ? nil : sceneAssetsDirectory
        if let rawLanguage = userDefaults.string(forKey: PreferenceKey.language),
           let storedLanguage = AppLanguage(rawValue: rawLanguage) {
            language = storedLanguage
        }
        if let rawScannedSortOrder = userDefaults.string(forKey: PreferenceKey.scannedSortOrder),
           let storedScannedSortOrder = ScannedAssetSortOrder(rawValue: rawScannedSortOrder) {
            scannedSortOrder = storedScannedSortOrder
        }
    }

    private func restoredSceneAssetsDirectory() -> String {
        guard let storedPath = userDefaults.string(forKey: PreferenceKey.sceneEngineAssetsDirectory),
              !storedPath.isEmpty else {
            return ""
        }
        let storedURL = URL(filePath: storedPath).standardizedFileURL
        guard SceneEngineRendererConfiguration.isValidAssetsDirectory(storedURL) else {
            return storedPath
        }
        do {
            let localURL = try copySceneAssetsToDefaultLocation(from: storedURL)
            userDefaults.set(localURL.path, forKey: PreferenceKey.sceneEngineAssetsDirectory)
            return localURL.path
        } catch {
            return storedPath
        }
    }

    private func sortScannedAssets() {
        scannedAssets = sortedScannedAssets(scannedAssets)
        normalizeScannedSelection(allowEmpty: true)
    }

    private func sortedScannedAssets(_ assets: [WallpaperAsset]) -> [WallpaperAsset] {
        switch scannedSortOrder {
        case .dateAdded:
            assets.sorted(by: dateAddedSort)
        case .name:
            assets.sorted { lhs, rhs in
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame {
                    return titleOrder == .orderedAscending
                }
                return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
            }
        }
    }

    private var lastActiveWallpaper: WallpaperAsset? {
        if let id = userDefaults.string(forKey: PreferenceKey.lastPlayedAssetId),
           let asset = libraryAssets.first(where: { $0.id == id }) { return asset }
        return selectedLibraryAsset
    }

    private func playLastWallpaperIfAvailable() {
        if userDefaults.data(forKey: PreferenceKey.displayAssignments) != nil {
            if let id = userDefaults.string(forKey: PreferenceKey.lastPlayedAssetId),
               libraryAssets.contains(where: { $0.id == id }) {
                selectedLibraryAssetId = id
            }
            for (displayID, assignment) in displayAssignments where assignment.isPlaying {
                guard let asset = libraryAssets.first(where: { $0.id == assignment.assetID }) else { continue }
                do {
                    try applyWallpaper(asset, on: [displayID], remember: false)
                } catch {
                    fail("status.restoreFailed", asset.title, describe(error))
                }
            }
            return
        }
        guard let id = userDefaults.string(forKey: PreferenceKey.lastPlayedAssetId),
              let asset = libraryAssets.first(where: { $0.id == id }),
              asset.supportStatus == .playable else {
            return
        }
        selectedLibraryAssetId = id
        do {
            try applyWallpaper(asset, on: selectedDisplayIDs, remember: false)
        } catch {
            userDefaults.removeObject(forKey: PreferenceKey.lastPlayedAssetId)
            fail("status.restoreFailed", asset.title, describe(error))
        }
    }

    private func restoreLockScreenAnimationIfNeeded() {
        guard lockScreenAnimationEnabled else {
            return
        }
        lastActiveWallpaper.map(SceneWallpaperContentFactory.recordForSystemIfNeeded)
        do {
            try lockScreenAnimationController.setEnabled(
                true,
                activeAsset: lastActiveWallpaper,
                displayMode: shownDisplayMode(of: lastActiveWallpaper)
            )
        } catch {
            fail("status.saver.restoreFailed", describe(error))
        }
    }

    private func play(asset: WallpaperAsset, remember: Bool) throws {
        try applyWallpaper(asset, on: selectedDisplayIDs, remember: remember)
        recentAssetIDs = Array(([asset.id] + recentAssetIDs.filter { $0 != asset.id }).prefix(10))
        userDefaults.set(recentAssetIDs, forKey: PreferenceKey.recentAssetIDs)
    }

    private func reportReadyPlayback(_ asset: WallpaperAsset, updateScreenSaver: Bool, readyStatus: String?) {
        let lockScreenError = updateScreenSaver ? refreshLockScreenAnimationConfiguration(asset: asset) : nil
        let playbackStatus = readyStatus ?? L("workshop.play.ready")
        status = lockScreenError.map {
            "\(playbackStatus) \(text("status.saver.changeFailed", $0))"
        } ?? playbackStatus
    }

    /// Fires once a scene's background video render finishes. Bumps
    /// `sceneVideoRenderRevision` so the library list's "renders on first
    /// play" badge flips to "playable" immediately (see the doc comment on
    /// that property for why the plain `libraryAssets`/`status` publishes
    /// aren't enough), then refreshes the lock screen animation config.
    func handleSceneVideoRenderCompletion(assetId: String) {
        sceneVideoRenderRevision += 1
        if systemWallpaperEnabled, displayAssignments.values.contains(where: { $0.isPlaying && $0.assetID == assetId }) { scheduleSystemWallpaperSync() }
        refreshLockScreenAnimationConfigurationAfterSceneVideoRender(assetId: assetId)
    }

    /// A scene's first render is asynchronous: `refreshLockScreenAnimationConfiguration`
    /// only ever sees the fresh cached video if it's called again once the
    /// render completes. Without this, the lock screen config would stay
    /// pinned to the scene's still image (written on the initial play) until
    /// the user replayed the wallpaper.
    private func refreshLockScreenAnimationConfigurationAfterSceneVideoRender(assetId: String) {
        guard let asset = lastActiveWallpaper, asset.id == assetId else { return }
        _ = refreshLockScreenAnimationConfiguration(asset: asset)
    }

    private func refreshLockScreenAnimationConfiguration(asset: WallpaperAsset) -> String? {
        guard lockScreenAnimationEnabled else {
            return nil
        }
        SceneWallpaperContentFactory.recordForSystemIfNeeded(asset)
        do {
            try lockScreenAnimationController.updateActiveAsset(asset, displayMode: shownDisplayMode(of: asset))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func oldLockScreenAnimationPreference() -> Bool {
        guard userDefaults.object(forKey: PreferenceKey.lockScreenAnimationEnabled) != nil else {
            return false
        }
        return userDefaults.bool(forKey: PreferenceKey.lockScreenAnimationEnabled)
    }

    private func convertedAsset(_ asset: WallpaperAsset, output: URL) -> WallpaperAsset {
        WallpaperAsset(
            id: asset.id,
            title: asset.title,
            kind: .video,
            supportStatus: .playable,
            source: asset.source,
            projectDirectory: asset.projectDirectory,
            entrypoint: output.path,
            thumbnail: asset.thumbnail,
            workshopId: asset.workshopId,
            dateAdded: asset.dateAdded,
            redistributionAllowed: false,
            issues: asset.issues.filter { $0.code != "needs_conversion" }
        )
    }

    func isNewScannedAsset(_ asset: WallpaperAsset) -> Bool {
        guard let lastImportAt = userDefaults.object(forKey: PreferenceKey.lastImportAt) as? Date,
              let dateAdded = asset.dateAdded else {
            return false
        }
        return dateAdded > lastImportAt
    }

    private func scheduleAutomaticUpdateCheck(force: Bool = false) {
        Task {
            await performAutomaticUpdateCheckIfNeeded(force: force)
        }
    }

    private func applyUpdateCheckResult(_ result: UpdateCheckResult, userInitiated: Bool) {
        switch result {
        case .upToDate(_, let latestVersion):
            availableUpdate = nil
            if userInitiated {
                say("status.update.latest", latestVersion)
                updateAlert = UpdateAlert(
                    title: L("update.alert.latest"),
                    message: text("status.update.latest", latestVersion)
                )
            }
        case .updateAvailable(let update):
            availableUpdate = update
            say("status.update.available", update.version)
            if userInitiated {
                updateAlert = UpdateAlert(
                    title: L("update.alert.available"),
                    message: text("status.update.available", update.version)
                )
            }
        }
    }

    private static let videoContentTypes: [UTType] = [
        .movie,
        .mpeg4Movie,
        .quickTimeMovie
    ] + ["m4v", "webm", "mkv", "avi"].compactMap { UTType(filenameExtension: $0) }

    private static let automaticUpdateCheckInterval: TimeInterval = 12 * 60 * 60
}

extension AppViewModel {
    var playableLibraryAssets: [WallpaperAsset] {
        libraryAssets.filter { $0.supportStatus == .playable }
    }

    func playFromPlaylist(_ asset: WallpaperAsset, on ids: Set<String>, transition: WallpaperTransition, duration: TimeInterval) -> Bool {
        wallpaperPlayer.setNextTransition(transition, duration: duration, on: ids)
        do {
            try applyWallpaper(asset, on: ids)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// Without a playlist that changes by itself, nothing has to be watched.
    func startPlaylistTimer(_ isNeeded: Bool) {
        guard isNeeded != (playlistTimer != nil) else { return }
        playlistTimer?.invalidate()
        playlistTimer = nil
        guard isNeeded else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkPlaylists() } }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        playlistTimer = timer
    }

    private func applyWallpaper(
        _ asset: WallpaperAsset, on ids: Set<String>, mode: WallpaperDisplayMode? = nil, remember: Bool = true,
        readyStatus: String? = nil
    ) throws {
        guard !ids.isEmpty else { throw PlaybackError.noScreens }
        let intent = applicationIntentID
        if asset.kind == .scene, SceneEngineRendererConfiguration.assetsDirectoryURL() == nil {
            sceneWithoutAssets = (asset, ids, intent)
            if sceneAssetsRefusedID == asset.id { sceneAssetsIntentID = intent }
            sceneAssetsRefusedID = nil
            activeWorkshop?.fetchNeededSceneAssets()
        }
        let requestID = UUID()
        let modes = Dictionary(uniqueKeysWithValues: ids.map { ($0, mode ?? displayMode(of: asset, on: $0)) })
        let earlierModes = ids.reduce(into: [:]) { $0[$1] = displayAssignments[$1]?.displayMode }
        let initialMode = modes.values.first.flatMap { first in modes.values.allSatisfy { $0 == first } ? first : nil } ?? displayMode
        for id in ids { requestedPlayback[id] = (asset, requestID) }
        playbackEvent = nil
        status = L("workshop.play.requested")
        do {
            try wallpaperPlayer.play(asset: asset, on: ids,
                displayMode: initialMode, audioEnabled: isAudible, audioVolume: wallpaperAudioVolume
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let readyIDs):
                    let completedIDs = readyIDs.filter { self.requestedPlayback[$0]?.requestID == requestID }
                    guard !completedIDs.isEmpty else { return }
                    for id in completedIDs {
                        // One chosen while the wallpaper was loading wins.
                        let current = self.displayAssignments[id]?.displayMode
                        let mode = (current != earlierModes[id] ? current : modes[id]) ?? self.displayMode
                        self.wallpaperPlayer.setDisplayMode(mode, on: [id])
                        self.displayAssignments[id] = DisplayWallpaperAssignment(assetID: asset.id, displayMode: mode, isPlaying: true)
                        self.requestedPlayback[id] = nil
                    }
                    self.saveDisplayAssignments()
                    self.scheduleSystemWallpaperSync()
                    if self.applicationIntentID == intent {
                        if remember { self.userDefaults.set(asset.id, forKey: PreferenceKey.lastPlayedAssetId) }
                        self.activeWallpaperAssetID = asset.id
                        self.reportReadyPlayback(asset, updateScreenSaver: remember, readyStatus: readyStatus)
                        self.playbackEvent = .ready(assetID: asset.id)
                    }
                case .failure(let error):
                    let failedIDs = ids.filter { self.requestedPlayback[$0]?.requestID == requestID }
                    guard !failedIDs.isEmpty else { return }
                    for id in failedIDs { self.requestedPlayback[id] = nil }
                    if self.applicationIntentID == intent {
                        self.fail(error)
                        self.playbackEvent = .failed(assetID: asset.id, message: error.localizedDescription)
                    }
                }
            }
        } catch {
            for id in ids where requestedPlayback[id]?.requestID == requestID { requestedPlayback[id] = nil }
            throw error
        }
    }

}

private enum PreferenceKey {
    static let displayAssignments = "displayWallpaperAssignments"
    static let wallpaperAdjustments = "wallpaperAdjustments"
    static let wallpaperPresets = "wallpaperPresets"
    static let displayPlaylists = "displayPlaylists"
    static let playlist = "playlist"
    static let recentAssetIDs = "recentAssetIDs"
    static let favorites = "library.favorites"
    static let savedPlaylists = "savedPlaylists"
    static let displayArrangement = "displayArrangement"
    static let mutedDisplayIDs = "mutedDisplayIDs"
    static let displayProfiles = "displayProfiles"
    static let rotationDisplayIDs = "rotationDisplayIDs"
    static let displayMode = "displayMode"
    static let playbackRules = "playbackRules"
    static let shortcuts = "shortcuts"
    static let beforeRules = "beforeRules"
    static let lockScreenAnimationEnabled = "lockScreenAnimationEnabled"
    static let lastPlayedAssetId = "lastPlayedAssetId"
    static let automaticallyCheckForUpdates = "automaticallyCheckForUpdates"
    static let lastUpdateCheckAt = "lastUpdateCheckAt"
    static let sceneEngineAssetsDirectory = "sceneEngineAssetsDirectory"
    static let audioReactiveEnabled = "audioReactiveEnabled"
    static let mediaIntegrationEnabled = "mediaIntegrationEnabled"
    static let preferLiveScenes = "preferLiveScenes"
    static let renderQuality = "renderQuality"
    static let hideDesktopItems = "hideDesktopItems"
    static let wallpaperAudioEnabled = "wallpaperAudioEnabled"
    static let wallpaperAudioVolume = "wallpaperAudioVolume"
    static let language = "language"
    static let rotationEnabled = "rotationEnabled"
    static let rotationShuffle = "rotationShuffle"
    static let rotationInterval = "rotationInterval"
    static let scannedSortOrder = "scannedSortOrder"
    static let lastImportAt = "lastImportAt"
    static let systemWallpaperEnabled = "systemWallpaperEnabled"
    static let matchesDesktopPicture = "matchesDesktopPicture"
}

private func dateAddedSort(_ lhs: WallpaperAsset, _ rhs: WallpaperAsset) -> Bool {
    switch (lhs.dateAdded, rhs.dateAdded) {
    case let (left?, right?) where left != right:
        return left > right
    case (_?, nil):
        return true
    case (nil, _?):
        return false
    default:
        return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
    }
}

// MARK: - System wallpaper mode

extension AppViewModel {
    /// Brings the extension in line with what each display plays. It shows the wallpaper's film while macOS hides
    /// the app's window; that window stays, for it alone has sound, scripts and answers to the pointer.
    /// Calls made while one runs are folded into one more pass.
    func scheduleSystemWallpaperSync() {
        guard SystemWallpaperMode.isAvailable else { return }
        if systemWallpaperSyncTask != nil {
            systemWallpaperSyncAgain = true
            return
        }
        systemWallpaperSyncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.systemWallpaperSyncAgain = false
                await self.syncSystemWallpaper()
            } while self.systemWallpaperSyncAgain
            self.systemWallpaperSyncTask = nil
        }
    }

    private func syncSystemWallpaper() async {
        let connected = Set(WallpaperDisplay.connected().map(\.id))
        var playing: [String: WallpaperAsset] = [:]
        for (id, assignment) in displayAssignments where assignment.isPlaying && connected.contains(id) {
            if let asset = libraryAssets.first(where: { $0.id == assignment.assetID }) { playing[id] = asset }
        }
        do {
            guard systemWallpaperEnabled else {
                if matchesDesktopPicture, !playing.isEmpty { try await matchDesktopPicture(to: playing) } else { try systemWallpaperMode.restore() }
                return
            }
            for asset in playing.values { SceneWallpaperContentFactory.recordForSystemIfNeeded(asset) }
            _ = try await systemWallpaperMode.apply(playing)
        } catch {
            fail(error)
        }
    }

    private func matchDesktopPicture(to playing: [String: WallpaperAsset]) async throws {
        let shown = systemWallpaperMode.shownPictures(), folder = DesktopPicture.folder, strip = DesktopPicture.strip()
        var screens: [String: NSScreen] = [:], names: [String: String] = [:]
        for screen in NSScreen.screens {
            guard let id = SystemWallpaperMode.displayID(for: screen), let asset = playing[id] else { continue }
            screens[id] = screen
            names[id] = DesktopPicture.fileName(assetID: asset.id, propertySuffix: WallpaperPropertyOverrides.cacheSuffix(of: asset), displayID: id, size: screen.frame.size, strip: strip)
        }
        func isKept(_ id: String) -> Bool {
            names[id].map { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) } == true
        }
        func isDone(_ id: String) -> Bool {
            shown[id] == names[id] && isKept(id)
        }
        if shown.count == names.count, names.keys.allSatisfy(isDone) { return }
        // Once the new wallpaper has faded in, and not for each one while someone looks through them.
        if !names.keys.allSatisfy(isKept) { try? await Task.sleep(for: .seconds(4)) }
        guard !systemWallpaperSyncAgain else { return }
        var pictures: [String: URL] = [:]
        for (id, name) in names {
            let url = folder.appending(path: name)
            if !isKept(id), let screen = screens[id] {
                guard let picture = await wallpaperPlayer.picture(on: id),
                      let topped = DesktopPicture.shaded(picture, menuBar: (screen.frame.maxY - screen.visibleFrame.maxY) / screen.frame.height),
                      let shaded = DesktopPicture.shaded(topped, strip: strip, width: screen.frame.width) else { continue }
                try DesktopPicture.write(shaded, to: url)
            }
            pictures[id] = url
        }
        guard !pictures.isEmpty, !systemWallpaperSyncAgain else { return }
        try systemWallpaperMode.show(pictures)
        let kept = Set(pictures.values.map(\.lastPathComponent))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Which wallpaper every display shows, and how.
struct DisplayProfile: Codable, Equatable, Identifiable {
    var name: String
    var assignments: [String: DisplayWallpaperAssignment]
    var playlists: [String: DisplayPlaylist]?
    var arrangement: DisplayArrangement?
    var id: String { name }
}

/// What the browser's Cancel button returns to.
struct BrowsingState: Equatable {
    var assignments: [String: DisplayWallpaperAssignment]
    var adjustments: [WallpaperAsset.ID: WallpaperAdjustments]
    var playlists: [String: DisplayPlaylist]
    var arrangement: DisplayArrangement
    var muted: Set<String>
}

enum BrowserRequest: Equatable { case library, workshop }

// MARK: - Per-wallpaper settings and playlists

extension AppViewModel {
    func adjustments(for id: WallpaperAsset.ID) -> WallpaperAdjustments { adjustments[id] ?? WallpaperAdjustments() }

    func updateAdjustments(for asset: WallpaperAsset, _ change: (inout WallpaperAdjustments) -> Void) {
        var value = adjustments(for: asset.id)
        change(&value)
        let before = adjustments(for: asset.id)
        guard value != before else { return }
        adjustments[asset.id] = value == WallpaperAdjustments() ? nil : value
        wallpaperPlayer.setAdjustments(value, for: asset)
        store(adjustments, forKey: PreferenceKey.wallpaperAdjustments)
        if let mode = value.displayMode, mode != before.displayMode { show(asset, in: mode) }
        if asset.kind == .scene, value.properties != before.properties { followSettings(of: asset) }
    }

    /// What macOS shows by itself is made anew once the user has stopped changing a scene.
    private func followSettings(of asset: WallpaperAsset) {
        settingsFollowUp?.cancel()
        settingsFollowUp = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            refreshLockScreenAnimationConfigurationAfterSceneVideoRender(assetId: asset.id)
            if displayAssignments.values.contains(where: { $0.isPlaying && $0.assetID == asset.id }) { scheduleSystemWallpaperSync() }
        }
    }

    private func show(_ asset: WallpaperAsset, in mode: WallpaperDisplayMode) {
        let ids = Set(displayAssignments.filter { $0.value.assetID == asset.id && $0.value.displayMode != mode }.keys)
        guard !ids.isEmpty else { return }
        for id in ids { displayAssignments[id]?.displayMode = mode }
        wallpaperPlayer.setDisplayMode(mode, on: ids)
        saveDisplayAssignments()
        if lockScreenAnimationEnabled, let active = lastActiveWallpaper, active.id == asset.id { _ = refreshLockScreenAnimationConfiguration(asset: active) }
    }

    /// All that is set for the wallpaper, with the alignment it is shown in.
    func completeAdjustments(for asset: WallpaperAsset) -> WallpaperAdjustments {
        var value = adjustments(for: asset.id)
        value.displayMode = value.displayMode ?? shownDisplayMode(of: asset)
        return value
    }

    /// Takes over a whole set. One from before alignment was part of it leaves the alignment alone.
    func replaceAdjustments(for asset: WallpaperAsset, with new: WallpaperAdjustments) {
        updateAdjustments(for: asset) {
            let mode = $0.displayMode
            $0 = new
            $0.displayMode = new.displayMode ?? mode
        }
    }

    func resetAdjustments(for asset: WallpaperAsset) {
        updateAdjustments(for: asset) {
            $0 = WallpaperAdjustments()
            $0.displayMode = .fill
        }
    }

    func savePreset(named name: String, for asset: WallpaperAsset) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let preset = WallpaperPreset(name: name, adjustments: completeAdjustments(for: asset))
        if let index = presets[asset.id]?.firstIndex(where: { $0.name == name }) {
            presets[asset.id]?[index] = preset
        } else {
            presets[asset.id, default: []].append(preset)
        }
        store(presets, forKey: PreferenceKey.wallpaperPresets)
    }

    /// Gives every wallpaper the look of this one; what only this one has stays with it.
    func applyAdjustmentsEverywhere(from asset: WallpaperAsset) {
        let shared = completeAdjustments(for: asset)
        for other in libraryAssets where other.id != asset.id {
            updateAdjustments(for: other) { value in
                let properties = value.properties
                value = shared
                value.properties = properties
            }
        }
    }

    func applyPreset(_ preset: WallpaperPreset, to asset: WallpaperAsset) {
        replaceAdjustments(for: asset, with: preset.adjustments)
    }

    func deletePreset(_ preset: WallpaperPreset, of asset: WallpaperAsset) {
        presets[asset.id]?.removeAll { $0.name == preset.name }
        store(presets, forKey: PreferenceKey.wallpaperPresets)
    }

    func savePlaylists() { store(displayPlaylists, forKey: PreferenceKey.displayPlaylists) }

    func toggleFavorite(_ id: WallpaperAsset.ID) {
        if favorites.remove(id) == nil { favorites.insert(id) }
    }

    func storeSavedPlaylists() { store(savedPlaylists, forKey: PreferenceKey.savedPlaylists) }

    // MARK: Cancel

    var isBrowsing: Bool { browsingStart != nil }

    /// The browser shows every choice on the desktop at once; Cancel undoes all of them.
    func beginBrowsing() {
        guard browsingStart == nil else { return }
        browsingStart = BrowsingState(assignments: displayAssignments, adjustments: adjustments, playlists: displayPlaylists, arrangement: displayArrangement, muted: mutedDisplayIDs)
    }

    func endBrowsing() { browsingStart = nil }

    func cancelBrowsing() {
        guard let start = browsingStart else { return }
        browsingStart = nil
        beginApplicationIntent()
        displayArrangement = start.arrangement
        if mutedDisplayIDs != start.muted { mutedDisplayIDs = start.muted }
        let connected = Set(connectedDisplays.map(\.id))
        requestedPlayback = [:]
        wallpaperPlayer.cancelPendingPlayback(on: connected)
        for asset in libraryAssets where adjustments(for: asset.id) != start.adjustments[asset.id] ?? WallpaperAdjustments() {
            updateAdjustments(for: asset) { $0 = start.adjustments[asset.id] ?? WallpaperAdjustments() }
        }
        displayPlaylists = start.playlists
        savePlaylists()
        updatePlaylistRuns()
        showAssignments(start.assignments, on: connected)
    }

    /// Changes only the displays that show something else.
    func showAssignments(_ saved: [String: DisplayWallpaperAssignment], on ids: Set<String>) {
        for id in ids {
            let before = displayAssignments[id], wanted = saved[id]
            guard before != wanted else { continue }
            if let mode = wanted?.displayMode, before?.displayMode != mode {
                displayAssignments[id]?.displayMode = mode
                wallpaperPlayer.setDisplayMode(mode, on: [id])
            }
            let asset = wanted?.isPlaying == true ? libraryAssets.first { $0.id == wanted?.assetID && $0.supportStatus == .playable } : nil
            if let asset {
                guard before?.assetID != asset.id || before?.isPlaying != true else { continue }
                do { try applyWallpaper(asset, on: [id], mode: wanted?.displayMode) } catch { fail(error) }
            } else {
                requestedPlayback[id] = nil
                wallpaperPlayer.stop(on: [id])
                displayAssignments[id] = wanted ?? before
                displayAssignments[id]?.isPlaying = false
            }
        }
        saveDisplayAssignments()
        scheduleSystemWallpaperSync()
    }

    func saveDisplayProfile(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let connected = Set(connectedDisplays.map(\.id))
        let profile = DisplayProfile(name: name, assignments: displayAssignments.filter { connected.contains($0.key) },
                                     playlists: displayPlaylists.filter { connected.contains($0.key) }, arrangement: displayArrangement)
        displayProfiles.removeAll { $0.name == name }
        displayProfiles.append(profile)
        store(displayProfiles, forKey: PreferenceKey.displayProfiles)
    }

    func deleteDisplayProfile(_ profile: DisplayProfile) {
        displayProfiles.removeAll { $0.name == profile.name }
        store(displayProfiles, forKey: PreferenceKey.displayProfiles)
    }

    /// Displays the profile does not know keep what they show.
    func applyDisplayProfile(_ profile: DisplayProfile) {
        beginApplicationIntent()
        displayArrangement = profile.arrangement ?? displayArrangement
        let ids = Set(connectedDisplays.map(\.id).filter { profile.assignments[$0] != nil })
        for id in ids { displayPlaylists[id] = profile.playlists?[id] }
        savePlaylists()
        updatePlaylistRuns()
        showAssignments(profile.assignments, on: ids)
    }

    /// Runs with every library load, so settings of removed wallpapers go with them.
    private func loadWallpaperSettings() {
        let ids = Set(libraryAssets.map(\.id))
        adjustments = (load(forKey: PreferenceKey.wallpaperAdjustments) ?? [:]).filter { ids.contains($0.key) }
        presets = (load(forKey: PreferenceKey.wallpaperPresets) ?? [:]).filter { ids.contains($0.key) }
        displayPlaylists = (load(forKey: PreferenceKey.displayPlaylists) ?? oldPlaylists()).mapValues { saved in
            var playlist = saved
            playlist.items.removeAll { !ids.contains($0) }
            playlist.nightItems.removeAll { !ids.contains($0) }
            return playlist
        }
        favorites = load(forKey: PreferenceKey.favorites) ?? []
        savedPlaylists = load(forKey: PreferenceKey.savedPlaylists) ?? []
        displayProfiles = load(forKey: PreferenceKey.displayProfiles) ?? []
        for asset in libraryAssets {
            if let value = adjustments[asset.id] { wallpaperPlayer.setAdjustments(value, for: asset) }
        }
    }

    /// Earlier versions had one playlist for all displays, a switch for it, and played the whole library when it was empty.
    private func oldPlaylists() -> [String: DisplayPlaylist] {
        let isRotating = userDefaults.bool(forKey: PreferenceKey.rotationEnabled)
        var playlist = DisplayPlaylist(items: load(forKey: PreferenceKey.playlist) ?? [])
        if playlist.items.isEmpty, isRotating { playlist.items = playableLibraryAssets.map(\.id) }
        guard !playlist.items.isEmpty else { return [:] }
        playlist.options.timing = isRotating ? .timer : .never
        playlist.options.isShuffled = userDefaults.bool(forKey: PreferenceKey.rotationShuffle)
        let interval = userDefaults.double(forKey: PreferenceKey.rotationInterval)
        playlist.options.minutes = max(1, Int(((interval > 0 ? interval : 300) / 60).rounded()))
        let chosen = userDefaults.stringArray(forKey: PreferenceKey.rotationDisplayIDs) ?? []
        let displays = isRotating && !chosen.isEmpty ? chosen : connectedDisplays.map(\.id)
        let playlists = Dictionary(uniqueKeysWithValues: Set(displays).map { ($0, playlist) })
        store(playlists, forKey: PreferenceKey.displayPlaylists)
        return playlists
    }

    private func store<Value: Encodable>(_ value: Value, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) { userDefaults.set(data, forKey: key) }
    }

    private func load<Value: Decodable>(forKey key: String) -> Value? {
        userDefaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
}

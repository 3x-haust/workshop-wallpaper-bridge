import AppKit

/// Everything the settings window changes; Cancel puts it all back.
struct EngineSettings: Equatable {
    var rules = PlaybackRules()
    var quality = RenderQuality()
    var shortcuts: [ShortcutAction: Shortcut] = [:]
    var prefersLiveScenes = true
    var hidesDesktopItems = false
    var usesSystemWallpaper = false
    var matchesDesktopPicture = true
    var playsSound = false
    var volume = 0.5
    var hearsSystemSound = false
    var showsMedia = false
    var opensAtLogin = false
    var animatesScreenSaver = false
    var checksForUpdates = true
    var language = AppLanguage.system
}

extension AppViewModel {
    var engineSettings: EngineSettings {
        EngineSettings(rules: playbackRules, quality: renderQuality, shortcuts: shortcuts, prefersLiveScenes: preferLiveScenes, hidesDesktopItems: hideDesktopItems,
                       usesSystemWallpaper: systemWallpaperEnabled, matchesDesktopPicture: matchesDesktopPicture, playsSound: wallpaperAudioEnabled, volume: wallpaperAudioVolume, hearsSystemSound: audioReactiveEnabled,
                       showsMedia: mediaIntegrationEnabled, opensAtLogin: launchAtLogin, animatesScreenSaver: lockScreenAnimationEnabled,
                       checksForUpdates: automaticallyCheckForUpdates, language: language)
    }

    /// Touches only what differs, as most of it restarts something.
    func apply(_ new: EngineSettings) {
        func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<AppViewModel, Value>, _ value: Value) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        set(\.playbackRules, new.rules); set(\.renderQuality, new.quality); set(\.shortcuts, new.shortcuts)
        set(\.preferLiveScenes, new.prefersLiveScenes); set(\.hideDesktopItems, new.hidesDesktopItems)
        set(\.systemWallpaperEnabled, new.usesSystemWallpaper); set(\.matchesDesktopPicture, new.matchesDesktopPicture); set(\.wallpaperAudioEnabled, new.playsSound); set(\.wallpaperAudioVolume, new.volume)
        set(\.audioReactiveEnabled, new.hearsSystemSound); set(\.mediaIntegrationEnabled, new.showsMedia)
        set(\.launchAtLogin, new.opensAtLogin); set(\.lockScreenAnimationEnabled, new.animatesScreenSaver)
        set(\.automaticallyCheckForUpdates, new.checksForUpdates); set(\.language, new.language)
    }

    // MARK: Rules that show something else

    /// The last rule wins; once none applies, everything is as it was before the first.
    func followRuleLoads(_ rules: [AppRule]) {
        guard let rule = rules.last else {
            guard let before = beforeRules else { return }
            beforeRules = nil
            applyDisplayProfile(before)
            return
        }
        if beforeRules == nil {
            let connected = Set(connectedDisplays.map(\.id))
            beforeRules = DisplayProfile(name: "", assignments: displayAssignments.filter { connected.contains($0.key) },
                                         playlists: displayPlaylists.filter { connected.contains($0.key) })
        }
        guard let target = rule.target else { return }
        switch rule.action {
        case .wallpaper: showByRule(DisplayPlaylist(items: [target]))
        case .playlist:
            if let saved = savedPlaylists.first(where: { $0.name == target }) {
                var playlist = DisplayPlaylist(items: saved.assetIDs, nightItems: saved.nightAssetIDs ?? [])
                if let options = saved.options { playlist.options = options }
                showByRule(playlist)
            }
        case .profile:
            if let profile = displayProfiles.first(where: { $0.name == target }) { applyDisplayProfile(profile) }
        case .mute, .pause, .stop: break
        }
    }

    private func showByRule(_ playlist: DisplayPlaylist) {
        let ids = Set(connectedDisplays.map(\.id))
        for id in ids { displayPlaylists[id] = playlist }
        savePlaylists()
        updatePlaylistRuns()
        if activePlaylists.contains(where: { $0.playlist.id == playlist.id }) {
            playNext(playlist, on: ids, isLaunch: true)
        } else if let asset = libraryAssets.first(where: { playlist.items.contains($0.id) }) {
            _ = playFromPlaylist(asset, on: ids, transition: playlist.options.transition, duration: playlist.options.transitionMilliseconds / 1000)
        }
    }

    // MARK: Shortcuts

    func perform(_ action: ShortcutAction) {
        switch action {
        case .pause: isPaused.toggle()
        case .stop: isStopped.toggle()
        case .mute: isMuted.toggle()
        case .next: for (playlist, displays) in activePlaylists { playNext(playlist, on: displays) }
        case .audioRecording: audioReactiveEnabled.toggle()
        case .desktopItems: hideDesktopItems.toggle()
        case .screenSaver: NSWorkspace.shared.openApplication(at: URL(filePath: "/System/Library/CoreServices/ScreenSaverEngine.app"), configuration: .init())
        case .browse:
            requestedPage = .library
            SettingsWindowCoordinator.shared.show(model: self)
        case .settings: SettingsWindowCoordinator.shared.showSettings(model: self)
        }
    }

    func resetSettings() {
        apply(EngineSettings())
    }
}

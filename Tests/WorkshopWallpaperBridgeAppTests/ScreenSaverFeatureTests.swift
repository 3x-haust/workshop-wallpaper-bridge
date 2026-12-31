import XCTest
@testable import WorkshopWallpaperBridgeApp

final class ScreenSaverFeatureTests: XCTestCase {
    func testScreenSaverSettingsOpenUsesWallpaperSettingsPane() throws {
        let source = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/LockScreenAnimationController.swift")

        XCTAssertTrue(source.contains("x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"))
        XCTAssertFalse(source.contains("x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension"))
    }

    func testScreenSaverControlsUseScreenSaverLanguage() throws {
        // Settings-tab and menu-bar controls source their labels from
        // Localizable.strings rather than string literals in Swift source.
        let settingsTab = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/SettingsTabView.swift")
        let localizableEn = try String(
            contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/Resources/en.lproj/Localizable.strings"
        )
        let statusMenu = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/StatusMenu.swift")
        let viewModel = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/AppViewModel.swift")

        XCTAssertTrue(settingsTab.contains("settings.animateScreenSaver"))
        XCTAssertTrue(localizableEn.contains("\"settings.animateScreenSaver\" = \"Animate Screen Saver\";"))
        XCTAssertTrue(statusMenu.contains("menu.changeScreenSaver"))
        XCTAssertTrue(viewModel.contains("status.saver.installed"))
        XCTAssertTrue(localizableEn.contains("\"status.saver.installed\" = \"Installed and selected the screen saver.\";"))
        XCTAssertFalse(statusMenu.contains("Animate Lock Screen"))
        XCTAssertFalse(viewModel.contains("Animated Lock Screen"))
    }

    func testSceneAssetsSettingsExposePickerAndReset() throws {
        let settingsTab = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/SettingsTabView.swift")
        let localizableEn = try String(
            contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/Resources/en.lproj/Localizable.strings"
        )
        let viewModel = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/AppViewModel.swift")

        XCTAssertTrue(settingsTab.contains("settings.scene.title"))
        XCTAssertTrue(localizableEn.contains("\"settings.scene.title\" = \"Scene Engine Assets\";"))
        XCTAssertTrue(localizableEn.contains("\"settings.scene.choose\" = \"Choose Assets Folder...\";"))
        XCTAssertTrue(settingsTab.contains("model.chooseSceneAssetsFolder()"))
        XCTAssertTrue(settingsTab.contains("model.clearSceneAssetsFolder()"))
        XCTAssertTrue(localizableEn.contains("steamapps/common/wallpaper_engine/assets"))
        XCTAssertTrue(localizableEn.contains("materials/"))
        XCTAssertTrue(localizableEn.contains("shaders/"))
        XCTAssertTrue(viewModel.contains("settings.scene.status.invalid"))
    }

    func testScreenSaverViewShowsFallbackInsteadOfBlackOnlyContent() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("showFallbackMessage"))
        XCTAssertTrue(source.contains("Workshop Wallpaper Bridge"))
        XCTAssertTrue(source.contains("Choose it in Wallpaper settings"))
        XCTAssertFalse(source.contains("@\"Workshop Wallpaper Bridge has no playable Screen Saver media selected.\""))
    }

    func testScreenSaverReadsConfigurationFromRealUserHomeOutsideLegacyHostContainer() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("#import <pwd.h>"))
        XCTAssertTrue(source.contains("#import <unistd.h>"))
        XCTAssertTrue(source.contains("- (NSArray<NSURL *> *)configurationURLs"))
        XCTAssertTrue(source.contains("- (NSURL *)realHomeApplicationSupportURL"))
        XCTAssertTrue(source.contains("getpwuid(getuid())"))
        XCTAssertTrue(source.contains("Library/Application Support"))
        XCTAssertTrue(source.contains("[self configurationURLFromApplicationSupport:realHomeApplicationSupport]"))
    }

    func testScreenSaverFallbackLayerUsesNonzeroBackingScale() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("- (CGFloat)backingScaleFactor"))
        XCTAssertTrue(source.contains("self.window.screen.backingScaleFactor"))
        XCTAssertTrue(source.contains("return 1.0"))
        XCTAssertTrue(source.contains("self.fallbackLayer.contentsScale = [self backingScaleFactor]"))
        XCTAssertFalse(source.contains("NSScreen.mainScreen.backingScaleFactor"))
    }

    func testScreenSaverKeepsStillFallbackVisibleBehindVideoPlayback() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("showVideoAtURL:[NSURL fileURLWithPath:sourcePath] fallbackImageURL:"))
        XCTAssertTrue(source.contains("- (void)showVideoAtURL:(NSURL *)url fallbackImageURL:(NSURL *)fallbackImageURL"))
        XCTAssertTrue(source.contains("if (hasFallbackImage) {\n        [self showImageAtURL:fallbackImageURL displayMode:displayMode];"))
        XCTAssertTrue(source.contains("self.playerLayer.hidden = hasFallbackImage"))
        XCTAssertTrue(source.contains("if (self.observedPlayerItem.status == AVPlayerItemStatusReadyToPlay)"))
        XCTAssertTrue(source.contains("[self revealVideoPlayback]"))
        XCTAssertTrue(source.contains("if (self.observedPlayerItem.status == AVPlayerItemStatusFailed)"))
        XCTAssertTrue(source.contains("self.playerLayer.hidden = YES"))
        XCTAssertTrue(source.contains("dispatch_async(dispatch_get_main_queue()"))
        XCTAssertTrue(source.contains("WorkshopWallpaperPlayerItemStatusContext"))
    }

    func testScreenSaverShowsDiagnosticInsteadOfBlackWhenStillImageFailsToLoad() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("CGImageRef cgImage = image ? [image CGImageForProposedRect:NULL context:nil hints:nil] : NULL;"))
        XCTAssertTrue(source.contains("if (!image || !cgImage) {"))
        XCTAssertTrue(source.contains("[self showFallbackMessage:[NSString stringWithFormat:@\"Could not load the wallpaper image at %@.\", url.path]];"))
    }

    func testSceneVideoRenderCompletionRefreshesLockScreenConfiguration() throws {
        let wallpaperPlayer = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/WallpaperPlayer.swift")
        let viewModel = try String(contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/AppViewModel.swift")

        XCTAssertTrue(wallpaperPlayer.contains("static var sceneVideoRenderCompletionHandler: ((String) -> Void)?"))
        XCTAssertTrue(wallpaperPlayer.contains("sceneVideoRenderCompletionHandler?(assetID)"))
        XCTAssertTrue(viewModel.contains("SceneWallpaperContentFactory.sceneVideoRenderCompletionHandler = { [weak self] assetId in"))
        XCTAssertTrue(viewModel.contains("refreshLockScreenAnimationConfigurationAfterSceneVideoRender(assetId: assetId)"))
    }

    func testLockScreenAnimationControllerReusesFreshCachedSceneVideoAsSourcePath() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperBridgeApp/LockScreenAnimationController.swift"
        )

        XCTAssertTrue(source.contains("if asset.kind == .scene {"))
        XCTAssertTrue(source.contains("SceneVideoCache.playableVideoURL(assetID: asset.id"))
    }

    func testLockScreenPrefersTheRenderersFilmThenTheBuiltInEnginesOne() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "films-\(UUID().uuidString)")
        let previous = SceneVideoCache.overrideCacheDirectoryURL
        SceneVideoCache.overrideCacheDirectoryURL = root
        defer { SceneVideoCache.overrideCacheDirectoryURL = previous; try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "scene.pkg")
        try Data([1]).write(to: source)
        func film(_ id: String) throws -> URL {
            let url = SceneVideoCache.cachedVideoURL(assetId: id)
            try Data([1]).write(to: url)
            return url
        }
        func playable() -> String? { SceneVideoCache.playableVideoURL(assetID: "a", propertySuffix: "-p1f", sourceURL: source)?.lastPathComponent }
        XCTAssertNil(playable())
        _ = try film("a")
        XCTAssertEqual(playable(), "a.mp4")
        let live = try film(SceneVideoCache.engineRecordingID(assetID: "a", propertySuffix: "-p1f"))
        XCTAssertEqual(playable(), "a-film-p1f.mp4")
        for other in ["a-film", "a-film-p2", "a-live", "a-live-p1f", "a-live-note", "b-film"] { _ = try film(other) }
        SceneVideoCache.removeOldEngineRecordings(assetID: "a", keeping: live)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
                       ["a-film-p1f.mp4", "a-live-note.mp4", "a.mp4", "b-film.mp4", "scene.pkg"])
        _ = try film("a-p1f")
        XCTAssertEqual(playable(), "a-p1f.mp4")
    }

    func testScreenSaverViewHasAppKitDrawingFallbackForLegacyHosts() throws {
        let source = try String(
            contentsOfFile: "Sources/WorkshopWallpaperLockScreenSaver/WorkshopWallpaperLockScreenSaverView.m"
        )

        XCTAssertTrue(source.contains("@property(nonatomic, strong) NSImage *fallbackImage"))
        XCTAssertTrue(source.contains("@property(nonatomic, copy) NSString *fallbackDisplayMode"))
        XCTAssertTrue(source.contains("@property(nonatomic, copy) NSString *fallbackMessage"))
        XCTAssertTrue(source.contains("- (void)drawRect:(NSRect)rect"))
        XCTAssertTrue(source.contains("[NSColor.blackColor setFill]"))
        XCTAssertTrue(source.contains("[self.fallbackImage drawInRect:"))
        XCTAssertTrue(source.contains("[self.fallbackMessage drawInRect:"))
        XCTAssertTrue(source.contains("[self fallbackImageRectForImageSize:self.fallbackImage.size displayMode:self.fallbackDisplayMode]"))
        XCTAssertTrue(source.contains("self.fallbackImage = image"))
        XCTAssertTrue(source.contains("self.fallbackDisplayMode = displayMode"))
        XCTAssertTrue(source.contains("self.fallbackMessage = nil"))
        XCTAssertTrue(source.contains("self.fallbackImage = nil"))
        XCTAssertTrue(source.contains("self.fallbackMessage = [NSString stringWithFormat:"))
        XCTAssertTrue(source.contains("self.layer.contents = (__bridge id)cgImage"))
        XCTAssertTrue(source.contains("self.layer.contentsGravity = [self contentsGravityForDisplayMode:displayMode]"))
        XCTAssertTrue(source.contains("self.layer.contents = nil"))
        XCTAssertTrue(source.contains("[self setNeedsDisplay:YES]"))
    }
}

import AppKit
import SwiftUI

struct StatusMenu: View {
    @ObservedObject var model: AppViewModel

    private var recent: [(id: String, title: String)] {
        model.recentAssetIDs.compactMap { id in model.libraryAssets.first { $0.id == id }.map { (id, $0.title) } }
    }

    var body: some View {
        Button(model.L("menu.changeWallpaper")) { open(.library) }
        Menu(model.L("menu.recent")) {
            ForEach(recent, id: \.id) { item in
                Button(item.title) { model.selectAndApplyLibraryAsset(item.id) }
            }
        }
        .disabled(recent.isEmpty)
        Button(model.L("menu.changeScreenSaver")) { model.openScreenSaverSettings() }
        Divider()
        Button(model.L("menu.browseWorkshop")) { open(.workshop) }
        Button(model.L("tab.settings")) { SettingsWindowCoordinator.shared.showSettings(model: model) }
        Divider()
        Button(model.L("menu.support")) { NSWorkspace.shared.open(SupportPage.url) }
        Divider()
        Toggle(model.L("menu.mute"), isOn: $model.isMuted).disabled(!model.wallpaperAudioEnabled)
        Button(model.L(model.isPaused ? "menu.resume" : "menu.pause")) { model.isPaused.toggle() }
        Button(model.L("menu.quit")) { NSApp.terminate(nil) }
    }

    private func open(_ page: BrowserRequest) {
        model.requestedPage = page
        SettingsWindowCoordinator.shared.show(model: model)
    }
}

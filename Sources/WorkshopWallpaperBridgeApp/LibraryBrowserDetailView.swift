import SwiftUI
import WorkshopWallpaperCore

struct LibraryBrowserDetailView: View {
    @ObservedObject var model: AppViewModel
    @State private var showsPreview = false

    var body: some View {
        if let asset = model.selectedLibraryAsset {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 11) {
                        BrowserInspectorHero(title: asset.title, url: libraryThumbnailURL(for: asset), expandLabel: model.L("library.preview.enlarge"),
                                             hasAuthor: asset.workshopId.flatMap { model.workshop.about[$0]?.creatorName } != nil) {
                            showsPreview = true
                        }
                        WallpaperFactsView(model: model, workshop: model.workshop, asset: asset).id(asset.id)
                        if let reason = model.unplayableReason(for: asset) {
                            LibrarySupportBadge(model: model, asset: asset, sceneVideoRenderRevision: model.sceneVideoRenderRevision)
                            Text(reason)
                                .font(.browser(14)).foregroundStyle(BrowserPalette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        actions(asset)
                    }
                    WallpaperSettingsSection(model: model, asset: asset).id(asset.id)
                }
                .browserScroller()
            }
            .sheet(isPresented: $showsPreview) {
                BrowserLargePreview(model: model, title: asset.title, url: libraryThumbnailURL(for: asset))
            }
        } else {
            BrowserEmptyState(symbol: .image, title: model.L("library.preview.placeholder"), message: "")
        }
    }

    private func actions(_ asset: WallpaperAsset) -> some View {
        HStack(spacing: 4) {
            if asset.supportStatus == .needsConversion {
                Button { model.convertSelected() } label: { BrowserLabel(model.L("library.convert"), .film) }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).disabled(model.isWorking)
            } else if workshopPage(asset) != nil {
                Button { model.requestRemoveSelectedLibraryAssets() } label: { BrowserLabel(model.L("library.installed"), .check) }
                    .buttonStyle(BrowserButtonStyle(fills: true)).disabled(model.isWorking).help(model.L("library.remove"))
            } else {
                Button { reveal(asset) } label: { BrowserLabel(model.L("library.reveal"), .folder) }
                    .buttonStyle(BrowserButtonStyle(fills: true))
            }
            if let page = workshopPage(asset) {
                Button { NSWorkspace.shared.open(page) } label: { BrowserIcon(.steam).frame(width: 20) }
                    .buttonStyle(BrowserButtonStyle()).fixedSize()
                    .accessibilityLabel(model.L("workshop.browser.openSteam")).help(model.L("workshop.browser.openSteam"))
            }
            BrowserMenu(items: menu(asset)) { BrowserIcon(.bars).frame(width: 20) }
                .buttonStyle(BrowserButtonStyle()).fixedSize()
                .accessibilityLabel(model.L("library.more")).help(model.L("library.more"))
        }
    }

    private func menu(_ asset: WallpaperAsset) -> [BrowserMenuItem] {
        var items: [BrowserMenuItem] = []
        if let page = workshopPage(asset) {
            items.append(BrowserMenuItem(title: model.L("library.copyURL"), symbol: .copy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(page.absoluteString, forType: .string)
            })
            items.append(BrowserMenuItem(title: model.L("library.reveal"), symbol: .folder) { reveal(asset) })
        }
        items.append(BrowserMenuItem(title: model.L("library.setStillWallpaper"), symbol: .image) { model.setStillWallpaper() })
        items.append(BrowserMenuItem(title: model.L("library.remove"), symbol: .trash, isDestructive: true, isEnabled: !model.isWorking) {
            model.requestRemoveSelectedLibraryAssets()
        })
        return items
    }
}

@MainActor
func reveal(_ asset: WallpaperAsset) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: asset.projectDirectory)]) }

func workshopPage(_ asset: WallpaperAsset) -> URL? {
    guard let id = asset.workshopId, UInt64(id) != nil else { return nil }
    return URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")
}

private struct WallpaperFactsView: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel
    let asset: WallpaperAsset
    @State private var facts = WallpaperFacts()

    private var pageID: String? { workshopPage(asset) == nil ? nil : asset.workshopId }

    var body: some View {
        InspectorFacts(
            model: model, kind: model.L("library.kind.\(asset.kind.rawValue)"), size: facts.sizeLabel, bytes: UInt64(max(facts.bytes, 0)),
            tags: facts.tags, isApproved: facts.isApproved, about: pageID.flatMap { workshop.about[$0] }, assetID: asset.id
        )
        .task(id: asset.id) {
            let asset = asset
            facts = await Task.detached { await WallpaperFacts.load(asset) }.value
        }
        .task(id: workshop.isAuthenticated) { if let pageID { workshop.loadAbout(pageID) } }
    }
}

func libraryThumbnailURL(for asset: WallpaperAsset) -> URL? {
    if let thumbnail = asset.thumbnail { return URL(filePath: thumbnail) }
    if asset.kind == .image || asset.kind == .video, let entrypoint = asset.entrypoint { return URL(filePath: entrypoint) }
    return nil
}

struct LibrarySupportBadge: View {
    @ObservedObject var model: AppViewModel
    let asset: WallpaperAsset
    let sceneVideoRenderRevision: Int

    var body: some View {
        let status = LibraryRowStatusResolver.status(for: asset)
        BrowserChip(
            text: model.L(statusKey(status)),
            symbol: status.isPositive ? .check : .warning,
            tint: status.isPositive ? BrowserPalette.text : BrowserPalette.warning
        )
    }

    private func statusKey(_ status: LibraryRowDisplayStatus) -> String {
        switch status {
        case .playable: "library.support.playable"
        case .needsFirstRender: "library.support.needsFirstRender"
        case .notPlayable(let support): "library.support.\(support.rawValue)"
        }
    }
}

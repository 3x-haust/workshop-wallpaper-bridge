import AppKit
import SwiftUI
import WorkshopWallpaperCore

struct LibraryTabView: View {
    @ObservedObject var model: AppViewModel
    /// Set when the window is too narrow for the inspector column.
    let showsDetails: Binding<Bool>?
    @AppStorage("browser.showsFilters") private var showsFilters = false
    @AppStorage("browser.library.sortReversed") private var sortAscending = false
    @AppStorage("browser.library.order") private var sortOrder: ScannedAssetSortOrder = .name
    @State private var query = ""
    @State private var filters = WorkshopSearchFilters.everything
    @State private var favoritesOnly = false
    @State private var hiddenSources: Set<LibraryFilter.Source> = []
    @State private var known: [WallpaperAsset.ID: LibraryFilter] = [:]

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            HStack(spacing: 11) {
                if showsFilters { filterColumn }
                grid
            }
        }
        .padding(.top, 7)
        .task(id: model.libraryAssets.map(\.id)) {
            for asset in model.libraryAssets where known[asset.id] == nil {
                let filter = await Task.detached { await LibraryFilter.load(asset) }.value
                guard !Task.isCancelled else { return }
                known[asset.id] = filter
            }
        }
    }

    private var isFiltering: Bool { filters != .everything || favoritesOnly || !hiddenSources.isEmpty }

    private func passes(_ asset: WallpaperAsset) -> Bool {
        guard isFiltering else { return true }
        guard !favoritesOnly || model.favorites.contains(asset.id), let known = known[asset.id] else { return false }
        return !hiddenSources.contains(known.source) && known.passes(filters)
    }

    private var visibleAssets: [WallpaperAsset] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return model.libraryAssets
            .filter { asset in
                passes(asset) && (needle.isEmpty || asset.title.localizedStandardContains(needle))
            }
            .sorted { lhs, rhs in
                if sortOrder == .dateAdded, lhs.dateAdded != rhs.dateAdded {
                    let isEarlier = (lhs.dateAdded ?? .distantPast) < (rhs.dateAdded ?? .distantPast)
                    return isEarlier == sortAscending
                }
                let comparison = lhs.title.localizedStandardCompare(rhs.title)
                if comparison == .orderedSame { return lhs.id < rhs.id }
                // Names read A to Z by default, dates newest first.
                return (comparison == .orderedAscending) == (sortOrder == .name ? !sortAscending : true)
            }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            BrowserSearchField(placeholder: model.L("workshop.search.title"), searchLabel: model.L("workshop.search.button"), text: $query)
                .frame(minWidth: 120, maxWidth: 260)
            BrowserFilterButton(model: model, isOpen: $showsFilters, isFiltering: isFiltering).fixedSize()
            Spacer(minLength: 0)
            if let showsDetails {
                Button { showsDetails.wrappedValue = true } label: { BrowserIcon(.panel) }
                    .buttonStyle(BrowserButtonStyle(height: 28))
                    .disabled(model.selectedLibraryAsset == nil)
                    .accessibilityLabel(model.L("library.details"))
                    .help(model.L("library.details"))
            }
            Button { sortAscending.toggle() } label: {
                BrowserIcon(.caretUp, size: 22)
                    .rotationEffect(.degrees(sortAscending ? 180 : 0))
                    .frame(width: 18, height: 28).padding(.top, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.L("library.sort.reverse")).help(model.L("library.sort.reverse"))
            BrowserDropdown(
                title: model.L("library.sort.title"), selection: $sortOrder,
                options: ScannedAssetSortOrder.allCases.map { ($0, model.L("library.sort.\($0.rawValue)")) }, height: 35
            )
            .frame(minWidth: 90, maxWidth: 220)
        }
    }

    private var filterColumn: some View {
        WallpaperFilterColumn(
            model: model, filters: filters, library: .init(favoritesOnly: $favoritesOnly, hiddenSources: $hiddenSources),
            onChange: { filters = $0.normalized() }
        ) {
            filters = .everything
            favoritesOnly = false
            hiddenSources = []
        }
    }

    private var grid: some View {
        let assets = visibleAssets
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 6)], spacing: 6) {
                ForEach(assets) { asset in
                    let isSelected = model.selectedLibraryAssetIds.contains(asset.id)
                    WallpaperTile(
                        title: asset.title,
                        url: libraryThumbnailURL(for: asset),
                        isSelected: isSelected,
                        isApproved: known[asset.id]?.isApproved == true,
                        badge: asset.supportStatus == .playable
                            ? nil : (.warning, model.L("library.support.\(asset.supportStatus.rawValue)")),
                        isChecked: model.playlist.contains(asset.id),
                        onCheck: { model.togglePlaylist(asset.id) },
                        action: { model.selectAndApplyLibraryAsset(asset.id) }
                    )
                    .draggable(asset.id)
                    .browserContextMenu { menu(for: asset) }
                }
            }
            .browserScroller()
        }
        .overlay {
            if model.libraryAssets.isEmpty {
                BrowserEmptyState(symbol: .images, title: model.L("library.empty.title"), message: model.L("library.empty.message"))
            } else if assets.isEmpty {
                BrowserEmptyState(symbol: .search, title: model.L("workshop.browser.noResults"), message: model.L("workshop.browser.trySearch"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func menu(for asset: WallpaperAsset) -> [BrowserMenuItem] {
        func choose() { model.selectLibraryAssets([asset.id]) }
        let isInPlaylist = model.playlist.contains(asset.id)
        var items = [BrowserMenuItem(title: model.L(isInPlaylist ? "library.playlist.takeOut" : "library.playlist.putIn"), symbol: isInPlaylist ? .minus : .plus) {
            model.togglePlaylist(asset.id)
        }]
        if let showsDetails {
            items.append(BrowserMenuItem(title: model.L("library.details"), symbol: .info) { choose(); showsDetails.wrappedValue = true })
        }
        let isFavorite = model.favorites.contains(asset.id)
        items.append(BrowserMenuItem(title: model.L("library.remove"), symbol: .close, isEnabled: !model.isWorking) { choose(); model.requestRemoveSelectedLibraryAssets() })
        items.append(BrowserMenuItem(title: model.L(isFavorite ? "library.favorite.remove" : "library.favorite.add"), symbol: .heart) {
            model.toggleFavorite(asset.id)
        })
        items.append(.separator)
        if let page = workshopPage(asset) {
            items.append(BrowserMenuItem(title: model.L("workshop.browser.openSteam"), symbol: .steam) { NSWorkspace.shared.open(page) })
            items.append(.separator)
        }
        if asset.supportStatus == .needsConversion {
            items.append(BrowserMenuItem(title: model.L("library.convert"), symbol: .film, isEnabled: !model.isWorking) { choose(); model.convertSelected() })
        }
        items.append(BrowserMenuItem(title: model.L("library.reveal"), symbol: .folder) { reveal(asset) })
        items.append(BrowserMenuItem(title: model.L("library.setStillWallpaper"), symbol: .image) { choose(); model.setStillWallpaper() })
        return items
    }
}

struct LibraryRemovalConfirmation: ViewModifier {
    @ObservedObject var model: AppViewModel
    var isActive = true

    func body(content: Content) -> some View {
        content.confirmationDialog(
            model.pendingLibraryRemoval.map { String(format: model.L("library.remove.confirm.title"), $0.title) }
                ?? model.L("library.remove.confirm.title.fallback"),
            isPresented: Binding(
                get: { isActive && model.pendingLibraryRemoval != nil },
                set: { if !$0 && isActive { model.cancelPendingLibraryRemoval() } }
            ),
            titleVisibility: .visible,
            presenting: model.pendingLibraryRemoval
        ) { _ in
            Button(model.L("library.remove.confirm.button"), role: .destructive) { model.removeSelectedLibraryAssets() }
            Button(model.L("common.cancel"), role: .cancel) { model.cancelPendingLibraryRemoval() }
        } message: { _ in
            Text(model.L("library.remove.confirm.message"))
        }
    }
}

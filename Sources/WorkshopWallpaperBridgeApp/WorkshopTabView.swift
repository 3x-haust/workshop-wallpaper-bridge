import AppKit
import SwiftUI
import WorkshopWallpaperCore

struct WorkshopTabView: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel
    @Binding var selectedItemID: String?
    @Binding var showsAccount: Bool
    /// Set when the window is too narrow for the inspector column.
    let showsDetails: Binding<Bool>?
    @AppStorage("browser.showsFilters") private var showsFilters = false

    private var mutationsDisabled: Bool { workshop.isBusy || model.isWorking }
    /// A newer search replaces a running one, so searching stays available meanwhile.
    private var searchDisabled: Bool {
        !workshop.isAuthenticated || model.isWorking || (workshop.isBusy && workshop.operation != "search")
    }

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            HStack(spacing: 11) {
                if showsFilters {
                    WallpaperFilterColumn(model: model, filters: workshop.filters, onChange: workshop.updateFilters) {
                        workshop.updateFilters(WorkshopSearchFilters())
                    }
                    .disabled(searchDisabled)
                }
                results
            }
            if !workshop.items.isEmpty { pagination }
        }
        .padding(.top, 9)
        .task(id: workshop.isAuthenticated && workshop.operation != "assets") {
            if workshop.isAuthenticated, workshop.items.isEmpty, !workshop.isBusy { workshop.search() }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 9) {
            BrowserSearchField(
                placeholder: model.L("workshop.search.title"), searchLabel: model.L("workshop.search.button"),
                text: $workshop.query
            ) { if !searchDisabled { workshop.search() } }
            .frame(minWidth: 120, maxWidth: 260)
            .disabled(!workshop.isAuthenticated)
            BrowserFilterButton(model: model, isOpen: $showsFilters, isFiltering: workshop.filters != WorkshopSearchFilters())
                .fixedSize()
            if let listing = workshop.listing {
                Button { workshop.show(nil) } label: { BrowserLabel(model.L(listing.titleKey), .close) }
                    .buttonStyle(BrowserButtonStyle(height: 34)).fixedSize()
            }
            if workshop.operation == "search" { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            BrowserDropdown(
                title: model.L("workshop.browser.sort"), selection: $workshop.sort,
                options: ["popular", "recent", "rated"].map { ($0, model.L("workshop.sort.\($0)")) }, height: 35
            )
            .frame(minWidth: 110, maxWidth: 220)
            .disabled(searchDisabled)
            .onChange(of: workshop.sort) { _, _ in workshop.search(page: 1) }
        }
    }

    @ViewBuilder
    private var results: some View {
        if !workshop.isAuthenticated, workshop.items.isEmpty {
            WorkshopWelcome(model: model, workshop: workshop, showsAccount: $showsAccount)
        } else if workshop.items.isEmpty {
            Group {
                if workshop.operation == "search" || workshop.operation == "assets" {
                    ProgressView()
                } else {
                    BrowserEmptyState(symbol: .search, title: model.L("workshop.browser.noResults"), message: model.L("workshop.browser.trySearch"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 6)], spacing: 6) {
                        ForEach(workshop.items) { item in
                            WallpaperTile(
                                title: item.title,
                                url: WorkshopInspector.remotePreview(item.previewURL),
                                isSelected: selectedItemID == item.id,
                                isApproved: item.tags?.contains("Approved") == true,
                                badge: isDownloaded(item.id) ? (.save, model.L("workshop.download.badge")) : nil
                            ) { open(item) }
                            .disabled(mutationsDisabled && workshop.operation != "search")
                        }
                    }
                    .browserScroller()
                    .id("searchResultsTop")
                }
                .opacity(workshop.operation == "search" ? 0.5 : 1)
                .onChange(of: workshop.page) { _, _ in proxy.scrollTo("searchResultsTop", anchor: .top) }
            }
        }
    }

    private func open(_ item: WorkshopItem) {
        guard !mutationsDisabled else { return }
        selectedItemID = item.id
        if isDownloaded(item.id) { workshop.selectDownload(item.id) } else { workshop.showDetails(item) }
        showsDetails?.wrappedValue = true
    }

    private func isDownloaded(_ id: String) -> Bool { workshop.downloads.contains { $0.id == id } }

    private var pagination: some View {
        HStack(spacing: 4) {
            pageButton(symbol: .previous, label: model.L("workshop.page.previous"), isEnabled: workshop.page > 1) {
                workshop.search(page: workshop.page - 1)
            }
            .padding(.trailing, 5)
            ForEach(workshop.pageNumbers, id: \.self) { numberButton($0) }
            if let last = workshop.pageCount, let shown = workshop.pageNumbers.last, last > shown {
                if last > shown + 1 {
                    Text("…").font(.browser(16)).frame(width: 33, height: 26)
                        .background(BrowserPalette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 2))
                        .accessibilityHidden(true)
                }
                numberButton(last)
            }
            pageButton(symbol: .next, label: model.L("workshop.page.next"), isEnabled: workshop.hasNextPage) {
                workshop.search(page: workshop.page + 1)
            }
            .padding(.leading, 5)
        }
        .foregroundStyle(BrowserPalette.accent)
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity).padding(.top, -3)
        .disabled(searchDisabled)
        .help(String(format: model.L("workshop.page.summary"), workshop.page, workshop.total))
    }

    private func numberButton(_ page: Int) -> some View {
        Button { if page != workshop.page { workshop.search(page: page) } } label: {
            Text(String(page))
                .font(.browser(16))
                .foregroundStyle(page == workshop.page ? .white : BrowserPalette.accent)
                .padding(.horizontal, 8).frame(minWidth: 25, minHeight: 26)
                .background(BrowserPalette.surface, in: RoundedRectangle(cornerRadius: 2))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(String(format: model.L("workshop.page.button"), page))
        .accessibilityAddTraits(page == workshop.page ? .isSelected : [])
    }

    private func pageButton(symbol: BrowserSymbol, label: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            BrowserIcon(symbol, size: 15)
                .frame(width: 34, height: 26)
                .background(BrowserPalette.surface, in: RoundedRectangle(cornerRadius: 2))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled).accessibilityLabel(label)
    }
}

struct WorkshopInspector: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel
    let selectedItemID: String?
    @Binding var showsAccount: Bool
    @State private var showsLargePreview = false

    private var mutationsDisabled: Bool { workshop.isBusy || model.isWorking }
    private var item: WorkshopItem? {
        if let detail = workshop.detail, selectedItemID == nil || detail.id == selectedItemID { return detail }
        return workshop.item(selectedItemID)
    }
    private var download: WorkshopDownload? {
        guard let download = workshop.selectedDownload, download.id == selectedItemID else { return nil }
        return download
    }

    private var previewURL: URL? {
        if let download {
            let asset = workshop.selectedAsset ?? model.libraryAssets.first { $0.id == download.id }
            if let asset, let url = libraryThumbnailURL(for: asset) { return url }
        }
        return Self.remotePreview(item?.previewURL)
    }

    var body: some View {
        if let title = download?.title ?? item?.title {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    BrowserInspectorHero(title: title, url: previewURL, expandLabel: model.L("workshop.browser.expandPreview"),
                                         hasAuthor: item.flatMap { workshop.about[$0.id]?.creatorName } != nil) {
                        showsLargePreview = true
                    }
                    if let item { facts(item) }
                    if download != nil { downloadStatus }
                    actions
                }
                .browserScroller()
            }
            .sheet(isPresented: $showsLargePreview) {
                BrowserLargePreview(model: model, title: title, url: previewURL)
            }
        } else {
            BrowserEmptyState(symbol: .image, title: model.L("workshop.browser.selectTitle"), message: "")
        }
    }

    private func facts(_ item: WorkshopItem) -> some View {
        let tags = item.tags ?? []
        let sizes = tags.filter(WorkshopSearchFilters.Category.resolution.tags.contains)
        let genres = tags.filter(WorkshopSearchFilters.Category.genre.tags.contains)
        let ages = tags.filter(WorkshopSearchFilters.Category.ageRating.tags.contains)
        // The kind, the size and the approval stand in the line above; "Wallpaper" is on every item.
        let stated = Set(sizes + genres + ages + ["Approved", "Wallpaper"] + WorkshopSearchFilters.Category.type.tags)
        let asset = model.libraryAssets.first { $0.id == item.id }
        return InspectorFacts(
            model: model, kind: item.kind.map { model.L("workshop.kind.\($0)") },
            size: sizes.first.map { model.L(WorkshopSearchFilters.localizationKey(for: $0)) }, bytes: item.size,
            tags: genres + tags.filter { !stated.contains($0) } + ages, isApproved: tags.contains("Approved"),
            about: workshop.about[item.id], assetID: asset?.id
        )
    }

    @ViewBuilder
    private var downloadStatus: some View {
        if let asset = workshop.selectedAsset, asset.supportStatus != .playable {
            BrowserChip(text: model.L("workshop.support.\(asset.supportStatus.rawValue)"), symbol: .warning, tint: BrowserPalette.warning)
            if let reason = model.unplayableReason(for: asset) {
                Text(reason).font(.browser(14)).foregroundStyle(BrowserPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if asset.supportStatus == .needsConversion {
                Text(model.L("workshop.convert.help")).font(.browser(14)).foregroundStyle(BrowserPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            if let download {
                Button { workshop.selectDownload(download.id) } label: {
                    BrowserLabel(model.L("workshop.browser.apply"), .play)
                }
                .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                .disabled(mutationsDisabled || workshop.libraryAsset?.supportStatus != .playable)
            } else if let item {
                let isDownloaded = workshop.downloads.contains { $0.id == item.id }
                if workshop.isAuthenticated || isDownloaded {
                    Button { workshop.download(item) } label: {
                        BrowserLabel(
                            model.L(isDownloaded ? "workshop.browser.apply" : "workshop.browser.downloadAndApply"),
                            isDownloaded ? .play : .download
                        )
                    }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                    .disabled(mutationsDisabled)
                } else {
                    Button(model.L("workshop.browser.connect")) { showsAccount = true }
                        .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                }
            }
            if let item {
                linkButton(.steam, label: model.L("workshop.browser.openSteam"),
                           to: Self.page(item.id))
                BrowserMenu(items: menu(item)) { BrowserIcon(.bars).frame(width: 20) }
                    .buttonStyle(BrowserButtonStyle()).fixedSize()
                    .accessibilityLabel(model.L("library.more")).help(model.L("library.more"))
            }
        }
    }

    private static func page(_ id: String) -> String { "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)" }

    private func menu(_ item: WorkshopItem) -> [BrowserMenuItem] {
        var items = [BrowserMenuItem(title: model.L("library.copyURL"), symbol: .copy) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Self.page(item.id), forType: .string)
        }]
        if let creator = item.creatorID.flatMap(UInt64.init), creator > 0,
           let url = URL(string: "https://steamcommunity.com/profiles/\(creator)/myworkshopfiles/?appid=431960") {
            items.append(BrowserMenuItem(title: model.L("workshop.browser.creatorItems"), symbol: .user) { NSWorkspace.shared.open(url) })
        }
        return items
    }

    @ViewBuilder
    private func linkButton(_ symbol: BrowserSymbol, label: String, to address: String) -> some View {
        if let url = URL(string: address) {
            Button { NSWorkspace.shared.open(url) } label: { BrowserIcon(symbol).frame(width: 20) }
                .buttonStyle(BrowserButtonStyle()).fixedSize()
                .accessibilityLabel(label).help(label)
        }
    }

    static func remotePreview(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func byteCount(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes < 1 { return "\(max(bytes / 1024, 1)) KB" }
        return megabytes < 1024 ? "\(Int(megabytes.rounded())) MB" : String(format: "%.2f GB", megabytes / 1024)
    }
}

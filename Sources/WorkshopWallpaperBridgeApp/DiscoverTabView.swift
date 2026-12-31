import SwiftUI

/// Ready-made Workshop rows. "More" continues in the Workshop tab.
struct DiscoverTabView: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel
    @Binding var selectedItemID: String?
    @Binding var showsAccount: Bool
    /// Set when the window is too narrow for the inspector column.
    let showsDetails: Binding<Bool>?
    let onShowWorkshop: () -> Void

    var body: some View {
        if workshop.isAuthenticated || !workshop.rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    BrowserMenu(items: ownLists) {
                        HStack(spacing: 9) {
                            BrowserIcon(.question, size: 14).frame(width: 26, height: 26)
                                .background(BrowserPalette.background, in: RoundedRectangle(cornerRadius: 3))
                            Text(model.L("discover.own")).font(.browser(25.2))
                            BrowserIcon(.caretDown, size: 25)
                        }
                    }
                    .help(model.L("discover.own.help"))
                    Button(action: onShowWorkshop) {
                        HStack(spacing: 7) {
                            BrowserIcon(.search, size: 24.5)
                            Text(model.L("workshop.search.button")).font(.browser(25.2))
                        }
                    }
                }
                .buttonStyle(BrowserButtonStyle(height: 35)).fixedSize()
                .padding(.leading, 43).padding(.top, 15).padding(.bottom, 7)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 38) {
                        ForEach(WorkshopRow.rows()) { row in
                            DiscoverRow(model: model, row: row, content: workshop.rows[row.id], selectedItemID: selectedItemID,
                                        downloads: Set(workshop.downloads.map(\.id)), onOpen: open) {
                                workshop.showAll(row)
                                onShowWorkshop()
                            }
                            .onAppear { workshop.load(row) }
                        }
                    }
                    .browserScroller()
                    .padding(.leading, 45).padding(.bottom, 20)
                }
            }
            .disabled(model.isWorking)
        } else {
            WorkshopWelcome(model: model, workshop: workshop, showsAccount: $showsAccount)
        }
    }

    private var ownLists: [BrowserMenuItem] {
        func item(_ listing: WorkshopListing) -> BrowserMenuItem {
            BrowserMenuItem(title: model.L(listing.titleKey)) {
                workshop.show(listing)
                onShowWorkshop()
            }
        }
        return [item(.followed), item(.favorites), item(.likes), item(.own), .separator, item(.friendFavorites), item(.friendItems)]
    }

    private func open(_ item: WorkshopItem) {
        guard !workshop.isBusy, !model.isWorking else { return }
        selectedItemID = item.id
        if workshop.downloads.contains(where: { $0.id == item.id }) { workshop.selectDownload(item.id) } else { workshop.showDetails(item) }
        showsDetails?.wrappedValue = true
    }
}

private struct DiscoverRow: View {
    @ObservedObject var model: AppViewModel
    let row: WorkshopRow
    let content: WorkshopRow.Content?
    let selectedItemID: String?
    let downloads: Set<String>
    let onOpen: (WorkshopItem) -> Void
    let onShowAll: () -> Void
    @State private var firstVisible = 0

    @State private var width: CGFloat = 0

    private let spacing: CGFloat = 6, arrow: CGFloat = 41, tile: CGFloat = 168
    private var visible: Int { max(Int((width - arrow + spacing) / (tile + spacing)), 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.browser(21)).frame(height: 30).padding(.bottom, 12)
            HStack(spacing: 0) {
                strip.frame(width: CGFloat(visible) * (tile + spacing) - spacing, alignment: .leading).clipped()
                if case .items(let items) = content, items.count > visible {
                    let isLast = firstVisible + visible >= items.count
                    Button { firstVisible = isLast ? 0 : min(firstVisible + visible, items.count - visible) } label: {
                        BrowserIcon(isLast ? .previous : .next, size: 27)
                            .foregroundStyle(BrowserPalette.dimmed)
                            .offset(x: 7).frame(width: arrow, height: tile).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.L(isLast ? "discover.first" : "discover.next"))
                }
                Spacer(minLength: 0)
            }
            .frame(height: tile)
            Button(action: onShowAll) { Text(model.L("discover.more")).font(.browser(17.5)) }
                .buttonStyle(BrowserButtonStyle(height: 35)).padding(.top, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var strip: some View {
        switch content {
        case .items(let items) where !items.isEmpty:
            HStack(spacing: spacing) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    WallpaperTile(
                        title: item.title, url: isNear(index) ? WorkshopInspector.remotePreview(item.previewURL) : nil, isSelected: selectedItemID == item.id,
                        isApproved: item.tags?.contains("Approved") == true,
                        badge: downloads.contains(item.id) ? (.save, model.L("workshop.download.badge")) : nil
                    ) { onOpen(item) }
                    .frame(width: tile, height: tile)
                }
            }
            .offset(x: -CGFloat(firstVisible) * (tile + spacing))
            .animation(.easeOut(duration: 0.25), value: firstVisible)
        case .items:
            Text(model.L("workshop.browser.noResults")).foregroundStyle(BrowserPalette.secondary)
        case .failed:
            Text(model.L("workshop.error.request")).foregroundStyle(BrowserPalette.secondary)
        case nil:
            HStack(spacing: spacing) {
                ForEach(0..<8, id: \.self) { _ in BrowserPalette.surface.opacity(0.35).frame(width: tile, height: tile) }
            }
            .accessibilityHidden(true)
        }
    }

    /// Pictures load for the shown page and the next one.
    private func isNear(_ index: Int) -> Bool { index >= firstVisible - visible && index < firstVisible + visible * 2 }

    private var title: AttributedString {
        let text = switch row.title {
        case .key(let key): model.L(key)
        case .tag(let tag): String(format: model.L("discover.tag"), model.L(WorkshopSearchFilters.localizationKey(for: tag)))
        }
        guard var title = try? AttributedString(markdown: text) else { return AttributedString(text) }
        for run in title.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            title[run.range].font = .browserBold(21)
        }
        return title
    }
}

/// Stands in for Workshop pages without a connection.
struct WorkshopWelcome: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var workshop: WorkshopViewModel
    @Binding var showsAccount: Bool

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            if workshop.isRateLimited {
                BrowserEmptyState(symbol: .steam, title: model.L("workshop.rateLimited.title"), message: model.L(WorkshopViewModel.rateLimitedKey))
                    .fixedSize(horizontal: false, vertical: true)
            } else if workshop.operation == "login" || workshop.isReconnecting {
                ProgressView()
            } else {
                BrowserEmptyState(symbol: .steam, title: model.L("workshop.browser.welcome"), message: model.L("workshop.browser.signInDescription"))
                    .fixedSize(horizontal: false, vertical: true)
                Button(model.L("workshop.browser.connect")) { showsAccount = true }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, height: 30))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

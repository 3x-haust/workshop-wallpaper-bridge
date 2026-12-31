import AppKit
import SwiftUI

/// The column of tags beside the wallpapers, the same for the library and the Workshop.
struct WallpaperFilterColumn: View {
    /// What only the library can tell apart.
    struct LibraryOptions {
        @Binding var favoritesOnly: Bool
        @Binding var hiddenSources: Set<LibraryFilter.Source>
    }

    @ObservedObject var model: AppViewModel
    let filters: WorkshopSearchFilters
    var library: LibraryOptions?
    let onChange: (WorkshopSearchFilters) -> Void
    let onReset: () -> Void

    private typealias Filters = WorkshopSearchFilters
    private let featured = ["Approved", "Audio responsive", "Customizable"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: onReset) { BrowserLabel(model.L("library.filter.reset"), .reset) }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                if library == nil {
                    Button { model.dialog = .workshopFilters } label: { BrowserLabel(model.L("workshop.filter.settings"), .gear) }
                        .buttonStyle(BrowserButtonStyle(fills: true)).padding(.top, 5)
                }
                showOnly.padding(.top, 14)
                Color.clear.frame(height: 12)
                BrowserFilterGroup(title: model.L(Filters.Category.type.localizationKey), activeLabel: activeLabel(.type)) {
                    ForEach(["Scene", "Video", "Web"], id: \.self) { row($0, in: .type) }
                }
                BrowserFilterGroup(title: model.L(Filters.Category.ageRating.localizationKey), activeLabel: activeLabel(.ageRating)) {
                    ForEach(Filters.Category.ageRating.tags, id: \.self) { row($0, in: .ageRating) }
                    if library == nil {
                        Button { NSWorkspace.shared.open(URL(string: "https://store.steampowered.com/account/preferences/")!) } label: {
                            BrowserLabel(model.L("workshop.filter.steamContent"), .steam)
                        }
                        .buttonStyle(BrowserButtonStyle(fills: true, height: 24))
                        .padding(.leading, -15).padding(.top, 11).padding(.bottom, 2)
                    }
                }
                BrowserFilterGroup(title: model.L(Filters.Category.resolution.localizationKey), activeLabel: activeLabel(.resolution)) {
                    resolutions
                }
                if let library {
                    BrowserFilterGroup(title: model.L("library.filter.source"), activeLabel: library.hiddenSources.isEmpty ? nil : active, isExpanded: true) {
                        ForEach(LibraryFilter.Source.allCases, id: \.self) { source in
                            check(model.L("library.filter.source.\(source.rawValue)"), isOn: Binding {
                                !library.hiddenSources.contains(source)
                            } set: { isOn in
                                if isOn { library.hiddenSources.remove(source) } else { library.hiddenSources.insert(source) }
                            })
                        }
                    }
                }
                BrowserFilterGroup(title: model.L(Filters.Category.genre.localizationKey), activeLabel: activeLabel(.genre), isExpanded: true) {
                    allOrNone(Filters.Category.genre.tags, in: .genre)
                    ForEach(Filters.Category.genre.tags, id: \.self) { row($0, in: .genre) }
                }
            }
            .font(.browser(14))
            .browserScroller()
            .frame(width: 199, alignment: .leading)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(BrowserCheckboxStyle(size: 14))
        .padding(.trailing, 3)
        .frame(width: 220)
        .overlay(alignment: .trailing) { Rectangle().fill(BrowserPalette.accent).frame(width: 1) }
    }

    private var active: String { model.L("library.filter.active") }

    private func activeLabel(_ category: Filters.Category) -> String? {
        filters.isChanged(category, from: library == nil ? Filters() : .everything) ? active : nil
    }

    /// A box whose heading stands in its upper edge.
    private var showOnly: some View {
        VStack(alignment: .leading, spacing: 0) {
            feature("Approved", .trophy, BrowserPalette.approved)
            if let library {
                check(model.L("library.filter.favorites"), symbol: .heart, tint: BrowserPalette.favorite, isOn: library.$favoritesOnly)
            }
            feature("Audio responsive")
            feature("Customizable")
        }
        .padding(.leading, 16).padding(.top, 14).padding(.bottom, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { Rectangle().strokeBorder(BrowserPalette.border) }
        .overlay(alignment: .topLeading) {
            Text(model.L("workshop.filter.showOnly"))
                .padding(.horizontal, 5).background(BrowserPalette.background)
                .fixedSize().frame(height: 1).offset(x: 6)
        }
        .padding(.top, 12)
    }

    private func feature(_ tag: String, _ symbol: BrowserSymbol? = nil, _ tint: Color = .clear) -> some View {
        check(name(tag), symbol: symbol, tint: tint, isOn: Binding {
            filters.selection(for: tag) == .include
        } set: { isOn in change { $0.setSelection(isOn ? .include : .neutral, for: tag) } })
    }

    @ViewBuilder
    private var resolutions: some View {
        if library == nil {
            Button { model.dialog = .workshopResolutions } label: { BrowserLabel(model.L("workshop.filter.resolutionSettings"), .gear) }
                .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 189).padding(.top, 5).padding(.bottom, 9)
        }
        ForEach(Filters.resolutionSections, id: \.key) { section in
            if let key = section.key {
                Text(model.L(key)).font(.browserBold(14)).frame(height: 20)
                allOrNone(section.tags, in: .resolution)
            }
            ForEach(section.tags, id: \.self) { row($0, in: .resolution) }
            if section.key != nil {
                Rectangle().fill(BrowserPalette.accent).frame(width: 194, height: 1).padding(.top, 7).padding(.bottom, section.key == Filters.resolutionSections.dropLast().last?.key ? 4 : 9)
            }
        }
    }

    private func allOrNone(_ tags: [String], in category: Filters.Category) -> some View {
        HStack(spacing: 14) {
            Button(model.L("workshop.filter.all")) { change { $0.setShown(true, tags: tags, in: category) } }
            Button(model.L("workshop.filter.none")) { change { $0.setShown(false, tags: tags, in: category) } }
        }
        .buttonStyle(.plain).foregroundStyle(BrowserPalette.accent).frame(height: 20)
    }

    private func row(_ tag: String, in category: Filters.Category) -> some View {
        check(name(tag), isOn: Binding { filters.isShown(tag, in: category) } set: { isOn in
            change { $0.setShown(isOn, tag: tag, in: category) }
        })
    }

    private func check(_ title: String, symbol: BrowserSymbol? = nil, tint: Color = .clear, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 3) {
                if let symbol { BrowserIcon(symbol).foregroundStyle(tint).frame(width: 16).padding(.leading, -2) }
                Text(title).lineLimit(1)
            }
        }
        .frame(height: 21)
    }

    private func name(_ tag: String) -> String { model.L(Filters.localizationKey(for: tag)) }

    private func change(_ edit: (inout Filters) -> Void) {
        var edited = filters
        edit(&edited)
        onChange(edited)
    }
}

/// Whether anime wallpapers may appear.
struct WorkshopFilterDialog: View {
    @ObservedObject var model: AppViewModel
    let onClose: () -> Void
    @State private var showsAnime = true

    var body: some View {
        BrowserPanel(title: model.L("workshop.filter.settings.title"), footerSpacing: 25, onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 20) {
                    BrowserParagraph(model.L("workshop.filter.settings.tags"))
                    BrowserParagraph(model.L("workshop.filter.settings.approved"))
                    BrowserParagraph(model.L("workshop.filter.settings.sorting"))
                    Rectangle().fill(BrowserPalette.accent).frame(height: 1)
                    BrowserParagraph(model.L("workshop.filter.settings.anime"))
                }
                BrowserBigChoice(selection: $showsAnime, options: [
                    (true, model.L("workshop.filter.settings.anime.show")), (false, model.L("workshop.filter.settings.anime.hide"))
                ])
                BrowserParagraph(model.L("workshop.filter.settings.later"))
            }
        } buttons: {
            Spacer()
            BrowserPanelButtons(model: model, onOK: {
                if let workshop = model.activeWorkshop {
                    var filters = workshop.filters
                    filters.setShown(showsAnime, tag: "Anime", in: .genre)
                    if filters != workshop.filters { workshop.updateFilters(filters) }
                }
                onClose()
            }, onCancel: onClose)
        }
        .onAppear { showsAnime = model.activeWorkshop?.filters.isShown("Anime", in: .genre) ?? true }
    }
}

/// Keeps to the resolutions that suit the connected displays.
struct WorkshopResolutionDialog: View {
    @ObservedObject var model: AppViewModel
    let onClose: () -> Void
    @State private var isRecommended = false
    @State private var showsUnknown = true

    var body: some View {
        BrowserPanel(title: model.L("workshop.filter.resolutionSettings"), footerSpacing: 25, onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 20) {
                    BrowserParagraph(model.L("workshop.filter.resolution.recommended.help"))
                    BrowserParagraph(model.L("workshop.filter.resolution.all.help"))
                }
                BrowserBigChoice(selection: $isRecommended, options: [
                    (true, model.L("workshop.filter.resolution.recommended")), (false, model.L("workshop.filter.resolution.all"))
                ])
                Toggle(model.L("workshop.filter.resolution.unknown"), isOn: $showsUnknown)
                    .toggleStyle(BrowserCheckboxStyle(size: 20)).frame(maxWidth: .infinity).padding(.top, 20)
                BrowserParagraph(model.L("workshop.filter.resolution.unknown.help")).transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.2, d: 1, tx: 2, ty: 0))
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 5)
            }
        } buttons: {
            Spacer()
            BrowserPanelButtons(model: model, onOK: {
                if let workshop = model.activeWorkshop {
                    var filters = workshop.filters
                    let all = WorkshopSearchFilters.Category.resolution.tags
                    let shown = isRecommended ? WorkshopSearchFilters.resolutions(for: model.connectedDisplays.map(\.frame.size)) : Set(all)
                    filters.setAllShown(false, in: .resolution)
                    filters.setShown(true, tags: all.filter { shown.contains($0) && $0 != "Other resolution" }, in: .resolution)
                    filters.setShown(showsUnknown, tag: "Other resolution", in: .resolution)
                    if filters != workshop.filters { workshop.updateFilters(filters) }
                }
                onClose()
            }, onCancel: onClose)
        }
        .onAppear {
            guard let filters = model.activeWorkshop?.filters else { return }
            showsUnknown = filters.isShown("Other resolution", in: .resolution)
            isRecommended = !WorkshopSearchFilters.Category.resolution.tags.allSatisfy { $0 == "Other resolution" || filters.isShown($0, in: .resolution) }
        }
    }
}

/// Lines 20 apart, with `**words**` that stand out.
private struct BrowserParagraph: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(emphasized: text).lineSpacing(3.4).padding(.vertical, 2).fixedSize(horizontal: false, vertical: true)
    }
}

/// Two large buttons, the chosen one orange.
private struct BrowserBigChoice: View {
    @Binding var selection: Bool
    let options: [(value: Bool, title: String)]

    var body: some View {
        HStack(spacing: 20) {
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Text(option.title).font(.browser(17.5)).foregroundStyle(.white)
                        .frame(width: 170, height: 46)
                        .background(selection == option.value ? BrowserPalette.choice : BrowserPalette.surface, in: RoundedRectangle(cornerRadius: 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }
}

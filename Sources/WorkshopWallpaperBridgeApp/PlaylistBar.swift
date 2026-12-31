import SwiftUI
import WorkshopWallpaperCore

struct PlaylistBar: View {
    @ObservedObject var model: AppViewModel

    private var playlist: DisplayPlaylist { model.currentPlaylist }
    private var count: Int { playlist.items.count + (playlist.options.timing == .dayAndNight ? playlist.nightItems.count : 0) }
    private var selected: [WallpaperAsset.ID] { model.selectedLibraryAssets.map(\.id) }
    private var isInPlaylist: Bool { !selected.isEmpty && selected.allSatisfy(model.playlist.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                controls
                controls.environment(\.showsLabelTitles, false)
            }
            if !playlist.isEmpty {
                switch playlist.options.timing {
                case .dayAndNight:
                    group(.sun, "library.playlist.day", playlist.items, isNight: false)
                    group(.moon, "library.playlist.night", playlist.nightItems, isNight: true)
                case .timeOfDay: PlaylistDay(model: model, items: playlist.items)
                case .weekday: PlaylistWeek(model: model, items: playlist.items)
                default: PlaylistTiles(model: model, items: playlist.items, isNight: false)
                }
            }
        }
        .padding(.top, 10).padding(.bottom, 19)
    }

    private var controls: some View {
        HStack(spacing: 3) {
            Text(model.L("library.playlist") + (count > 0 ? " (\(count))" : "")).font(.browserHeading(24)).fixedSize()
                .padding(.trailing, 10)
            Button { model.dialog = .openPlaylist } label: { BrowserLabel(model.L("library.presets.load"), .folder) }
                .buttonStyle(BrowserButtonStyle()).fixedSize()
            Button { model.dialog = .savePlaylist } label: { BrowserLabel(model.L("library.presets.save"), .save) }
                .buttonStyle(BrowserButtonStyle()).fixedSize().disabled(count < 2)
            Button { model.dialog = .playlistOptions } label: { BrowserLabel(model.L("library.playlist.options"), .gears) }
                .buttonStyle(BrowserButtonStyle()).fixedSize().disabled(count == 0)
            Button {
                model.setPlaylist(isInPlaylist
                    ? model.playlist.filter { !selected.contains($0) } : model.playlist + selected.filter { !model.playlist.contains($0) })
            } label: {
                BrowserLabel(model.L(isInPlaylist ? "library.playlist.remove" : "library.playlist.add"), isInPlaylist ? .minus : .plus)
            }
            .buttonStyle(BrowserButtonStyle(kind: .primary)).fixedSize().disabled(selected.isEmpty)
            Spacer(minLength: 6)
            if !playlist.isEmpty, playlist.options.timing != .dayAndNight {
                Button { model.setPlaylist([]) } label: {
                    BrowserLabel(model.L("library.playlist.clear"), .trash)
                }
                .buttonStyle(BrowserButtonStyle(kind: .destructive)).fixedSize()
            }
        }
        .frame(height: 26)
    }

    /// The day's or the night's wallpapers. The one touched last receives what is added.
    private func group(_ symbol: BrowserSymbol, _ label: String, _ items: [WallpaperAsset.ID], isNight: Bool) -> some View {
        let isEdited = model.isEditingNight == isNight
        return HStack(spacing: 8) {
            BrowserLabel(model.L(label), symbol).font(.browser(14))
                .frame(width: 58, alignment: .leading)
            Group {
                if items.isEmpty {
                    Text(model.L("library.playlist.drop")).font(.browser(14))
                        .foregroundStyle(BrowserPalette.secondary).frame(maxWidth: .infinity)
                } else {
                    PlaylistTiles(model: model, items: items, isNight: isNight)
                }
            }
            .frame(height: 56).padding(.horizontal, 4)
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(isEdited ? BrowserPalette.accent : BrowserPalette.border) }
            .contentShape(Rectangle())
            .onTapGesture { model.editsNightPlaylist = isNight }
            .dropDestination(for: String.self) { ids, _ in model.movePlaylistItem(ids.first, before: nil, isNight: isNight) }
            Button { model.editPlaylist { if isNight { $0.nightItems = [] } else { $0.items = [] } } } label: { BrowserIcon(.trash) }
                .buttonStyle(BrowserButtonStyle(kind: .destructive)).fixedSize().disabled(items.isEmpty)
                .accessibilityLabel("\(model.L("library.playlist.clear")): \(model.L(label))")
        }
    }
}

extension AppViewModel {
    /// Puts a wallpaper of the library or the playlist where it was dropped.
    @discardableResult
    func movePlaylistItem(_ id: String?, before target: String?, isNight: Bool) -> Bool {
        guard let id, id != target, libraryAssets.contains(where: { $0.id == id }) else { return false }
        editsNightPlaylist = isNight
        editPlaylist { playlist in
            var items = isNight ? playlist.nightItems : playlist.items
            // Dragged to the right it ends up behind the one it was dropped on, to the left before it.
            let place = target.flatMap(items.firstIndex)
            items.removeAll { $0 == id }
            items.insert(id, at: min(place ?? items.count, items.count))
            if isNight { playlist.nightItems = items } else { playlist.items = items }
        }
        return true
    }
}

private struct PlaylistTile: View {
    @ObservedObject var model: AppViewModel
    let id: WallpaperAsset.ID
    var isNight = false
    var size: CGFloat = 48
    var showsSelection = true

    var body: some View {
        let asset = model.libraryAssets.first { $0.id == id }
        Button {
            model.editsNightPlaylist = isNight
            model.selectAndApplyLibraryAsset(id)
        } label: {
            BrowserThumbnail(url: asset.flatMap(libraryThumbnailURL)).frame(width: size, height: size).clipped()
                .overlay {
                    if showsSelection, model.selectedLibraryAssetIds.contains(id) { Rectangle().strokeBorder(BrowserPalette.accent, lineWidth: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(asset?.title ?? id).help(asset?.title ?? "")
        .draggable(id)
        .dropDestination(for: String.self) { ids, _ in model.movePlaylistItem(ids.first, before: id, isNight: isNight) }
        .browserContextMenu {
            [BrowserMenuItem(title: model.L("library.playlist.takeOut"), symbol: .minus) {
                model.editPlaylist { if isNight { $0.nightItems.removeAll { $0 == id } } else { $0.items.removeAll { $0 == id } } }
            }]
        }
    }
}

private struct PlaylistTiles: View {
    @ObservedObject var model: AppViewModel
    let items: [WallpaperAsset.ID]
    let isNight: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) { ForEach(items, id: \.self) { PlaylistTile(model: model, id: $0, isNight: isNight) } }
        }
        .frame(height: 48)
    }
}

/// The wallpapers side by side, each as wide as its share of the day or the week.
private struct PlaylistShares: View {
    @ObservedObject var model: AppViewModel
    let items: [WallpaperAsset.ID]
    let length: Int
    var label: ((Range<Int>) -> String)?

    var body: some View {
        GeometryReader { geometry in
            let starts = DisplayPlaylist.starts(items.count, sharing: length) + [length]
            ForEach(Array(items.enumerated()), id: \.element) { index, id in
                let share = starts[index]..<starts[index + 1], unit = geometry.size.width / CGFloat(length)
                HStack(spacing: 6) {
                    PlaylistTile(model: model, id: id, size: 40, showsSelection: false)
                    if let label { Text(label(share)).font(.browser(12.6)).lineLimit(2) }
                    Spacer(minLength: 0)
                }
                .frame(width: max(0, unit * CGFloat(share.count)), height: 44, alignment: .leading)
                .clipped()
                .overlay { Rectangle().strokeBorder(model.selectedLibraryAssetIds.contains(id) ? BrowserPalette.accent : BrowserPalette.border) }
                .contentShape(Rectangle())
                .onTapGesture { model.selectAndApplyLibraryAsset(id) }
                .offset(x: unit * CGFloat(share.lowerBound))
            }
        }
        .frame(height: 44)
    }
}

private struct PlaylistDay: View {
    @ObservedObject var model: AppViewModel
    let items: [WallpaperAsset.ID]
    private let hours = ["12:00 AM", "06:00 AM", "12:00 PM", "06:00 PM", "11:59 PM"]

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                ForEach(hours, id: \.self) { hour in
                    if hour != hours.first { Spacer(minLength: 0) }
                    Text(hour).font(.browser(12.6)).fixedSize()
                }
            }
            TimelineView(.everyMinute) { context in
                let time = Calendar.current.dateComponents([.hour, .minute], from: context.date)
                let hour = time.hour ?? 0, minute = time.minute ?? 0
                let place = Double(hour * 60 + minute) / 1440
                GeometryReader { geometry in
                    Rectangle().fill(BrowserPalette.accent).frame(height: 2).frame(maxHeight: .infinity)
                    Circle().fill(BrowserPalette.accent).frame(width: 7, height: 7).offset(x: geometry.size.width * place - 3.5)
                }
            }
            .frame(height: 7).accessibilityHidden(true)
            PlaylistShares(model: model, items: items, length: 1440)
        }
    }
}

private struct PlaylistWeek: View {
    @ObservedObject var model: AppViewModel
    let items: [WallpaperAsset.ID]

    var body: some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: model.L("library.properties.language"))
        let days = calendar.standaloneWeekdaySymbols
        return PlaylistShares(model: model, items: Array(items.prefix(7)), length: 7) { share in
            share.count > 1 ? "\(days[share.lowerBound]) - \(days[share.upperBound - 1])" : days[min(share.lowerBound, 6)]
        }
    }
}

// MARK: - Settings

struct PlaylistSettingsDialog: View {
    @ObservedObject var model: AppViewModel
    let onClose: () -> Void

    private var options: PlaylistOptions { model.currentPlaylist.options }

    private func binding<Value>(_ path: WritableKeyPath<PlaylistOptions, Value>) -> Binding<Value> {
        Binding(get: { options[keyPath: path] }, set: { value in model.editPlaylist { $0.options[keyPath: path] = value } })
    }

    var body: some View {
        BrowserPanel(title: model.L("library.playlist.settings"), onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) { rows }.padding(.horizontal, 15).padding(.bottom, 13)
        } buttons: {
            Spacer()
            Button(model.L("common.ok"), action: onClose)
                .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private var rows: some View {
        choice("timing", \.timing, PlaylistOptions.Timing.allCases)
        if options.timing == .dayAndNight {
            choice("daylight", \.daylight, PlaylistOptions.Daylight.allCases)
            if options.daylight == .hours {
                timeHeader
                row("sunrise") { TimeFields(model: model, minutes: binding(\.sunrise), hours: 23) }
                row("sunset") { TimeFields(model: model, minutes: binding(\.sunset), hours: 23) }
            }
            choice("groupTiming", \.groupTiming, PlaylistOptions.groupTimings, values: "timing")
        }
        if options.usesTimer {
            timeHeader
            row(nil) { TimeFields(model: model, minutes: binding(\.minutes), hours: 999, isDuration: true) }.padding(.bottom, 10)
        }
        if options.isSequence {
            row("order", isChoice: true) {
                BrowserDropdown(title: model.L("library.playlist.order"), selection: binding(\.isShuffled), options: [
                    (true, model.L("library.playlist.order.random")), (false, model.L("library.playlist.order.sorted"))
                ])
            }
        }
        choice("transition", \.transition, WallpaperTransition.allCases)
        row("transitionTime") {
            HStack(spacing: 10) {
                BrowserSlider(label: model.L("library.playlist.transitionTime"), value: Binding(
                    get: { options.transitionMilliseconds },
                    set: { value in model.editPlaylist { $0.options.transitionMilliseconds = (value / 100).rounded() * 100 } }
                ), range: 0...3000)
                Text(verbatim: "\(Int(options.transitionMilliseconds)) ms").monospacedDigit().frame(width: 74, alignment: .trailing).padding(.trailing, 11)
            }
            .frame(height: 22)
        }
        if options.timing == .timer || options.timing == .dayAndNight {
            check("afterVideo", \.changesWhenVideoEnds)
            check("whilePaused", \.changesWhilePaused)
            check("startsWithFirst", \.startsWithFirst)
            if options.timing == .timer { check("firstOnlyAtLaunch", \.playsFirstOnlyAtLaunch, indent: 47).disabled(!options.startsWithFirst) }
        }
    }

    private var timeHeader: some View {
        row(nil) {
            HStack(spacing: 30) {
                ForEach(["hours", "minutes"], id: \.self) { Text(model.L("library.playlist.\($0)")).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(height: 20)
        }
    }

    private func row<Control: View>(_ key: String?, indent: CGFloat = 0, isChoice: Bool = false, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(key.map { model.L("library.playlist.\($0)") } ?? "").font(.browserBold(14)).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, indent).offset(y: isChoice ? -4 : 0).foregroundStyle(indent > 0 && !options.startsWithFirst ? BrowserPalette.dimmed : BrowserPalette.text)
            Spacer(minLength: 12)
            control().frame(width: 207)
        }
    }

    private func choice<Value: RawRepresentable & Hashable>(
        _ key: String, _ path: WritableKeyPath<PlaylistOptions, Value>, _ values: [Value], values name: String? = nil
    ) -> some View where Value.RawValue == String {
        row(key, isChoice: true) {
            BrowserDropdown(title: model.L("library.playlist.\(key)"), selection: binding(path),
                            options: values.map { ($0, model.L("library.playlist.\(name ?? key).\($0.rawValue)")) })
        }
    }

    private func check(_ key: String, _ path: WritableKeyPath<PlaylistOptions, Bool>, indent: CGFloat = 0) -> some View {
        row(key, indent: indent) {
            HStack { Toggle(model.L("library.playlist.\(key)"), isOn: binding(path)).labelsHidden().toggleStyle(BrowserBareCheckboxStyle(size: 20)); Spacer() }.frame(height: 25)
        }
    }
}

private struct TimeFields: View {
    @ObservedObject var model: AppViewModel
    @Binding var minutes: Int
    let hours: Int
    var isDuration = false

    var body: some View {
        HStack(spacing: 30) {
            field("hours", Binding(get: { minutes / 60 }, set: { set($0, minutes % 60) }))
            field("minutes", Binding(get: { minutes % 60 }, set: { set(minutes / 60, $0) }))
        }
    }

    private func set(_ hour: Int, _ minute: Int) {
        minutes = max(isDuration ? 1 : 0, min(max(hour, 0), hours) * 60 + min(max(minute, 0), 59))
    }

    private func field(_ key: String, _ value: Binding<Int>) -> some View {
        TextField(model.L("library.playlist.\(key)"), value: value, format: .number.grouping(.never))
            .textFieldStyle(BrowserTextFieldStyle(height: 34)).overlay { Rectangle().strokeBorder(BrowserPalette.border) }.labelsHidden().accessibilityLabel(model.L("library.playlist.\(key)"))
    }
}

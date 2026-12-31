import SwiftUI

/// Drops from the top of the window: how the displays share wallpapers, and which one is being chosen for.
struct DisplaySelectionPanel: View {
    @ObservedObject var model: AppViewModel
    let onClose: () -> Void
    static let showsAtStartKey = "browser.displays.showsAtStart"
    @AppStorage(Self.showsAtStartKey) private var showsAtStart = true

    private let mapSize = CGSize(width: 498, height: 250)
    private var chosen: WallpaperDisplay? { model.connectedDisplays.first { $0.id == model.selectedDisplayID } }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onClose) {
                BrowserIcon(.up, size: 24).foregroundStyle(BrowserPalette.accent).frame(width: 60, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(model.L("common.close"))
            Text(model.L("displays.title")).font(.browserHeading(33)).frame(height: 40).padding(.top, 13)
            VStack(spacing: 5) {
                BrowserDropdown(
                    title: model.L("displays.layout"), selection: Binding(get: { model.displayArrangement.layout }, set: { model.setLayout($0) }),
                    options: DisplayArrangement.Layout.allCases.map { ($0, model.L("displays.layout.\($0.rawValue)")) }, isCentered: true
                )
                HStack(spacing: 5) {
                    Button { chosen.map { model.dialog = .splitDisplay($0.id) } } label: { BrowserLabel(model.L("displays.split"), .split) }
                        .buttonStyle(BrowserButtonStyle(fills: true)).disabled(chosen?.parts.isEmpty != true || model.displayArrangement.layout != .perDisplay)
                    BrowserMenu(items: [
                        groupItem("displays.group.stretch", .group, isStretched: true), groupItem("displays.group.clone", .clone, isStretched: false)
                    ]) { BrowserLabel(model.L("displays.group"), .group) }
                        .buttonStyle(BrowserButtonStyle(fills: true)).disabled(chosen == nil || model.connectedDisplays.count < 2 || model.displayArrangement.layout != .perDisplay)
                }
                HStack(spacing: 5) {
                    Button { model.dialog = .openProfile } label: { BrowserLabel(model.L("displays.profile.load"), .folder) }
                    Button { model.dialog = .saveProfile } label: { BrowserLabel(model.L("displays.profile.save"), .save) }
                }
                .buttonStyle(BrowserButtonStyle(fills: true))
            }
            .padding(.top, 26)
            displayMap.padding(.top, 20)
            HStack(spacing: 10) {
                Button(model.L("displays.change"), action: onClose)
                    .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true))
                Button(model.L("displays.clear")) { model.stopSelectedPlayback() }
                    .buttonStyle(BrowserButtonStyle(fills: true))
            }
            .frame(maxWidth: 410).padding(.top, 31)
        }
        .frame(maxWidth: 498).padding(.horizontal, 25).padding(.top, 24).padding(.bottom, 60)
        .frame(maxWidth: 750)
        .overlay(alignment: .bottomLeading) {
            Toggle(model.L("displays.showAtStart"), isOn: $showsAtStart).toggleStyle(BrowserCheckboxStyle(size: 20))
                .font(.browser(14)).padding(.leading, 25).padding(.bottom, 30)
        }
        .background(BrowserPalette.background)
        .overlay { Rectangle().strokeBorder(BrowserPalette.accent.opacity(0.8)) }
        .padding(.top, -1)
    }

    /// Joins the chosen display with the other one, or with one of the others.
    private func groupItem(_ key: String, _ symbol: BrowserSymbol, isStretched: Bool, of id: String? = nil) -> BrowserMenuItem {
        let id = id ?? model.selectedDisplayID
        let others = model.connectedDisplays.enumerated().filter { $0.element.id != id }
        var item = BrowserMenuItem(title: model.L(key), symbol: symbol, isEnabled: !others.isEmpty) {
            others.first.map { model.group([id, $0.element.id], isStretched: isStretched) }
        }
        if others.count > 1 {
            item.children = others.map { index, display in
                BrowserMenuItem(title: "\(index + 1) · \(display.name)", symbol: .display) { model.group([id, display.id], isStretched: isStretched) }
            }
        }
        return item
    }

    private func menu(_ display: WallpaperDisplay) -> [BrowserMenuItem] {
        let isMuted = model.mutedDisplayIDs.contains(display.id)
        let others = model.connectedDisplays.enumerated().filter { $0.element.id != display.id }
        func targets(swaps: Bool) -> [BrowserMenuItem] {
            others.map { index, other in
                BrowserMenuItem(title: "\(index + 1) · \(other.name)", symbol: .display) { model.copyWallpaper(from: display.id, to: other.id, swaps: swaps) }
            }
        }
        var items = [
            BrowserMenuItem(title: model.L("displays.copyTo"), isEnabled: !others.isEmpty, children: targets(swaps: false)),
            BrowserMenuItem(title: model.L("displays.swapWith"), isEnabled: !others.isEmpty, children: targets(swaps: true)),
            BrowserMenuItem(title: model.L(isMuted ? "displays.unmute" : "displays.mute"), symbol: isMuted ? .volume : .muted) { toggleSound(display) },
            .separator
        ]
        guard model.displayArrangement.layout == .perDisplay else { return Array(items.dropLast()) }
        items.append(groupItem("displays.group.addStretch", .group, isStretched: true, of: display.id))
        items.append(groupItem("displays.group.addClone", .clone, isStretched: false, of: display.id))
        if display.parts.isEmpty {
            items.append(BrowserMenuItem(title: model.L("displays.split.add"), symbol: .split) { model.dialog = .splitDisplay(display.id) })
        } else {
            items.append(BrowserMenuItem(title: model.L("displays.group.remove"), symbol: .close) { model.removeGroup(display.id) })
        }
        if DisplayArrangement.whole(of: display.id) != nil {
            items.append(BrowserMenuItem(title: model.L("displays.split.remove"), symbol: .close) { model.removeSplit(of: display.id) })
        }
        return items
    }

    private func toggleSound(_ display: WallpaperDisplay) {
        if model.mutedDisplayIDs.remove(display.id) == nil { model.mutedDisplayIDs.insert(display.id) }
    }

    private var displayMap: some View {
        let bounds = model.connectedDisplays.reduce(CGRect.null) { $0.union($1.frame) }
        let scale = bounds.isNull || bounds.isEmpty ? 0 : min(mapSize.width / bounds.width, mapSize.height / bounds.height)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(model.connectedDisplays.enumerated()), id: \.element.id) { index, display in
                // Screen coordinates grow upwards.
                displayTile(display, number: index + 1)
                    .frame(width: max(display.frame.width * scale, 1), height: max(display.frame.height * scale, 1))
                    .offset(x: (display.frame.minX - bounds.minX) * scale, y: (bounds.maxY - display.frame.maxY) * scale)
            }
        }
        .frame(width: bounds.isNull ? 0 : bounds.width * scale, height: bounds.isNull ? 0 : bounds.height * scale, alignment: .topLeading)
    }

    private func displayTile(_ display: WallpaperDisplay, number: Int) -> some View {
        let isSelected = model.selectedDisplayIDs.contains(display.id), isMuted = model.mutedDisplayIDs.contains(display.id)
        let assignment = model.displayAssignments[display.id]
        let asset = assignment?.isPlaying == true ? model.libraryAssets.first { $0.id == assignment?.assetID } : nil
        let size = "\(Int(display.frame.width * display.scale))x\(Int(display.frame.height * display.scale))"
        return Button { model.selectedDisplayID = display.id } label: {
            Color.clear
                .overlay {
                    if let asset { BrowserThumbnail(url: libraryThumbnailURL(for: asset)) } else { BrowserPalette.surface }
                }
                .clipped()
                .overlay(alignment: .topLeading) {
                    Text("\(size), \(display.name)").font(.browserBold(11)).lineLimit(1)
                        .padding(.horizontal, 2).frame(height: 16).background(.black.opacity(0.6)).padding(3)
                }
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(isSelected ? BrowserPalette.accent : BrowserPalette.field, lineWidth: isSelected ? 3 : 2) }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomLeading) {
            Button { toggleSound(display) } label: { corner(isMuted ? .muted : .volume, size: 18) }
                .buttonStyle(.plain).padding(3).accessibilityLabel(model.L(isMuted ? "displays.unmute" : "displays.mute"))
        }
        .overlay(alignment: .bottomTrailing) {
            BrowserMenu(items: menu(display)) { corner(.caretDown, size: 18) }
                .buttonStyle(.plain).padding(3).accessibilityLabel(model.L("displays.options"))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(number), \(display.name)")
        .accessibilityValue(asset?.title ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func corner(_ symbol: BrowserSymbol, size: CGFloat) -> some View {
        BrowserIcon(symbol, size: size).foregroundStyle(BrowserPalette.secondary)
            .frame(width: symbol == .caretDown ? 21 : 29, height: 24).background(.black.opacity(0.7)).contentShape(Rectangle())
    }
}

struct WallpaperDisplayModeDropdown: View {
    @ObservedObject var model: AppViewModel

    var body: some View {
        BrowserDropdown(
            title: model.L("displays.mode"),
            selection: Binding(get: { model.selectedDisplayMode }, set: { model.applySelectedDisplayMode($0) }),
            options: (model.selectedDisplayMode == nil ? [(value: nil, label: model.L("displays.mixed"))] : [])
                + WallpaperDisplayMode.allCases.map { (value: Optional($0), label: model.L("displays.mode.\($0.rawValue)")) }
        )
    }
}

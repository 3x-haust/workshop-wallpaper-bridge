import SwiftUI
import WorkshopWallpaperCore

/// What lies over the blurred window.
enum BrowserDialogKind: Equatable {
    case playlistOptions, openPlaylist, savePlaylist
    case splitDisplay(String), openProfile, saveProfile
    case workshopFilters, workshopResolutions
    case openPreset(WallpaperAsset), savePreset(WallpaperAsset), sharePreset(WallpaperAsset)
}

struct BrowserDialogs: ViewModifier {
    @ObservedObject var model: AppViewModel

    func body(content: Content) -> some View {
        content
            .blur(radius: model.dialog == nil ? 0 : 14)
            .disabled(model.dialog != nil)
            .overlay(alignment: .top) {
                if let dialog = model.dialog {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.08).contentShape(Rectangle())
                        panel(dialog).padding(.top, 28).padding(.horizontal, 12)
                    }
                }
            }
    }

    private func close() { model.dialog = nil }

    @ViewBuilder
    private func panel(_ dialog: BrowserDialogKind) -> some View {
        switch dialog {
        case .playlistOptions: PlaylistSettingsDialog(model: model, onClose: close)
        case .openPlaylist:
            SavedListDialog(
                model: model, title: model.L("library.playlist.open"), message: model.L("library.playlist.none"), names: model.savedPlaylists.map(\.name),
                shortcut: { name in
                    Binding { model.savedPlaylists.first { $0.name == name }?.shortcut } set: { model.setShortcut($0, forPlaylist: name) }
                },
                onDelete: { name in model.savedPlaylists.first { $0.name == name }.map(model.deletePlaylist) },
                onOpen: { name in model.savedPlaylists.first { $0.name == name }.map(model.loadPlaylist) }, onClose: close
            )
        case .openPreset(let asset):
            let presets = model.presets[asset.id] ?? []
            SavedListDialog(
                model: model, title: model.L("library.presets.open"), message: model.L("library.presets.none"), names: presets.map(\.name),
                onDelete: { name in presets.first { $0.name == name }.map { model.deletePreset($0, of: asset) } },
                onOpen: { name in presets.first { $0.name == name }.map { model.applyPreset($0, to: asset) } }, onClose: close
            )
        case .splitDisplay(let id):
            if let display = model.connectedDisplays.first(where: { $0.id == id }) { SplitDialog(model: model, display: display, onClose: close) }
        case .workshopFilters: WorkshopFilterDialog(model: model, onClose: close)
        case .workshopResolutions: WorkshopResolutionDialog(model: model, onClose: close)
        case .openProfile:
            SavedListDialog(
                model: model, title: model.L("displays.profile.load"), message: model.L("displays.profile.none"), names: model.displayProfiles.map(\.name),
                onDelete: { name in model.displayProfiles.first { $0.name == name }.map(model.deleteDisplayProfile) },
                onOpen: { name in model.displayProfiles.first { $0.name == name }.map(model.applyDisplayProfile) }, onClose: close
            )
        case .saveProfile:
            NameDialog(model: model, title: model.L("displays.profile.name"), onSave: model.saveDisplayProfile, onClose: close)
        case .savePlaylist:
            NameDialog(model: model, title: model.L("library.playlist.name"), onSave: model.savePlaylist, onClose: close)
        case .savePreset(let asset):
            NameDialog(model: model, title: model.L("library.presets.name"), onSave: { model.savePreset(named: $0, for: asset) }, onClose: close)
        case .sharePreset(let asset): SharePresetDialog(model: model, asset: asset, onClose: close)
        }
    }
}

/// A title, its content and the buttons, parted by thin lines.
struct BrowserPanel<Content: View, Buttons: View>: View {
    let title: String
    var footerSpacing: CGFloat = 15
    let onClose: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.browserHeading(17.6)).padding(.horizontal, 15).padding(.bottom, 2).frame(height: 56)
            Rectangle().fill(BrowserPalette.border).frame(height: 1)
            content.padding(15)
            Rectangle().fill(BrowserPalette.border).frame(height: 1)
            HStack(spacing: 9) { buttons }.padding([.horizontal, .bottom], 15).padding(.top, footerSpacing)
        }
        .font(.browser(14))
        .frame(maxWidth: 600)
        .background { RoundedRectangle(cornerRadius: 8).fill(BrowserPalette.background).shadow(color: .black.opacity(0.5), radius: 18) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BrowserPalette.border) }
        .onExitCommand(perform: onClose)
    }
}

/// 확인 and 취소, as every dialog ends with.
struct BrowserPanelButtons: View {
    @ObservedObject var model: AppViewModel
    var isReady = true
    let onOK: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Button(model.L("common.ok"), action: onOK)
            .buttonStyle(BrowserButtonStyle(kind: .primary, fills: true)).frame(width: 100).disabled(!isReady).keyboardShortcut(.defaultAction)
        Button(model.L("common.cancel"), action: onCancel)
            .buttonStyle(BrowserButtonStyle(fills: true)).frame(width: 100).keyboardShortcut(.cancelAction)
    }
}

private struct SavedListDialog: View {
    @ObservedObject var model: AppViewModel
    let title: String
    let message: String
    let names: [String]
    var shortcut: ((String) -> Binding<Shortcut?>)?
    let onDelete: (String) -> Void
    let onOpen: (String) -> Void
    let onClose: () -> Void
    @State private var chosen: String?

    var body: some View {
        BrowserPanel(title: title, onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if names.isEmpty { Text(message).foregroundStyle(BrowserPalette.dimmed).padding(.horizontal, 10.5).padding(.vertical, 12.5) }
                        ForEach(names, id: \.self) { name in
                            Button { chosen = name } label: {
                                Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 28)
                                    .background(chosen == name ? BrowserPalette.accent : .clear).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(chosen == name ? .isSelected : [])
                            .simultaneousGesture(TapGesture(count: 2).onEnded { open(name) })
                        }
                    }
                    .browserScroller()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 200)
                .overlay { Rectangle().strokeBorder(BrowserPalette.accent) }
                if let shortcut {
                    let label = model.L("library.playlist.shortcut"), value = chosen.map(shortcut)
                    HStack(spacing: 0) {
                        Text(label).font(.browserBold(14)).frame(width: 70, alignment: .leading)
                        ShortcutField(label: label, shortcut: value ?? .constant(nil)).frame(width: 196, height: 34).background(BrowserPalette.field)
                            .overlay { Rectangle().strokeBorder(BrowserPalette.border) }
                        Button { value?.wrappedValue = nil } label: { BrowserIcon(.close, size: 16).frame(width: 19) }
                            .buttonStyle(BrowserButtonStyle(height: 34)).accessibilityLabel(model.L("settings.clear"))
                    }
                    .padding(.leading, 30).padding(.bottom, 15).allowsHitTesting(chosen != nil)
                }
            }
        } buttons: {
            Button {
                chosen.map(onDelete)
                chosen = nil
            } label: { BrowserLabel(model.L("common.delete"), .trash) }
                .buttonStyle(BrowserButtonStyle(kind: .destructive, fills: true)).frame(width: 100).disabled(chosen == nil)
            Spacer()
            BrowserPanelButtons(model: model, isReady: chosen != nil, onOK: { chosen.map(open) }, onCancel: onClose)
        }
    }

    private func open(_ name: String) {
        onOpen(name)
        onClose()
    }
}

/// Where the line runs, in pixels of the display.
private struct SplitDialog: View {
    @ObservedObject var model: AppViewModel
    let display: WallpaperDisplay
    let onClose: () -> Void
    @State private var isVertical = true
    @State private var position = ""

    private var length: Double { Double((isVertical ? display.frame.width : display.frame.height) * display.scale) }
    private var share: Double? {
        guard let value = Double(position), value.isFinite else { return nil }
        return (0.05...0.95).contains(value / length) ? value / length : nil
    }

    var body: some View {
        BrowserPanel(title: String(format: model.L("displays.split.title"), display.name), onClose: onClose) {
            VStack(spacing: 10) {
                row("displays.split.direction") {
                    BrowserDropdown(title: model.L("displays.split.direction"), selection: $isVertical, options: [
                        (true, model.L("displays.split.vertical")), (false, model.L("displays.split.horizontal"))
                    ])
                }
                row("displays.split.position") {
                    TextField(model.L("displays.split.position"), text: $position).textFieldStyle(BrowserTextFieldStyle())
                        .overlay { Rectangle().strokeBorder(share == nil ? BrowserPalette.destructive : BrowserPalette.border) }
                }
            }
            .padding(.horizontal, 15)
        } buttons: {
            Spacer()
            BrowserPanelButtons(model: model, isReady: share != nil, onOK: {
                if let share { model.split(display.id, .init(isVertical: isVertical, position: share)) }
                onClose()
            }, onCancel: onClose)
        }
        .onChange(of: isVertical, initial: true) { position = "\(Int((length / 2).rounded()))" }
    }

    private func row<Control: View>(_ key: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(model.L(key)).font(.browserBold(14))
            Spacer()
            control().frame(width: 206)
        }
    }
}

private struct NameDialog: View {
    @ObservedObject var model: AppViewModel
    let title: String
    let onSave: (String) -> Void
    let onClose: () -> Void
    @State private var name = ""
    @FocusState private var isFocused: Bool

    private var isReady: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        BrowserPanel(title: title, onClose: onClose) {
            TextField(title, text: $name).textFieldStyle(BrowserTextFieldStyle()).focused($isFocused).onSubmit(save)
        } buttons: {
            Spacer()
            BrowserPanelButtons(model: model, isReady: isReady, onOK: save, onCancel: onClose)
        }
        .onAppear { isFocused = true }
    }

    private func save() {
        guard isReady else { return }
        onSave(name)
        onClose()
    }
}

/// The settings of a wallpaper as text, to copy or to paste someone else's.
private struct SharePresetDialog: View {
    @ObservedObject var model: AppViewModel
    let asset: WallpaperAsset
    let onClose: () -> Void
    @State private var text = ""

    private var adjustments: WallpaperAdjustments? { WallpaperAdjustments(sharedText: text) }

    var body: some View {
        BrowserPanel(title: model.L("library.presets.share"), onClose: onClose) {
            TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).padding(6)
                .frame(height: 200).background(BrowserPalette.field)
                .overlay { Rectangle().strokeBorder(adjustments == nil ? BrowserPalette.destructive : BrowserPalette.accent) }
                .accessibilityLabel(model.L("library.presets.share"))
        } buttons: {
            Spacer()
            BrowserPanelButtons(model: model, isReady: adjustments != nil, onOK: {
                if let adjustments { model.replaceAdjustments(for: asset, with: adjustments) }
                onClose()
            }, onCancel: onClose)
        }
        .onAppear { text = model.completeAdjustments(for: asset).sharedText }
    }
}

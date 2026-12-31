import SwiftUI
import UniformTypeIdentifiers
import WorkshopWallpaperCore

/// The wallpaper's own properties followed by playback adjustments. Every change shows on the desktop at once.
struct WallpaperSettingsSection: View {
    @ObservedObject var model: AppViewModel
    let asset: WallpaperAsset
    @State private var definitions: [WallpaperPropertyDefinition] = []

    private var value: WallpaperAdjustments { model.adjustments(for: asset.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                BrowserSectionHeader(title: model.L("library.wallpaperSettings"))
                Button { model.resetAdjustments(for: asset) } label: {
                    BrowserLabel(model.L("library.adjust.reset"), .reset)
                        .font(.browser(14)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize().padding(.leading, 9).padding(.trailing, 7)
            }
            ForEach(visibleDefinitions) { propertyRow($0) }
            if asset.kind != .web && asset.kind != .image {
                slider("library.adjust.speed", symbol: .play, \.speed, range: 0...200)
            }
            if asset.kind != .web {
                row(model.L("displays.mode"), symbol: .image) { WallpaperDisplayModeDropdown(model: model) }
                if [.fill, .fit].contains(model.selectedDisplayMode) {
                    slider("library.adjust.position", symbol: .horizontal, \.position)
                } else if [.center, .free].contains(model.selectedDisplayMode) {
                    slider("library.adjust.horizontal", symbol: .horizontal, \.horizontal)
                    slider("library.adjust.vertical", symbol: .vertical, \.vertical)
                    if model.selectedDisplayMode == .free { slider("library.adjust.zoom", symbol: .zoom, \.zoom, range: 0...200) }
                }
            }
            checkbox("library.adjust.flip", symbol: .flip, \.isFlipped)
            row(model.L("library.adjust.filter"), symbol: .filters) {
                BrowserDropdown(
                    title: model.L("library.adjust.filter"), selection: binding(\.filter),
                    options: WallpaperImageFilter.allCases.map { ($0, model.L("library.adjust.filter.\($0.rawValue)")) }
                )
            }
            checkbox("library.adjust.colorOptions", symbol: nil, \.showsColorOptions)
            if value.showsColorOptions {
                slider("library.adjust.brightness", symbol: .sun, \.brightness)
                slider("library.adjust.contrast", symbol: .contrast, \.contrast)
                slider("library.adjust.saturation", symbol: .drop, \.saturation)
                slider("library.adjust.hue", symbol: .palette, \.hue)
            }
            BrowserSectionHeader(title: model.L("library.presets")).padding(.top, 3)
            presetButtons
        }
        .font(.browser(14))
        .task(id: asset.id) {
            let directory = URL(filePath: asset.projectDirectory)
            let language = model.L("library.properties.language")
            definitions = asset.kind == .web || asset.kind == .scene
                ? await Task.detached { WallpaperPropertyDefinition.load(projectDirectory: directory, languageCode: language) }.value
                : []
        }
    }

    // MARK: Properties

    private var visibleDefinitions: [WallpaperPropertyDefinition] {
        let values = Dictionary(uniqueKeysWithValues: definitions.compactMap { definition in
            (value.properties[definition.id] ?? definition.defaultValue).map { (definition.id, $0) }
        })
        return definitions.filter { $0.isVisible(values: values) }
    }

    private func propertyValue(_ definition: WallpaperPropertyDefinition) -> Binding<WallpaperPropertyValue> {
        Binding(
            get: { value.properties[definition.id] ?? definition.defaultValue ?? .string("") },
            set: { new in
                model.updateAdjustments(for: asset) { $0.properties[definition.id] = new == definition.defaultValue ? nil : new }
            }
        )
    }

    @ViewBuilder
    private func propertyRow(_ definition: WallpaperPropertyDefinition) -> some View {
        let value = propertyValue(definition)
        let isScheme = definition.id == "schemecolor"
        let label = isScheme ? model.L("library.adjust.schemeColor") : definition.label
        switch definition.control {
        case .label:
            Text(label).foregroundStyle(BrowserPalette.secondary).fixedSize(horizontal: false, vertical: true)
        case .toggle:
            row(label) {
                HStack {
                    Spacer()
                    Toggle(label, isOn: Binding(get: { value.wrappedValue == .bool(true) }, set: { value.wrappedValue = .bool($0) }))
                        .labelsHidden().toggleStyle(BrowserBareCheckboxStyle())
                }
            }
        case .slider(let range, let step):
            let number = Binding<Double>(
                get: { if case .number(let number) = value.wrappedValue { number } else { range.lowerBound } },
                set: {
                    let stepped = min((($0 - range.lowerBound) / step).rounded() * step + range.lowerBound, range.upperBound)
                    // Steps like 0.005 have no exact binary form.
                    value.wrappedValue = .number((stepped * 1_000_000).rounded() / 1_000_000)
                }
            )
            row(label) { sliderControl(label, value: number, range: range, digits: Self.digits(step)) }
        case .combo(let options):
            row(label) {
                BrowserDropdown(
                    title: label,
                    selection: Binding(get: { value.wrappedValue.argument }, set: { value.wrappedValue = .string($0) }),
                    options: options.map { ($0.value, $0.label) }
                )
            }
        case .color:
            row(label, symbol: isScheme ? .palette : nil) {
                HStack {
                    Spacer()
                    ColorPicker(label, selection: Binding(
                        get: { Self.color(value.wrappedValue.argument) }, set: { value.wrappedValue = .string(Self.components($0)) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                }
            }
        case .text:
            row(label) {
                TextField(label, text: Binding(get: { value.wrappedValue.argument }, set: { value.wrappedValue = .string($0) }))
                    .textFieldStyle(BrowserTextFieldStyle())
            }
        case .file(let kind): picker(label, value: value, kind: kind, isFolder: false)
        case .folder(let kind): picker(label, value: value, kind: kind, isFolder: true)
        case .shortcut: shortcut(label, value: value)
        }
    }

    /// An address to type, or anything on this Mac to pick.
    private func shortcut(_ label: String, value: Binding<WallpaperPropertyValue>) -> some View {
        row(label) {
            HStack(spacing: 4) {
                TextField(label, text: Binding(get: { value.wrappedValue.argument }, set: { value.wrappedValue = .string($0) }), prompt: Text(verbatim: "https://"))
                    .textFieldStyle(BrowserTextFieldStyle()).truncationMode(.middle).help(value.wrappedValue.argument)
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = true
                    if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = .string(url.path) }
                } label: { BrowserIcon(.folder) }
                    .buttonStyle(BrowserButtonStyle()).fixedSize()
                    .accessibilityLabel(model.L("library.properties.chooseFile")).help(model.L("library.properties.chooseFile"))
            }
        }
    }

    private func picker(_ label: String, value: Binding<WallpaperPropertyValue>, kind: WallpaperUserFileKind, isFolder: Bool) -> some View {
        let name = (value.wrappedValue.argument as NSString).lastPathComponent
        return row(label) {
            HStack(spacing: 4) {
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = isFolder; panel.canChooseFiles = !isFolder
                    if !isFolder { panel.allowedContentTypes = kind.fileExtensions.compactMap { UTType(filenameExtension: $0) } }
                    if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = .string(url.path) }
                } label: {
                    BrowserLabel(name.isEmpty ? model.L(isFolder ? "library.properties.chooseFolder" : "library.properties.chooseFile") : name, isFolder ? .folder : .image)
                        .truncationMode(.middle)
                }
                .buttonStyle(BrowserButtonStyle(fills: true)).help(value.wrappedValue.argument)
                if !name.isEmpty {
                    Button { value.wrappedValue = .string("") } label: { BrowserIcon(.close) }
                        .buttonStyle(BrowserButtonStyle()).fixedSize()
                        .accessibilityLabel(model.L("library.properties.clear")).help(model.L("library.properties.clear"))
                }
            }
        }
    }

    static func digits(_ step: Double) -> Int { step >= 1 ? 0 : min(max(Int((-log10(step)).rounded(.up)), 1), 4) }

    /// Wallpaper colors are three fractions separated by spaces.
    private static func color(_ value: String) -> Color {
        let parts = value.split(separator: " ").compactMap { Double($0) }
        guard parts.count >= 3 else { return .black }
        return Color(.sRGB, red: parts[0], green: parts[1], blue: parts[2])
    }

    private static func components(_ color: Color) -> String {
        guard let color = NSColor(color).usingColorSpace(.sRGB) else { return "0 0 0" }
        return [color.redComponent, color.greenComponent, color.blueComponent]
            .map { String(format: "%.5f", min(max($0, 0), 1)) }.joined(separator: " ")
    }

    // MARK: Adjustments

    private func binding<Value>(_ keyPath: WritableKeyPath<WallpaperAdjustments, Value>) -> Binding<Value> {
        Binding(get: { value[keyPath: keyPath] }, set: { new in model.updateAdjustments(for: asset) { $0[keyPath: keyPath] = new } })
    }

    private func slider(
        _ key: String, symbol: BrowserSymbol, _ keyPath: WritableKeyPath<WallpaperAdjustments, Double>, range: ClosedRange<Double> = 0...100
    ) -> some View {
        let value = binding(keyPath)
        return row(model.L(key), symbol: symbol) {
            sliderControl(model.L(key), value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0.rounded() }), range: range)
        }
    }

    private func sliderControl(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, digits: Int = 0) -> some View {
        HStack(spacing: 6) {
            BrowserSlider(label: label, value: value, range: range)
            Text(value.wrappedValue, format: .number.precision(.fractionLength(0...digits)))
                .lineLimit(1).minimumScaleFactor(0.7).frame(width: 36, alignment: .trailing)
        }
    }

    private func checkbox(_ key: String, symbol: BrowserSymbol?, _ keyPath: WritableKeyPath<WallpaperAdjustments, Bool>) -> some View {
        row(model.L(key), symbol: symbol) {
            HStack {
                Spacer()
                Toggle(model.L(key), isOn: binding(keyPath)).labelsHidden().toggleStyle(BrowserBareCheckboxStyle())
            }
        }
    }

    private func row<Control: View>(_ label: String, symbol: BrowserSymbol? = nil, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            if let symbol { BrowserIcon(symbol).frame(width: 18).padding(.trailing, 6) }
            Text(label).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            control().frame(width: 134)
        }
        .frame(minHeight: 28)
    }

    // MARK: Presets

    private var presetButtons: some View {
        HStack(spacing: 4) {
            Button { model.dialog = .openPreset(asset) } label: { BrowserLabel(model.L("library.presets.load"), .folder) }
                .buttonStyle(BrowserButtonStyle(fills: true))
            Button { model.dialog = .savePreset(asset) } label: { BrowserLabel(model.L("library.presets.save"), .save) }
                .buttonStyle(BrowserButtonStyle(fills: true))
            BrowserMenu(items: [
                BrowserMenuItem(title: model.L("library.presets.everywhere"), symbol: .display) { model.applyAdjustmentsEverywhere(from: asset) },
                BrowserMenuItem(title: model.L("library.presets.share"), symbol: .copy) { model.dialog = .sharePreset(asset) }
            ]) { BrowserIcon(.caretDown).frame(width: 20) }
                .buttonStyle(BrowserButtonStyle()).fixedSize()
                .accessibilityLabel(model.L("library.presets.more")).help(model.L("library.presets.more"))
        }
    }
}

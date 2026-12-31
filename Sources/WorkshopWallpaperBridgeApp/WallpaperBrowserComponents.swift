import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Shared visual language, measured from Wallpaper Engine 2.9 (see DESIGN.md).
enum BrowserPalette {
    // Measured from Wallpaper Engine 2.9.74 with its Dark theme.
    static let background = color(0x222222)
    static let field = color(0x090909)
    static let surface = color(0x3C3C3C)
    static let raised = color(0x4C4C4C)
    /// An open dropdown, its list, and the row under the pointer.
    static let pressed = color(0x282828)
    static let list = color(0x484848)
    static let hovered = color(0x646464)
    static let border = color(0x3C3C3C)
    /// The thin rim of buttons and fields.
    static let edge = color(0x4A4A4A)
    static let text = color(0xEFEFEF)
    static let secondary = color(0xCFCFCF)
    /// Names of settings.
    static let dimmed = color(0x9A9A9A)
    static let caution = color(0xE08A1E)
    static let accent = color(0x4183F5)
    static let accentRaised = color(0x5D97F8)
    static let warning = color(0xF0B27A)
    static let approved = color(0xB4F0A8)
    static let favorite = color(0xFF3BD4)
    /// The chosen one of two large buttons.
    static let choice = color(0xD27A00)
    static let destructive = color(0xD9534F)
    static let online = color(0x3FA85A)

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Images

struct BrowserThumbnail: View {
    let url: URL?
    var contentMode: ContentMode = .fill

    var body: some View {
        Group {
            if let url, url.isFileURL, UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true {
                RemoteThumbnail(url: url, contentMode: contentMode) { placeholder }
            } else if let url, url.isFileURL, let image = LocalThumbnailCache.image(at: url) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if let url, url.scheme?.lowercased() == "https" {
                RemoteThumbnail(url: url, contentMode: contentMode) { placeholder }
            } else {
                placeholder
            }
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Rectangle().fill(BrowserPalette.field)
            .overlay {
                BrowserIcon(.image, size: 27)
                    .foregroundStyle(BrowserPalette.secondary.opacity(0.6))
            }
    }
}

/// Hovering a tile re-evaluates its body, so previews must not be read from disk each time.
@MainActor
private enum LocalThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()

    static func image(at url: URL) -> NSImage? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? nil
        let key = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        // Only animations need a frame picked; other files keep whatever the system reads.
        let still = url.pathExtension.lowercased() == "gif"
            ? CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(PreviewStill.image).map { NSImage(cgImage: $0, size: .zero) } : nil
        guard let image = still ?? NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// AsyncImage keeps a cancelled load as a failure, leaving blanks in a scrolling grid.
private struct RemoteThumbnail<Placeholder: View>: View {
    let url: URL
    let contentMode: ContentMode
    @ViewBuilder let placeholder: Placeholder
    @State private var loaded: (url: URL, image: NSImage)?

    var body: some View {
        Group {
            if let image = RemoteThumbnailCache.image(for: url) ?? (loaded?.url == url ? loaded?.image : nil) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard RemoteThumbnailCache.image(for: url) == nil else { return }
            for attempt in 0..<3 {
                if let image = await RemoteThumbnailCache.load(url) {
                    loaded = (url, image)
                    return
                }
                try? await Task.sleep(for: .seconds(attempt + 1))
                if Task.isCancelled { return }
            }
        }
    }
}

@MainActor
private enum RemoteThumbnailCache {
    private static let maximumBytes = 40 * 1024 * 1024
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func image(for url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    static func load(_ url: URL) async -> NSImage? {
        if url.isFileURL {
            // A video without a preview of its own shows one of its pictures.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1024, height: 1024)
            guard let frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return nil }
            let image = NSImage(cgImage: frame, size: .zero)
            cache.setObject(image, forKey: url as NSURL)
            return image
        }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maximumBytes,
              let still = await Task.detached(operation: { stillImage(from: data) }).value else { return nil }
        let image = NSImage(cgImage: still, size: .zero)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    private nonisolated static func stillImage(from data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(PreviewStill.image)
    }
}

/// Previews are often large animated GIFs; the grid needs one scaled frame, and some of them start with an empty one.
enum PreviewStill {
    static func image(_ source: CGImageSource) -> CGImage? {
        func frame(_ index: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
            ] as CFDictionary)
        }
        let first = frame(0), count = CGImageSourceGetCount(source)
        guard count > 1, let first, isEmpty(first) else { return first }
        return frame(count / 2) ?? first
    }

    /// Whether the whole picture is one color.
    private static func isEmpty(_ image: CGImage) -> Bool {
        let edge = 32
        var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return (0..<3).allSatisfy { channel in
                let values = stride(from: channel, to: buffer.count, by: 4).map { buffer[$0] }
                return Int(values.max() ?? 0) - Int(values.min() ?? 0) < 4
            }
        }
    }
}

/// A square preview with its title over the image.
struct WallpaperTile: View {
    let title: String
    let url: URL?
    let isSelected: Bool
    var isApproved = false
    var badge: (symbol: BrowserSymbol, help: String)?
    var isChecked = false
    var onCheck: (() -> Void)?
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { BrowserThumbnail(url: url) }
                .overlay(alignment: .bottom) {
                    Text(title)
                        .font(.browser(11.2))
                        .foregroundStyle(isSelected || isHovering ? .white : Color.white.opacity(0.78))
                        .multilineTextAlignment(.center).lineLimit(2).lineSpacing(3.2)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(.black.opacity(isHovering ? 0.62 : 0.48))
                }
                .clipped()
                .overlay(alignment: .topLeading) { badges }
                .overlay {
                    Rectangle().strokeBorder(
                        isSelected ? BrowserPalette.accent : (isHovering ? BrowserPalette.accent.opacity(0.6) : .clear),
                        lineWidth: isSelected ? 3 : 1
                    )
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if let onCheck, isHovering || isChecked {
                Button(action: onCheck) {
                    BrowserCheckbox(isOn: isChecked, mark: .white, size: 16).background(.black.opacity(0.5)).padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(isChecked ? .isSelected : [])
            }
        }
        .onHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(title)
    }

    @ViewBuilder
    private var badges: some View {
        if isApproved || badge != nil {
            HStack(spacing: 5) {
                if isApproved { BrowserIcon(.trophy).foregroundStyle(BrowserPalette.approved) }
                if let badge { BrowserIcon(badge.symbol).foregroundStyle(.white).help(badge.help) }
            }
            .font(.browser(12.6))
            .padding(.horizontal, 6).frame(height: 20)
            .background(.black.opacity(0.7), in: UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4))
            .padding(.top, 6)
        }
    }
}

// MARK: - Controls

struct BrowserButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .secondary
    var fills = false
    var height: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, style: self)
    }

    private struct Label: View {
        let configuration: Configuration
        let style: BrowserButtonStyle
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.browser(14)).lineLimit(1)
                .foregroundStyle(BrowserPalette.text)
                .padding(.horizontal, 7)
                .frame(maxWidth: style.fills ? .infinity : nil).frame(height: style.height)
                .background(fill, in: RoundedRectangle(cornerRadius: 3))
                .overlay { if style.kind == .secondary { RoundedRectangle(cornerRadius: 3).strokeBorder(BrowserPalette.edge) } }
                .brightness(configuration.isPressed ? -0.08 : 0)
                .opacity(isEnabled ? 1 : 0.65)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
        }

        private var fill: Color {
            let raised = isHovering && isEnabled
            return switch style.kind {
            case .primary: raised ? BrowserPalette.accentRaised : BrowserPalette.accent
            case .secondary: raised ? BrowserPalette.raised : BrowserPalette.surface
            case .destructive: BrowserPalette.destructive.opacity(raised ? 0.9 : 1)
            }
        }
    }
}

struct BrowserCheckbox: View {
    let isOn: Bool
    var mark = BrowserPalette.background
    var size: CGFloat = 14
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(isOn ? BrowserPalette.accent : .clear)
            .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(isEnabled ? BrowserPalette.accent : BrowserPalette.edge, lineWidth: size > 16 ? 2 : 1.5) }
            .overlay {
                if isOn {
                    BrowserIcon(.check, size: size * 0.7)
                        .foregroundStyle(mark)
                }
            }
            .frame(width: size, height: size)
    }
}

struct BrowserCheckboxStyle: ToggleStyle {
    var size: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                BrowserCheckbox(isOn: configuration.isOn, size: size)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Rounded on top; the chosen one runs out into the rule it stands on.
private struct BrowserTabShape: Shape {
    let stands: Bool

    func path(in rect: CGRect) -> Path {
        guard stands else { return Path(roundedRect: rect, cornerRadius: 6) }
        let foot: CGFloat = 4
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - foot, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - foot), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: 6)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY), radius: 6)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - foot))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + foot, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The name of a window and the version, beside the window's own buttons.
struct BrowserTitle: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            BrowserIcon(.images, size: 13)
            Text(text).lineLimit(1)
            Text(AppVersionProvider.currentVersion()).font(.system(size: 10, design: .monospaced)).foregroundStyle(BrowserPalette.dimmed)
        }
        .font(.browser(14))
    }
}

/// Tabs standing on an accent rule.
struct BrowserTab: View {
    let title: String
    var symbol: BrowserSymbol?
    let isSelected: Bool
    var menu: [BrowserMenuItem] = []
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { BrowserIcon(symbol, size: 16.5) }
                Text(title).lineLimit(1).fixedSize()
                if !menu.isEmpty { Color.clear.frame(width: 9, height: 1) }
            }
            .font(.browser(14))
            .foregroundStyle(BrowserPalette.text)
            .padding(.horizontal, 13)
            .frame(height: 30).padding(.bottom, isSelected ? 4 : 0)
            .background(
                isSelected ? BrowserPalette.accent : (isHovering ? BrowserPalette.raised : BrowserPalette.surface),
                in: BrowserTabShape(stands: isSelected)
            )
            .padding(.bottom, isSelected ? 0 : 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if !menu.isEmpty {
                BrowserMenu(items: menu) { BrowserIcon(.caretDown, size: 15).frame(width: 30, height: 30).contentShape(Rectangle()) }
                    .buttonStyle(.plain).padding(.trailing, 2).padding(.bottom, 4).accessibilityLabel(title)
            }
        }
        .onHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct BrowserHeaderButton: View {
    let title: String
    let symbol: BrowserSymbol
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            BrowserLabel(title, symbol, spacing: 6, size: 16)
                .font(.browser(14)).lineLimit(1).fixedSize()
                .padding(.horizontal, 10).frame(height: 30)
                .background(isHovering ? BrowserPalette.surface : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// A thin track with a round handle; the arrow keys and VoiceOver adjust it like a system slider.
struct BrowserSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100

    private var fraction: Double { min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - 14, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(BrowserPalette.surface).frame(height: 3)
                Capsule().fill(BrowserPalette.accent).frame(width: travel * fraction + 7, height: 3)
                Circle().fill(BrowserPalette.accent).frame(width: 14, height: 14).offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .overlay(HorizontalDragArea { x in set(fraction: (x - 7) / travel) })
        }
        .frame(height: 20)
        .focusable()
        .onMoveCommand { direction in
            if direction == .left { set(fraction: fraction - 0.01) } else if direction == .right { set(fraction: fraction + 0.01) }
        }
        .accessibilityRepresentation { Slider(value: $value, in: range) { Text(label) } }
    }

    private func set(fraction: Double) {
        value = range.lowerBound + min(max(fraction, 0), 1) * (range.upperBound - range.lowerBound)
    }
}

/// Reports the pointer's x position from the first press, even while the window is not the active one.
private struct HorizontalDragArea: NSViewRepresentable {
    let onChange: (Double) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) { view.onChange = onChange }

    final class DragView: NSView {
        var onChange: ((Double) -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { report(event) }
        override func mouseDragged(with event: NSEvent) { report(event) }
        private func report(_ event: NSEvent) { onChange?(convert(event.locationInWindow, from: nil).x) }
    }
}

/// The checkbox alone, for rows that already show the label.
struct BrowserBareCheckboxStyle: ToggleStyle {
    var size: CGFloat = 18

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            BrowserCheckbox(isOn: configuration.isOn, size: size).padding(.trailing, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Text and password fields in dialogs, matching the search field.
struct BrowserTextFieldStyle: TextFieldStyle {
    var height: CGFloat = 28

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain).font(.browser(14))
            .padding(.horizontal, height > 30 ? 13 : 9).frame(height: height)
            .background(BrowserPalette.field)
    }
}

/// The titled frame shared by every sheet.
struct BrowserDialog<Content: View>: View {
    let title: String
    let symbol: BrowserSymbol
    let closeLabel: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                BrowserLabel(title, symbol).font(.browser(14))
                Spacer()
                Button { dismiss() } label: {
                    BrowserIcon(.close, size: 13)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(BrowserPalette.secondary)
                .accessibilityLabel(closeLabel).keyboardShortcut(.cancelAction)
            }
            .frame(height: 38)
            Rectangle().fill(BrowserPalette.accent).frame(height: 2)
            content.padding(.top, 16)
        }
        .padding(.horizontal, 17).padding(.top, 4).padding(.bottom, 17)
        .modifier(BrowserDialogStyle())
    }
}

struct BrowserDialogStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(BrowserPalette.background)
            .foregroundStyle(BrowserPalette.text)
            .preferredColorScheme(.dark)
            .tint(BrowserPalette.accent)
            .toggleStyle(BrowserCheckboxStyle())
            .textFieldStyle(BrowserTextFieldStyle())
            .task {
                // Sheets focus their first button, which opens them with a focus ring.
                try? await Task.sleep(for: .milliseconds(100))
                if let sheet = NSApp.keyWindow, sheet.isSheet { sheet.makeFirstResponder(nil) }
            }
    }
}

struct BrowserSearchField: View {
    let placeholder: String
    let searchLabel: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text, prompt: Text(""))
                .overlay(alignment: .leading) { if text.isEmpty { Text(placeholder).foregroundStyle(BrowserPalette.dimmed).allowsHitTesting(false).accessibilityHidden(true) } }
                .textFieldStyle(.plain).font(.browser(14)).onSubmit(onSubmit)
            Button(action: onSubmit) {
                BrowserIcon(.search)
            }
            .buttonStyle(.plain).accessibilityLabel(searchLabel)
        }
        .padding(.leading, 13).padding(.trailing, 9).frame(height: 34)
        .background(BrowserPalette.field)
        .overlay { Rectangle().strokeBorder(BrowserPalette.border) }
    }
}

struct BrowserFilterButton: View {
    @ObservedObject var model: AppViewModel
    @Binding var isOpen: Bool
    let isFiltering: Bool

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 8) {
                BrowserIcon(.list)
                Text(model.L("library.filter.toggle"))
                if isFiltering {
                    Text(model.L("library.filter.active")).foregroundStyle(Color(red: 1, green: 0.87, blue: 0.68))
                }
            }
        }
        .buttonStyle(BrowserButtonStyle(kind: .primary, height: 34))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

// MARK: - Structure

struct BrowserSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.browserBold(14)).fixedSize()
            Rectangle().fill(BrowserPalette.accent.opacity(0.85)).frame(height: 1)
            trailing
        }
        .accessibilityElement(children: .contain)
    }
}

extension BrowserSectionHeader where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// A bordered group whose title sits on the top edge.
struct BrowserFieldset<Content: View>: View {
    let title: String
    let symbol: BrowserSymbol
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(.horizontal, 11).padding(.top, 12).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { Rectangle().strokeBorder(BrowserPalette.border) }
            .overlay(alignment: .topLeading) {
                BrowserLabel(title, symbol, spacing: 8)
                    .font(.browser(14))
                    .padding(.horizontal, 6)
                    .background(BrowserPalette.background)
                    .offset(x: 5, y: -8)
            }
            .padding(.top, 8)
    }
}

struct BrowserFilterGroup<Content: View>: View {
    let title: String
    var activeLabel: String?
    @State var isExpanded = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 4) {
                    BrowserIcon(isExpanded ? .caretDown : .caretRight, size: 14).frame(width: 14).padding(.trailing, 1)
                    Text(title)
                    if let activeLabel { Text(activeLabel).foregroundStyle(BrowserPalette.warning) }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 2).frame(height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.leading, 15).padding(.top, 1).padding(.bottom, 11)
            }
        }
    }
}

struct BrowserChip: View {
    let text: String
    var symbol: BrowserSymbol?
    var tint: Color = BrowserPalette.text

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { BrowserIcon(symbol) }
            Text(text)
        }
        .font(.browser(14)).foregroundStyle(tint)
        .padding(.horizontal, 6).frame(minHeight: 24)
        .background(BrowserPalette.surface, in: Capsule())
    }
}

struct BrowserFlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? (frames.map(\.maxX).max() ?? 0), height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(in: bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(in width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        return subviews.map { subview in
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            defer { origin.x += size.width + spacing; rowHeight = max(rowHeight, size.height) }
            return CGRect(origin: origin, size: size)
        }
    }
}

/// The preview that fades into the inspector, with the title over its lower edge.
struct BrowserInspectorHero: View {
    let title: String
    let url: URL?
    let expandLabel: String
    /// The picture fades out behind the author's line.
    var hasAuthor = false
    let onExpand: () -> Void
    @State private var width: CGFloat = 305

    /// Wider panels show a taller part.
    private var height: CGFloat { 226 + max(0, width - 305) * 0.5 }

    var body: some View {
        Color.clear
            .frame(height: height)
            .overlay(alignment: .top) {
                Color.clear.frame(height: height + (hasAuthor ? 60 : 0))
                    .overlay { BrowserThumbnail(url: url) }
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [BrowserPalette.background.opacity(0), BrowserPalette.background], startPoint: .top, endPoint: .bottom)
                            .frame(height: hasAuthor ? 150 : 100)
                    }
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { if url != nil { onExpand() } }
            .accessibilityElement()
            .accessibilityLabel(expandLabel)
            .accessibilityAddTraits(.isButton)
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.browser(17.5)).lineLimit(3)
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.bottom, 2)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct BrowserLargePreview: View {
    @ObservedObject var model: AppViewModel
    let title: String
    let url: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.browser(16)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            BrowserThumbnail(url: url, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button(model.L("common.close")) { dismiss() }
                    .buttonStyle(BrowserButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(minWidth: 540, idealWidth: 760, minHeight: 400, idealHeight: 600)
        .background(BrowserPalette.background).foregroundStyle(BrowserPalette.text)
    }
}

struct BrowserEmptyState: View {
    let symbol: BrowserSymbol
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            BrowserIcon(symbol, size: 34)
                .foregroundStyle(BrowserPalette.secondary)
            Text(title).font(.browserBold(14)).foregroundStyle(BrowserPalette.text)
            Text(message).font(.browser(14)).foregroundStyle(BrowserPalette.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 330)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BrowserSectionLabel: View {
    let title: String

    var body: some View {
        Text(title).font(.browser(12.6))
            .foregroundStyle(BrowserPalette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Takes clicks along the top edge of the window, where macOS keeps them for moving it.
struct TitleRowClicks: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) { view.action = action }

    final class ClickView: NSView {
        var action: () -> Void = {}
        private var isPressed = false
        private var monitor: Any?
        override var mouseDownCanMoveWindow: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.takes(event) == true ? nil : event
            }
        }

        private func takes(_ event: NSEvent) -> Bool {
            let isInside = event.window === window && window?.attachedSheet == nil && bounds.contains(convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseDown { isPressed = isInside; return isInside }
            defer { isPressed = false }
            if isPressed, isInside { action() }
            return isPressed
        }
    }
}

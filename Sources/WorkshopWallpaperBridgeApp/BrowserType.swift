import CoreText
import SwiftUI

/// The typefaces of the windows: Arial, with Noto Sans for Korean, and Font Awesome for symbols.
enum BrowserType {
    private static let isReady: Bool = {
        for name in ["fa-solid-900", "fa-brands-400", "NotoSansKR"] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return true
    }()

    static func text(_ size: CGFloat, isBold: Bool = false, korean koreanWeight: Int? = nil) -> Font {
        _ = isReady
        let weight = kCTFontVariationAttribute as String
        let korean = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute as String: "Noto Sans KR", weight: [0x7767_6874: koreanWeight ?? (isBold ? 700 : 400)]
        ] as CFDictionary)
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontNameAttribute: isBold ? "Arial-BoldMT" : "ArialMT", kCTFontCascadeListAttribute: [korean]
        ] as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
    }

    static func symbols(_ size: CGFloat, isBrand: Bool) -> Font {
        _ = isReady
        return .custom(isBrand ? "FontAwesome6Brands-Regular" : "FontAwesome6Free-Solid", fixedSize: size)
    }
}

extension Font {
    static func browser(_ size: CGFloat) -> Font { BrowserType.text(size) }
    /// Headings: Korean a little heavier, Latin as it is.
    static func browserHeading(_ size: CGFloat) -> Font { BrowserType.text(size, korean: 500) }
    static func browserBold(_ size: CGFloat) -> Font { BrowserType.text(size, isBold: true) }
}

enum BrowserSymbol: String {
    case image = "\u{f03e}", images = "\u{f302}", compass = "\u{f14e}", steam = "\u{f1b6}"
    case folder = "\u{f07c}", save = "\u{f0c7}", gears = "\u{f085}", gear = "\u{f013}", plus = "\u{2b}", minus = "\u{f068}"
    case trash = "\u{f1f8}", upload = "upload", download = "\u{f019}", tools = "\u{f7d9}", list = "\u{f0ae}", search = "\u{f002}"
    case display = "\u{f390}", caretDown = "\u{f0d7}", caretUp = "\u{f0d8}", caretRight = "\u{f0da}"
    case palette = "\u{f53f}", play = "\u{f04b}", flip = "\u{f0ec}", filters = "filters", reset = "\u{f2f1}"
    case trophy = "\u{f091}", warning = "\u{f071}", check = "\u{f00c}", bars = "\u{f0c9}", close = "\u{f00d}", info = "\u{f05a}"
    case heart = "\u{f004}", star = "\u{f005}", user = "\u{f007}", volume = "\u{f028}", muted = "\u{f6a9}", film = "\u{f008}"
    case previous = "\u{f053}", next = "\u{f054}", up = "\u{f077}", apple = "\u{f179}", question = "\u{3f}", edit = "\u{f044}"
    case sun = "\u{f185}", moon = "\u{f186}", drive = "\u{f0a0}", horizontal = "\u{f07e}", vertical = "\u{f07d}", number = "\u{23}"
    case radioOn = "\u{f192}", radioOff = "\u{f111}", zoom = "\u{f065}", open = "\u{f35d}", contrast = "\u{f042}", drop = "\u{f043}"
    case split = "\u{f0c4}", group = "\u{f247}", clone = "\u{f24d}", swap = "\u{f362}"
    case panel = "\u{f0db}", copy = "\u{f0c5}", identify = "\u{f2bb}", works = "\u{f500}", award = "\u{f559}"

    var isBrand: Bool { self == .steam || self == .apple }
}

struct BrowserIcon: View {
    let symbol: BrowserSymbol
    var size: CGFloat = 14

    init(_ symbol: BrowserSymbol, size: CGFloat = 14) { self.symbol = symbol; self.size = size }

    var body: some View {
        Group {
            switch symbol {
            case .filters: FiltersShape().stroke(lineWidth: size * 0.13).frame(width: size * 1.05, height: size)
            case .upload: UploadShape().fill().frame(width: size, height: size)
            default: Text(verbatim: symbol.rawValue).font(BrowserType.symbols(size, isBrand: symbol.isBrand))
            }
        }
        .accessibilityHidden(true)
    }
}

extension Text {
    /// `**Words**` stand out and `{approved}` is the trophy.
    init(emphasized text: String) {
        self = text.components(separatedBy: "**").enumerated().reduce(Text(verbatim: "")) { whole, part in
            let font = part.offset.isMultiple(of: 2) ? Font.browser(14) : .browserBold(14)
            let pieces = part.element.components(separatedBy: "{approved}")
            return pieces.dropFirst().reduce(whole + Text(verbatim: pieces[0]).font(font)) {
                $0 + Text(verbatim: BrowserSymbol.trophy.rawValue).font(BrowserType.symbols(14, isBrand: false)).foregroundColor(BrowserPalette.approved) + Text(verbatim: $1).font(font)
            }
        }
    }
}

/// Three rings that meet.
private struct FiltersShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.height * 0.22
        return [(0.5, 0.29), (0.27, 0.68), (0.73, 0.68)].reduce(into: Path()) { path, center in
            path.addEllipse(in: CGRect(x: rect.width * center.0 - radius, y: rect.height * center.1 - radius, width: radius * 2, height: radius * 2))
        }
    }
}

/// An arrow rising from a tray.
private struct UploadShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines([(0.5, 0), (0.88, 0.4), (0.65, 0.4), (0.65, 0.62), (0.35, 0.62), (0.35, 0.4), (0.12, 0.4)].map {
            CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1)
        })
        path.closeSubpath()
        path.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY + rect.height * 0.7, width: rect.width, height: rect.height * 0.28),
                            cornerSize: CGSize(width: rect.width * 0.06, height: rect.width * 0.06))
        return path
    }
}

/// A symbol and its text as far apart as a space would set them.
struct BrowserLabel: View {
    let title: String
    let symbol: BrowserSymbol
    var spacing: CGFloat = 4
    var size: CGFloat = 14
    @Environment(\.showsLabelTitles) private var showsTitles

    init(_ title: String, _ symbol: BrowserSymbol, spacing: CGFloat = 4, size: CGFloat = 14) {
        self.title = title; self.symbol = symbol; self.spacing = spacing; self.size = size
    }

    var body: some View {
        HStack(spacing: spacing) {
            BrowserIcon(symbol, size: size)
            if showsTitles { Text(title) }
        }
        .accessibilityElement().accessibilityLabel(title)
    }
}

extension EnvironmentValues {
    @Entry var showsLabelTitles = true
}

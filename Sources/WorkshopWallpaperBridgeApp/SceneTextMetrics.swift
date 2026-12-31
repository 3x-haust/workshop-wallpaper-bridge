import CoreText
import Foundation

/// Fonts stay in memory; scripts can measure text but cannot open font paths.
final class SceneTextMetrics {
    struct Style {
        let font: CTFont
        let padding: Double
        let maximumWidth: Double?
    }
    private(set) var styles: [Int: Style] = [:]
    private var fonts: [String: CGFont] = [:]
    /// Texts whose look scripts can change, as the built-in engine draws them.
    private var live: Set<Int> = []
    private var last: [Int: (key: String, size: [Double])] = [:]

    func configure(_ configuration: [String: Any]) {
        styles = [:]; fonts = [:]; live = []; last = [:]
        var totalBytes = 0
        for (path, encoded) in configuration["fonts"] as? [String: String] ?? [:] {
            guard let data = Data(base64Encoded: encoded) else { continue }
            totalBytes += data.count
            guard totalBytes <= Self.fontLimit, let provider = CGDataProvider(data: data as CFData), let font = CGFont(provider) else { continue }
            fonts[path] = font
        }
        for layer in configuration["layers"] as? [[String: Any]] ?? [] {
            guard let id = layer["id"] as? Int, let metrics = layer["textMetrics"] as? [String: Any], metrics["fontSize"] != nil else { continue }
            let size = min(1024, max(1, metrics["fontSize"] as? Double ?? 16))
            let font: CTFont
            if let path = metrics["fontPath"] as? String, let packed = fonts[path] {
                font = CTFontCreateWithGraphicsFont(packed, size, nil, nil)
            } else {
                font = CTFontCreateUIFontForLanguage(.system, size, nil)!
            }
            styles[id] = Style(font: font, padding: min(256, max(0, metrics["padding"] as? Double ?? 0)),
                               maximumWidth: metrics["maximumWidth"] as? Double)
        }
    }

    static let fontLimit = 16 * 1024 * 1024

    func prepare(id: Int) { live.insert(id) }

    /// The size of a text whose layer is described by `json`.
    func measure(id: Int, json: String) -> [Double]? {
        if let last = last[id], last.key == json { return last.size }
        guard json.utf8.count <= 262_144, let values = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        let text = values["text"] as? String ?? ""
        guard live.contains(id) else { return measure(id: id, text: text) }
        let place = SceneEngineText(values: values) { [fonts] in fonts[$0] }.place(text), found = [place.size.x, place.size.y, place.middle.x, place.middle.y]
        last[id] = (json, found)
        return found
    }

    func measure(id: Int, text: String) -> [Double]? {
        guard let style = styles[id], text.utf8.count <= 65_536 else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): style.font]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil) + style.padding * 2
        let height = CTFontGetAscent(style.font) + CTFontGetDescent(style.font) + style.padding * 2
        return [min(max(1, width), style.maximumWidth ?? 1e7), max(1, height)]
    }
}

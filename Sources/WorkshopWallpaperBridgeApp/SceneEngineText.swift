import CoreText
import Foundation
import simd

/// How a text layer of a scene looks, and how large it becomes. The engine draws with it and the script worker measures with it.
struct SceneEngineText {
    var font: CTFont
    /// Empty space around the letters.
    var padding = SIMD2<Double>()
    /// Between two letters and between two lines, beside what the font wants.
    var spacing = SIMD2<Double>()
    /// Above and below the line the letters stand on, and from one such line to the next.
    private var lines: (ascent: Double, descent: Double, height: Double)
    private let shapes: SceneEngineLetterShapes
    /// The letters it has used so far: plain ones, distances and colourful ones.
    let sheets = [SceneEngineLetterSheet(.cover), SceneEngineLetterSheet(.field), SceneEngineLetterSheet(.colors)]
    /// Letters kept as distances from their edge.
    private(set) var staysSharp = false
    var maximumWidth: Double?
    var maximumRows: Int?
    var usesEllipsis = false, isJustified = false
    var horizontal = "center", vertical = "center"
    var background: SIMD3<Double>?
    var outline: (width: Double, color: SIMD3<Double>)?
    var blur = 0.0
    var shadow: (blur: Double, offset: SIMD2<Double>, color: SIMD3<Double>, opacity: Double)?

    /// What a layer can say about it; a change of any of them makes another look.
    static let keys: Set<String> = [
        "font", "msdf", "pointsize", "padding", "spacing", "limitwidth", "maxwidth", "limitrows", "maxrows", "limituseellipsis", "blockalign", "horizontalalign", "verticalalign", "opaquebackground",
        "backgroundcolor", "backgroundbrightness", "outline", "outlinethickness", "outlinecolor", "blur", "blursize", "dropshadow", "dropshadowsize", "dropshadowopacity", "dropshadowcolor", "dropshadowoffset"
    ]

    /// `values` as the scene's file or a script gives them; `packed` finds the fonts that come with the scene.
    init(values: [String: Any], isDeep: Bool = false, shapes: SceneEngineLetterShapes = .init(), packed: (String) -> CGFont?) {
        self.shapes = shapes
        func numbers(_ key: String, _ count: Int, _ fallback: Double) -> [Double] {
            let given = SceneEngineValue.numbers(values[key])
            return given.count == count ? given : [Double](repeating: given.count == 1 ? given[0] : fallback, count: count)
        }
        func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue.numbers(values[key]).first ?? fallback }
        func isOn(_ key: String) -> Bool { SceneEngineValue.bool(values[key], user: [:], fallback: false) }
        func color(_ key: String) -> SIMD3<Double> { let parts = numbers(key, 3, 0); return SIMD3(parts[0], parts[1], parts[2]) }
        func pair(_ key: String) -> SIMD2<Double> { let parts = numbers(key, 2, 0); return SIMD2(parts[0], parts[1]) }
        // Letters are cut for a print of 300 dots an inch.
        let pixels = min(256, max(1, number("pointsize", 32))) * 300 / 72, path = values["font"] as? String ?? ""
        if let font = packed(path) { self.font = CTFontCreateWithGraphicsFont(font, pixels, nil, nil) }
        else { font = Self.system(path, pixels) }
        lines = Self.lineMetrics(font)
        padding = simd_clamp(values["padding"] == nil ? SIMD2(32, 32) : pair("padding"), .zero, SIMD2(repeating: 512))
        spacing = pair("spacing")
        if isOn("limitwidth") { maximumWidth = min(16_384, max(1, number("maxwidth", 500))) }
        if isOn("limitrows") { maximumRows = min(64, max(1, Int(number("maxrows", 1)))) }
        usesEllipsis = isOn("limituseellipsis"); isJustified = isOn("blockalign") && maximumWidth != nil
        horizontal = values["horizontalalign"] as? String ?? "center"; vertical = values["verticalalign"] as? String ?? "center"
        if isOn("opaquebackground") { background = color("backgroundcolor") * (isDeep ? number("backgroundbrightness", 1) : 1) }
        if isOn("outline") { outline = (min(256, max(1, number("outlinethickness", 4))), color("outlinecolor")) }
        if isOn("blur") { blur = min(256, max(0.01, number("blursize", 6))) }
        if isOn("dropshadow") {
            shadow = (min(256, max(0.01, number("dropshadowsize", 6))), values["dropshadowoffset"] == nil ? SIMD2(4, 4) : pair("dropshadowoffset"), color("dropshadowcolor"), min(1, max(0, number("dropshadowopacity", 1))))
        }
        staysSharp = isOn("msdf") || outline != nil || blur > 0 || shadow != nil
    }

    /// The fonts a scene may ask the system for, or what comes closest here.
    private static func system(_ name: String, _ size: Double) -> CTFont {
        let names = switch name {
        case "systemfont_calibri": ["Calibri", "Carlito"]
        case "systemfont_cambria": ["Cambria", "Caladea", "TimesNewRomanPSMT"]
        case "systemfont_consolas": ["Consolas", "Menlo-Regular"]
        case "systemfont_comicsans": ["ComicSansMS"]
        case "systemfont_sansserif": ["MicrosoftSansSerif"]
        case "systemfont_segoe": ["SegoeUI", "HelveticaNeue"]
        case "systemfont_verdana": ["Verdana"]
        default: [String]()
        }
        for name in names {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            if CTFontCopyPostScriptName(font) as String == name { return font }
        }
        return CTFontCreateWithName("ArialMT" as CFString, size, nil)
    }

    /// What the font itself says about its lines, in whole pixels.
    private static func lineMetrics(_ font: CTFont) -> (ascent: Double, descent: Double, height: Double) {
        func table(_ name: UInt32) -> Data? { CTFontCopyTable(font, name, []) as Data? }
        func number(_ data: Data?, _ offset: Int) -> Double {
            guard let data, data.count >= offset + 2 else { return 0 }
            return Double(Int16(bitPattern: UInt16(data[data.startIndex + offset]) << 8 | UInt16(data[data.startIndex + offset + 1])))
        }
        let own = table(0x6868_6561), more = table(0x4F53_2F32), scale = CTFontGetSize(font) / Double(max(1, CTFontGetUnitsPerEm(font)))
        var ascent = number(own, 4), descent = number(own, 6), gap = number(own, 8)
        if Int(number(more, 62)) & 0x80 != 0 || ascent == 0 && descent == 0 {
            let given = (number(more, 68), number(more, 70), number(more, 72))
            if given.0 != 0 || given.1 != 0 { (ascent, descent, gap) = given } else if more != nil, ascent == 0, descent == 0 { (ascent, descent, gap) = (number(more, 74), -number(more, 76), 0) }
        }
        guard ascent != 0 || descent != 0 else { return (ceil(CTFontGetAscent(font)), -ceil(CTFontGetDescent(font)), (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)).rounded()) }
        // Sizes are kept in 64ths of a pixel first.
        func fine(_ value: Double) -> Double { (value * scale * 64).rounded() / 64 }
        return (ceil(fine(ascent)), floor(fine(descent)), floor(fine(ascent - descent + gap) + 0.5))
    }

    private struct Letter { let glyph: CGGlyph, font: CTFont; var x: Double; let y: Double; let index: Int; var advance: Double; let box: CGRect; let drawn: SceneEngineLetterFace.Glyph?; var group = 0, word = 0 }
    private struct Row { var letters: [Letter], left: Double, right: Double }
    private struct Layout { let rows: [Row], left: Double, right: Double, bottom: Double, top: Double, middle: SIMD2<Double>; var width: Double { max(1, right - left) }; var height: Double { max(1, top - bottom) } }

    /// The letters of a text in one long row. They stand on whole pixels.
    private func letters(_ text: String) -> [Letter] {
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        var output: [Letter] = [], pen = 0.0
        for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))) as! [CTRun] {
            let count = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: 0)
            guard count > 0, let own = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { continue }
            var font = own as! CTFont, larger = 1.0
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count), advances = [CGSize](repeating: .zero, count: count), indices = [CFIndex](repeating: 0, count: count)
            if CTFontCopyPostScriptName(font) != CTFontCopyPostScriptName(self.font) {
                // East Asian letters of other systems fill their whole square.
                var wide: [UniChar] = Array("가漢".utf16), found = [CGGlyph](repeating: 0, count: 2), widths = [CGSize](repeating: .zero, count: 2)
                if CTFontGetGlyphsForCharacters(font, &wide, &found, 2) || found[0] != 0 || found[1] != 0 {
                    CTFontGetAdvancesForGlyphs(font, .default, found, &widths, 2)
                    let width = found[1] != 0 ? widths[1].width : widths[0].width, size = CTFontGetSize(font)
                    if width > size * 0.7, width < size { larger = size / width; font = CTFontCreateCopyWithAttributes(font, size * larger, nil, nil) }
                }
            }
            CTRunGetGlyphs(run, all, &glyphs); CTRunGetPositions(run, all, &places); CTRunGetAdvances(run, all, &advances); CTRunGetStringIndices(run, all, &indices)
            if larger != 1 { for index in 0..<count { places[index].x *= larger; places[index].y *= larger; advances[index].width *= larger } }
            var boxes = [CGRect](repeating: .zero, count: count)
            CTFontGetBoundingRectsForGlyphs(font, .default, glyphs, &boxes, count)
            let face = SceneEngineLetterFace.of(font), points = CTFontGetSize(font) * 72 / 300
            var expected = places[0].x
            for index in 0..<count {
                // The font may move a letter away from the pen.
                let shift = floor(places[index].x - expected + 0.001), box = boxes[index].isEmpty || boxes[index].isNull ? .zero : boxes[index]
                expected += advances[index].width
                let drawn = face?.glyph(glyphs[index], points: points, isOutline: staysSharp)
                let whole = drawn.map { CGRect(x: $0.left, y: $0.bottom, width: $0.width, height: $0.height) }
                    ?? CGRect(x: floor(box.minX), y: floor(box.minY), width: ceil(box.maxX) - floor(box.minX), height: ceil(box.maxY) - floor(box.minY))
                let advance = floor(advances[index].width + 0.001) + spacing.x
                output.append(Letter(glyph: glyphs[index], font: font, x: pen + shift, y: floor(places[index].y + 0.001), index: indices[index], advance: advance, box: whole, drawn: drawn))
                pen += advance
            }
        }
        return output
    }

    private static let blanks: Set<unichar> = [9, 13, 32]

    private func layout(_ value: String) -> Layout {
        let maximumRows = maximumRows ?? 256
        var rows: [Row] = []
        func row(_ letters: [Letter], _ text: NSString, breaks: Bool) -> Row {
            var letters = letters, left = 0.0, right = 0.0, pen = 0.0
            for letter in letters { left = min(left, letter.x + letter.box.minX); right = max(right, letter.x + letter.box.maxX) }
            if breaks, isJustified, let maximumWidth {
                let blanks = letters.filter { $0.index < text.length && Self.blanks.contains(text.character(at: $0.index)) }.count
                if blanks > 0 {
                    let more = (maximumWidth - (right - left)) / Double(blanks)
                    for index in letters.indices {
                        letters[index].x += pen
                        if letters[index].index < text.length, Self.blanks.contains(text.character(at: letters[index].index)) { pen += more }
                    }
                    right = left + maximumWidth
                }
            }
            for index in letters.indices where letters[index].index < text.length {
                let place = letters[index].index
                letters[index].group = text.rangeOfComposedCharacterSequence(at: place).location
                // Every blank is a word of its own.
                func isBlank(_ place: Int) -> Bool { UnicodeScalar(text.character(at: place)).map { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) } ?? false }
                var start = place
                while start > 0, !isBlank(start), !isBlank(start - 1) { start -= 1 }
                letters[index].word = start
            }
            return Row(letters: letters, left: left, right: right)
        }
        paragraphs: for paragraph in value.prefix(8192).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").prefix(256) {
            var rest = paragraph as NSString
            while true {
                let letters = letters(rest as String)
                guard let maximumWidth, let over = letters.indices.first(where: { $0 > 0 && letters[$0].x + letters[$0].box.maxX > maximumWidth
                    && !Self.blanks.contains(rest.character(at: min(letters[$0].index, rest.length - 1))) }) else {
                    rows.append(row(letters, rest, breaks: false))
                    break
                }
                var end = letters[over].index
                if rows.count + 1 >= maximumRows {
                    // No room for another row.
                    if usesEllipsis {
                        var kept = rest.substring(to: end)
                        while true {
                            while let last = kept.utf16.last, Self.blanks.contains(last) { kept.removeLast() }
                            let shown = self.letters(kept + "…")
                            // Too narrow even for one letter and the dots, the letter stays alone.
                            if kept.count <= 1, !shown.allSatisfy({ $0.x + $0.box.maxX <= maximumWidth }) { rows.append(row(Array(letters[..<over]), rest, breaks: false)); break }
                            if kept.isEmpty || shown.allSatisfy({ $0.x + $0.box.maxX <= maximumWidth }) { rows.append(row(shown, (kept + "…") as NSString, breaks: false)); break }
                            kept.removeLast()
                        }
                    } else {
                        rows.append(row(Array(letters[..<over]), rest, breaks: false))
                    }
                    break paragraphs
                }
                if let blank = (1..<max(1, end)).reversed().first(where: { Self.blanks.contains(rest.character(at: $0)) }) { end = blank }
                end = max(1, rest.rangeOfComposedCharacterSequence(at: end).location)
                let line = rest.substring(to: end)
                rows.append(row(self.letters(line), line as NSString, breaks: true))
                var start = end
                while start < rest.length, Self.blanks.contains(rest.character(at: start)) { start += 1 }
                rest = rest.substring(from: start) as NSString
                if rest.length == 0 { break }
                if rows.count >= maximumRows { break paragraphs }
            }
            if rows.count >= maximumRows { break }
        }
        let height = lineHeight, count = Double(rows.count)
        var top = lines.ascent, bottom = min(0, lines.ascent - count * height)
        for (index, row) in rows.enumerated() {
            for letter in row.letters { top = max(top, letter.y + letter.box.maxY - Double(index) * height); bottom = min(bottom, letter.y + letter.box.minY - Double(index) * height) }
        }
        let left = rows.map(\.left).min() ?? 0, right = rows.map(\.right).max() ?? 0, widest = rows.map { $0.right - $0.left }.max() ?? 0
        for index in rows.indices where horizontal != "left" {
            let free = widest - (rows[index].right - rows[index].left), shift = horizontal == "right" ? free : free / 2
            for letter in rows[index].letters.indices { rows[index].letters[letter].x += shift }
        }
        let half = (right - left) / 2, line = switch vertical { case "top": lines.ascent; case "bottom": lines.descent - (count - 1) * height; default: (lines.ascent - (count - 1) * height) / 2 }
        return Layout(rows: rows, left: left, right: right, bottom: bottom, top: top, middle: SIMD2(horizontal == "left" ? half : horizontal == "right" ? -half : 0, (top + bottom) / 2 - line))
    }

    /// The size of the layer, as scripts read it.
    /// How large a text is and where its middle lies beside its origin, as scripts see it.
    func place(_ value: String) -> (size: SIMD2<Double>, middle: SIMD2<Double>) {
        let edge = background == nil ? SIMD2<Double>() : padding * 2
        guard !value.isEmpty else { return (SIMD2(2, 2) + edge, .zero) }
        let layout = layout(value)
        return (SIMD2(layout.width, layout.height) + edge, layout.middle)
    }
    func size(_ value: String) -> SIMD2<Double> { let layout = layout(value); return value.isEmpty ? SIMD2(2, 2) + padding * 2 : SIMD2(layout.width, layout.height) + padding * 2 }

    /// A text ready to be drawn: every letter is a rectangle of its own with its part of a sheet.
    struct Drawing {
        /// The size of the layer with its padding, and how far its middle lies from the layer's origin.
        let size: SIMD2<Double>, middle: SIMD2<Double>
        /// For each sheet the corners of all its letters as one strip, and the same for shadows that lie apart.
        fileprivate(set) var corners: [[Float]] = [[], [], []], shadows: [Float] = []
        fileprivate var shadowsApart = false
        var isEmpty: Bool { corners.allSatisfy(\.isEmpty) }
    }

    /// Where a letter's pen stands and the way its line runs.
    private typealias Place = (letter: Letter, pen: SIMD2<Double>, turn: SIMD2<Double>)

    func draw(_ value: String) -> Drawing {
        guard !value.isEmpty else { return Drawing(size: SIMD2(2, 2) + padding * 2, middle: .zero) }
        let layout = layout(value), size = SIMD2(layout.width, layout.height) + padding * 2, corner = layout.middle - SIMD2(layout.width, layout.height) / 2 - SIMD2(layout.left, layout.bottom)
        var output = Drawing(size: size, middle: layout.middle)
        let places = layout.rows.enumerated().flatMap { index, row in row.letters.map { Place($0, corner + SIMD2($0.x, $0.y - Double(index) * lineHeight), SIMD2(1, 0)) } }
        fill(&output, places)
        return output
    }

    private func fill(_ output: inout Drawing, _ places: [Place]) {
        var wanted: [[String: () -> (width: Int, height: Int, dots: [UInt8])?]] = [[:], [:], [:]], names: [(sheet: Int, key: String)] = []
        // Neighbours mostly share their font.
        var known: (font: CTFont, name: String)?
        for (letter, _, _) in places {
            if known.map({ $0.font !== letter.font }) ?? true { known = (letter.font, CTFontCopyPostScriptName(letter.font) as String) }
            let name = known!.name, key = "\(name)|\(CTFontGetSize(letter.font))|\(letter.glyph)"
            let isColourful = letter.drawn == nil && CTFontGetSymbolicTraits(letter.font).contains(.traitColorGlyphs), sheet = isColourful ? 2 : staysSharp ? 1 : 0
            names.append((sheet, key))
            if !letter.box.isEmpty, sheets[sheet].cell(key) == nil, wanted[sheet][key] == nil { 
                let shared = "\(name)|\(letter.glyph)"
                wanted[sheet][key] = { [shapes] in sheet == 1 ? shapes.shape(shared) { Self.dots(letter, .field) } : Self.dots(letter, sheet == 2 ? .colors : .cover) }
            }
        }
        for (sheet, letters) in zip(sheets, wanted) where !letters.isEmpty { sheet.add(letters) }
        for ((letter, pen, turn), (sheet, key)) in zip(places, names) where !letter.box.isEmpty {
            guard let cell = sheets[sheet].cell(key) else { continue }
            // The distances around a letter reach further than its box.
            let edge = sheet == 1 ? CTFontGetSize(letter.font).rounded() * Double(SceneEngineLetterSheet.reach) / SceneEngineLetterSheet.points : 0
            let low = SIMD2(letter.box.minX, letter.box.minY) - edge, high = SIMD2(letter.box.maxX, letter.box.maxY) + edge
            let whole = SIMD2(Double(sheets[sheet].width), Double(sheets[sheet].height))
            let from = SIMD2(Double(cell.x), Double(cell.y + cell.height)) / whole, to = SIMD2(Double(cell.x + cell.width), Double(cell.y)) / whole
            func add(_ corners: inout [Float], _ pen: SIMD2<Double>) {
                func corner(_ x: Double, _ y: Double, _ u: Double, _ v: Double) -> [Float] {
                    let across = pen.x + turn.x * x - turn.y * y, up = pen.y + turn.y * x + turn.x * y
                    return [Float(across), Float(up), 0, Float(u), Float(v)]
                }
                let own = [corner(low.x, low.y, from.x, from.y), corner(high.x, low.y, to.x, from.y), corner(low.x, high.y, from.x, to.y), corner(high.x, high.y, to.x, to.y)]
                // Between two letters the strip has no width.
                if !corners.isEmpty { let last = Array(corners.suffix(5)); corners += last; corners += own[0] }
                for corner in own { corners += corner }
            }
            add(&output.corners[sheet], pen)
            if output.shadowsApart, sheet == 1, let shadow {
                let most = CTFontGetSize(letter.font) * 6 / SceneEngineLetterSheet.points
                add(&output.shadows, pen + SIMD2(min(shadow.offset.x, most), -min(shadow.offset.y, most)))
            }
        }
    }

    /// The picture of one letter as its sheet keeps it.
    private static func dots(_ letter: Letter, _ kind: SceneEngineLetterSheet.Kind) -> (width: Int, height: Int, dots: [UInt8])? {
        let width = Int(letter.box.width), height = Int(letter.box.height), left = Int(letter.box.minX), bottom = Int(letter.box.minY)
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { return nil }
        if kind == .field {
            let steps = letter.drawn?.steps ?? CTFontCreatePathForGlyph(letter.font, letter.glyph, nil).map(Self.steps) ?? []
            return SceneEngineLetterSheet.field(steps, left: left, bottom: bottom, width: width, height: height, size: Int(CTFontGetSize(letter.font).rounded()))
        }
        if let drawn = letter.drawn { return (width, height, drawn.cover) }
        let isColourful = kind == .colors, parts = isColourful ? 4 : 1
        var dots = [UInt8](repeating: 0, count: width * height * parts)
        let isDone = dots.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * parts, space: isColourful ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: (isColourful ? CGImageAlphaInfo.premultipliedLast : .none).rawValue) else { return false }
            context.setShouldSmoothFonts(false)
            context.setFillColor(gray: 1, alpha: 1)
            var glyph = letter.glyph, place = CGPoint(x: -left, y: -bottom)
            CTFontDrawGlyphs(letter.font, &glyph, &place, 1, context)
            return true
        }
        if isColourful {
            for place in stride(from: 0, to: dots.count, by: 4) where dots[place + 3] > 0 { for part in place..<place + 3 { dots[part] = UInt8(min(255, Int(dots[part]) * 255 / Int(dots[place + 3]))) } }
        }
        return isDone ? (width, height, dots) : nil
    }

    private static func steps(_ path: CGPath) -> [Double] {
        var output: [Double] = [], start = CGPoint.zero
        path.applyWithBlock { element in
            let points = element.pointee.points
            func add(_ kind: Double, _ count: Int) { output.append(kind); for index in 0..<count { output += [points[index].x, points[index].y] } }
            switch element.pointee.type {
            case .moveToPoint: start = points[0]; add(0, 1)
            case .addLineToPoint: add(1, 1)
            case .addQuadCurveToPoint: add(2, 2)
            case .addCurveToPoint: add(3, 3)
            default: output += [1, start.x, start.y]
            }
        }
        return output
    }

    /// What the letters' shader has to know about outline, blur and shadow, in dots of the distances' sheet.
    var numbers: [[Float]] {
        let points = SceneEngineLetterSheet.points / CTFontGetSize(font), soft = min(6, blur * points), offset = shadow.map { simd_min($0.offset * points, SIMD2(6, 6)) } ?? .zero
        let rim = outline.map { max(0, min($0.width * points, 5.1, 5.1 - soft)) } ?? 0, rimColor = outline?.color ?? .zero, shade = shadow?.color ?? .zero
        let blurred: Double = min(6, (shadow?.blur ?? 0) * points), opacity: Double = shadow?.opacity ?? 0
        return [SIMD4<Double>(Double(SceneEngineLetterSheet.reach * 2), rim, soft, blurred).floats,
                rimColor.floats + [Float(offset.x)], shade.floats + [Float(offset.y)], [Float(opacity), 0, 0, 0]]
    }

    private var lineHeight: Double { max(1, lines.height + spacing.y) }

    /// The letters or words of a text, each standing upright on a path or turned with it. The picture lies where the path does.
    func draw(_ value: String, along given: SceneEngineLetterPath) -> Drawing {
        let layout = layout(value), path = given.path, bend = given.bend, whole = path.length
        let far = shadow.map { max(abs($0.offset.x), abs($0.offset.y)) + $0.blur } ?? 0
        let tall = abs(lines.ascent) + abs(lines.descent) + lineHeight * Double(max(0, layout.rows.count - 1))
        let widest = layout.rows.flatMap { $0.letters }.map { Double($0.box.width) }.max() ?? 0
        let margin = tall + widest + far + blur + (outline?.width ?? 0) + 2
        var low = SIMD2(Double.infinity, .infinity), high = -low
        for sample in path.samples { let place = SIMD2(sample.position.x, sample.position.y); low = simd_min(low, place); high = simd_max(high, place) }
        guard low.x.isFinite, high.x.isFinite else { return Drawing(size: SIMD2(2, 2), middle: .zero) }
        low -= padding + margin; high += padding + margin
        if background != nil {
            let half = SIMD2(layout.width, layout.height) / 2 + padding
            low = simd_min(low, layout.middle - half); high = simd_max(high, layout.middle + half)
        }
        let middle = (low + high) / 2, size = simd_clamp(high - low, SIMD2(2, 2), SIMD2(8192, 8192))
        var output = Drawing(size: size, middle: middle)
        let progress = bend.progress
        let isShown = whole > 0 && (path.isClosed || !(!bend.alignsStart && progress <= 0 || !bend.alignsEnd && progress >= 1))
        guard isShown, !value.isEmpty else { return output }
        var places: [Place] = []
        // All of it has one length, whichever line is the longest.
        var groups: [(line: Double, letters: [Letter], from: Double, to: Double)] = []
        for (index, row) in layout.rows.enumerated() {
            let parts = Dictionary(grouping: row.letters) { (letter: Letter) -> Int in bend.fit == .words ? letter.word : letter.group }
            for key in parts.keys.sorted() {
                let letters = parts[key]!, ends = letters.flatMap { [$0.x, $0.x + $0.advance] }
                groups.append((-Double(index) * lineHeight, letters, ends.min()!, ends.max()!))
            }
        }
        let left = groups.map { $0.from }.min() ?? 0, right = groups.map { $0.to }.max() ?? 0
        let shift = path.range(progress, right - left, alignsStart: bend.alignsStart, alignsEnd: bend.alignsEnd).0 - left
        let lift = switch vertical { case "top": -lines.ascent; case "bottom": 0.0; default: -(lines.ascent - Double(layout.rows.count - 1) * lineHeight) / 2 }
        for group in groups where group.to >= group.from && (path.isClosed || group.from + shift >= 0 && group.to + shift <= whole) {
            let center = (group.from + group.to) / 2, there = path.at((center + shift) / whole), way = SIMD2(there.way.x, there.way.y)
            let up = SIMD2(-way.y, way.x), turn = bend.turns ? way : SIMD2(1, 0)
            let foot = SIMD2(there.position.x, there.position.y) + up * group.line
            for letter in group.letters {
                let x = letter.x - center, y = letter.y + lift
                let own = SIMD2(turn.x * x - turn.y * y, turn.y * x + turn.x * y)
                places.append((letter, foot + own, turn))
            }
        }
        output.shadowsApart = shadow != nil
        fill(&output, places)
        return output
    }
}

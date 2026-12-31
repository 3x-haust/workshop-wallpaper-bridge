import Foundation

/// Spells out what the engine's shader language leaves unsaid and GLSL insists on: longer values are cut to shorter ones,
/// numbers stand in for whole vectors, whole numbers and conditions change into each other.
/// Only used for a shader that the graphics driver has turned down.
struct SceneEngineShaderTypes {
    private struct Failure: Error {}

    static func spelledOut(_ source: String) -> String? {
        guard source.utf8.count < 1_000_000, source.utf8.count > 0 else { return nil }
        var settler = Settler()
        guard let plain = try? settler.settle(source) else { return nil }
        // Names that only GLSL keeps for itself.
        var parser = Parser(tokens: tokens(plain).map { $0.kind == .name && reserved.contains($0.text) ? Token(kind: .name, text: $0.text + "_") : $0 })
        guard let text = try? parser.translate() else { return nil }
        return "#version 410 core\n" + text
    }

    private static let reserved: Set<String> = ["input", "output", "filter", "common", "partition", "active", "half", "fixed", "asm", "class", "union", "enum", "typedef", "template", "this", "goto", "inline",
                                                "noinline", "public", "extern", "external", "interface", "long", "short", "superp", "cast", "using", "resource", "patch", "sample", "subroutine", "namespace", "sizeof"]

    // MARK: Words

    enum Kind { case name, number, sign, end }
    struct Token { var kind: Kind, text: String }

    private static let signs3 = ["<<=", ">>="], signs2 = ["==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=", "%=", "++", "--", "<<", ">>", "^^", "&=", "|=", "^=", "##"]

    static func tokens(_ text: String) -> [Token] {
        let bytes = Array(text.utf8)
        var output: [Token] = [], index = 0
        func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }
        func isLetter(_ byte: UInt8) -> Bool { byte >= 65 && byte <= 90 || byte >= 97 && byte <= 122 || byte == 95 }
        func word(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        while index < bytes.count {
            let byte = bytes[index], start = index
            if byte <= 32 || byte >= 128 { index += 1; continue }
            if isLetter(byte) {
                while index < bytes.count, isLetter(bytes[index]) || isDigit(bytes[index]) { index += 1 }
                output.append(Token(kind: .name, text: word(start..<index)))
            } else if isDigit(byte) || byte == 46 && index + 1 < bytes.count && isDigit(bytes[index + 1]) {
                while index < bytes.count, isDigit(bytes[index]) || isLetter(bytes[index]) || bytes[index] == 46
                        || (bytes[index] == 43 || bytes[index] == 45) && (bytes[index - 1] == 101 || bytes[index - 1] == 69) && !word(start..<index).hasPrefix("0x") { index += 1 }
                output.append(Token(kind: .number, text: word(start..<index)))
            } else {
                var length = 1
                if index + 2 < bytes.count, signs3.contains(word(index..<index + 3)) { length = 3 } else if index + 1 < bytes.count, signs2.contains(word(index..<index + 2)) { length = 2 }
                index += length
                output.append(Token(kind: .sign, text: word(start..<index)))
            }
        }
        return output
    }

    // MARK: Switches and shorthands

    /// Settles every `#if` and writes out every `#define`.
    private struct Settler {
        private struct Macro { let parameters: [String]?, body: [Token] }
        private var macros: [String: Macro] = [:], budget = 400_000

        mutating func settle(_ source: String) throws -> String {
            let joined = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\\\n", with: " ")
                .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: " ", options: .regularExpression)
            var output = "", stack: [(isOn: Bool, wasOn: Bool)] = [], waiting: [Token] = []
            func isOn() -> Bool { stack.allSatisfy(\.isOn) }
            func flush(_ settler: inout Settler) throws {
                guard !waiting.isEmpty else { return }
                let text = try settler.expand(waiting, hiding: [])
                output += text.map(\.text).joined(separator: " ") + "\n"
                waiting = []
            }
            for raw in joined.split(separator: "\n") {
                let line = raw.range(of: "//").map { String(raw[..<$0.lowerBound]) } ?? String(raw), words = line.trimmingCharacters(in: .whitespaces)
                guard words.hasPrefix("#") else { if isOn() { waiting += tokens(line) }; continue }
                let parts = tokens(String(words.dropFirst())), name = parts.first?.text ?? "", rest = Array(parts.dropFirst())
                switch name {
                case "if": let value = isOn() ? try condition(rest) : false; stack.append((value, value))
                case "ifdef": let value = isOn() && macros[rest.first?.text ?? ""] != nil; stack.append((value, value))
                case "ifndef": let value = isOn() && macros[rest.first?.text ?? ""] == nil; stack.append((value, value))
                case "elif":
                    guard let last = stack.popLast() else { continue }
                    let value = !last.wasOn && isOn() ? try condition(rest) : false
                    stack.append((value, last.wasOn || value))
                case "else": if let last = stack.popLast() { stack.append((!last.wasOn, true)) }
                case "endif": _ = stack.popLast()
                case "define" where isOn():
                    try flush(&self)
                    guard let key = rest.first?.text else { continue }
                    var body = Array(rest.dropFirst()), parameters: [String]?
                    // Only a bracket that touches the name opens a list of parameters.
                    if words.range(of: #"^#\s*define\s+\w+\("#, options: .regularExpression) != nil, let end = body.firstIndex(where: { $0.text == ")" }) {
                        parameters = body[1..<end].filter { $0.text != "," }.map(\.text)
                        body = Array(body[(end + 1)...])
                    }
                    macros[key] = Macro(parameters: parameters, body: body)
                case "undef" where isOn():
                    try flush(&self)
                    if let key = rest.first?.text { macros[key] = nil }
                default: continue
                }
            }
            try flush(&self)
            return output
        }

        private mutating func expand(_ input: [Token], hiding: Set<String>) throws -> [Token] {
            var output: [Token] = [], index = 0
            while index < input.count {
                budget -= 1
                guard budget > 0 else { throw Failure() }
                let token = input[index]
                index += 1
                guard token.kind == .name, !hiding.contains(token.text), let macro = macros[token.text], output.last?.text != "." else { output.append(token); continue }
                var body = macro.body
                if let parameters = macro.parameters {
                    guard index < input.count, input[index].text == "(" else { output.append(token); continue }
                    var depth = 0, arguments: [[Token]] = [[]]
                    index += 1
                    while true {
                        guard index < input.count else { throw Failure() }
                        let next = input[index]
                        index += 1
                        if next.text == ")", depth == 0 { break }
                        if next.text == "(" || next.text == "[" { depth += 1 } else if next.text == ")" || next.text == "]" { depth -= 1 }
                        if next.text == ",", depth == 0 { arguments.append([]) } else { arguments[arguments.count - 1].append(next) }
                    }
                    var values: [String: [Token]] = [:]
                    for (place, name) in parameters.enumerated() { values[name] = try expand(place < arguments.count ? arguments[place] : [], hiding: hiding) }
                    body = body.flatMap { part in part.kind == .name ? values[part.text] ?? [part] : [part] }
                    while let glue = body.firstIndex(where: { $0.text == "##" }), glue > 0, glue + 1 < body.count {
                        body.replaceSubrange((glue - 1)...(glue + 1), with: [Token(kind: .name, text: body[glue - 1].text + body[glue + 1].text)])
                    }
                }
                output += try expand(body, hiding: hiding.union([token.text]))
            }
            return output
        }

        private mutating func condition(_ input: [Token]) throws -> Bool {
            var plain: [Token] = [], index = 0
            while index < input.count {
                if input[index].text == "defined" {
                    let isBracketed = index + 1 < input.count && input[index + 1].text == "(", place = index + (isBracketed ? 2 : 1)
                    plain.append(Token(kind: .number, text: place < input.count && macros[input[place].text] != nil ? "1" : "0"))
                    index = place + (isBracketed ? 2 : 1)
                } else { plain.append(input[index]); index += 1 }
            }
            var words = try expand(plain, hiding: [])
            words.append(Token(kind: .end, text: ""))
            var at = 0
            func level(_ sign: String) -> Int {
                switch sign { case "||": 1; case "&&": 2; case "|": 3; case "^": 4; case "&": 5; case "==", "!=": 6; case "<", ">", "<=", ">=": 7; case "<<", ">>": 8; case "+", "-": 9; case "*", "/", "%": 10; default: 0 }
            }
            func single() throws -> Double {
                let token = words[at]
                guard token.kind != .end else { throw Failure() }
                at += 1
                switch token.text {
                case "!": return try single() == 0 ? 1 : 0
                case "-": return try -single()
                case "+": return try single()
                case "(":
                    let value = try whole(1)
                    guard words[at].text == ")" else { throw Failure() }
                    at += 1
                    return value
                case "true": return 1
                default: return token.kind == .number ? Double(token.text.trimmingCharacters(in: CharacterSet(charactersIn: "uUfFlL"))) ?? 0 : 0
                }
            }
            func whole(_ least: Int) throws -> Double {
                var left = try single()
                while words[at].kind == .sign, level(words[at].text) >= least, level(words[at].text) > 0 {
                    let sign = words[at].text
                    at += 1
                    let right = try whole(level(sign) + 1)
                    switch sign {
                    case "||": left = left != 0 || right != 0 ? 1 : 0
                    case "&&": left = left != 0 && right != 0 ? 1 : 0
                    case "==": left = left == right ? 1 : 0
                    case "!=": left = left != right ? 1 : 0
                    case "<": left = left < right ? 1 : 0
                    case ">": left = left > right ? 1 : 0
                    case "<=": left = left <= right ? 1 : 0
                    case ">=": left = left >= right ? 1 : 0
                    case "+": left += right
                    case "-": left -= right
                    case "*": left *= right
                    case "/": left = right == 0 ? 0 : (left / right).rounded(.towardZero)
                    case "%": left = right == 0 ? 0 : left.truncatingRemainder(dividingBy: right)
                    default: throw Failure()
                    }
                }
                return left
            }
            guard words.count > 1 else { return false }
            return try whole(1) != 0
        }
    }

    // MARK: Sizes

    struct Shape: Equatable {
        enum Base { case float, int, uint, bool, matrix, other }
        var base: Base, size = 1, name = ""
        var isArray = false
        static let float = Shape(base: .float), int = Shape(base: .int), bool = Shape(base: .bool), unknown = Shape(base: .other)
        var isNumber: Bool { !isArray && base != .matrix && base != .other }

        init(base: Base, size: Int = 1, name: String = "") { self.base = base; self.size = size; self.name = name }

        init?(_ word: String) {
            switch word {
            case "float", "double": self.init(base: .float)
            case "int": self.init(base: .int)
            case "uint": self.init(base: .uint)
            case "bool": self.init(base: .bool)
            case "void": self.init(base: .other, name: word)
            default:
                if word.hasPrefix("sampler") { self.init(base: .other, name: word); return }
                if word.hasPrefix("mat"), let size = Int(word.dropFirst(3).prefix(1)), (2...4).contains(size), [4, 6].contains(word.count) { self.init(base: .matrix, size: Int(word.suffix(1)) ?? size, name: word); return }
                for (prefix, base) in [("vec", Base.float), ("ivec", .int), ("uvec", .uint), ("bvec", .bool)] where word.hasPrefix(prefix) && word.count == prefix.count + 1 {
                    if let size = Int(word.suffix(1)), (2...4).contains(size) { self.init(base: base, size: size); return }
                }
                return nil
            }
        }

        var word: String {
            let single = switch base { case .int: "int"; case .uint: "uint"; case .bool: "bool"; default: "float" }
            return size == 1 ? single : (base == .float ? "" : String(single.prefix(1))) + "vec\(size)"
        }
        func sized(_ size: Int) -> Shape { Shape(base: base, size: size) }
    }

    struct Value { var text: String, shape: Shape, isWritable = false }

    // MARK: Statements

    private struct Parser {
        let tokens: [Token]
        var at = 0
        var scopes: [[String: Shape]] = [[:]]
        var functions: [String: [(result: Shape, parameters: [Shape])]] = [:]
        var structures: Set<String> = []
        var result = Shape.unknown

        private static let qualifiers: Set<String> = ["uniform", "in", "out", "inout", "const", "flat", "smooth", "noperspective", "centroid", "highp", "mediump", "lowp", "static", "precise", "invariant", "varying", "attribute"]

        init(tokens: [Token]) { self.tokens = tokens + [Token(kind: .end, text: "")] }

        private var word: String { tokens[at].text }
        private func ahead(_ count: Int) -> String { at + count < tokens.count ? tokens[at + count].text : "" }
        private mutating func take() -> String { defer { if at < tokens.count - 1 { at += 1 } }; return tokens[at].text }
        private mutating func expect(_ text: String) throws { guard take() == text else { throw Failure() } }
        private mutating func takes(_ text: String) -> Bool { if word == text, tokens[at].kind != .end { at += 1; return true }; return false }
        private func shape(of name: String) -> Shape? { scopes.reversed().lazy.compactMap { $0[name] }.first }
        private func isType(_ word: String) -> Bool { Shape(word) != nil || structures.contains(word) }

        mutating func translate() throws -> String {
            var output = ""
            while tokens[at].kind != .end { output += try outside() + "\n" }
            return output
        }

        private mutating func through(_ end: String) throws -> String {
            var text = "", depth = 0
            while true {
                guard tokens[at].kind != .end else { throw Failure() }
                let next = take()
                text += next + " "
                if next == "{" { depth += 1 } else if next == "}" { depth -= 1 }
                if next == end, depth == 0 { return text }
            }
        }

        private mutating func qualified() -> String {
            var text = ""
            while true {
                if word == "layout" { text += take() + " "; if word == "(" { while tokens[at].kind != .end { let next = take(); text += next; if next == ")" { break } } }; text += " "; continue }
                guard Parser.qualifiers.contains(word) else { return text }
                let next = take()
                // `static` only says where a number is kept.
                if next != "static" { text += next + " " }
            }
        }

        private mutating func outside() throws -> String {
            if takes(";") { return "" }
            if word == "precision" { return try through(";") }
            if word == "struct" { structures.insert(ahead(1)); return try through("}") + (try through(";")) }
            let isConstant = word == "static", kind = qualified()
            guard isType(word) else {
                // A block of numbers and the like stays as it is.
                return kind + (try through(";"))
            }
            let type = take(), name = word
            if ahead(1) == "(" { return try function(type, name) }
            return try variables((isConstant && !kind.contains("const") ? "const " : "") + kind, type) + ";"
        }

        private mutating func function(_ type: String, _ name: String) throws -> String {
            at += 1
            try expect("(")
            var parameters: [Shape] = [], texts: [String] = [], own: [String: Shape] = [:]
            while !takes(")") {
                if takes(",") { continue }
                let kind = qualified(), word = take()
                if word == "void", self.word == ")" { continue }
                guard isType(word) else { throw Failure() }
                var given = Shape(word) ?? .unknown, text = kind + word
                if self.word != ",", self.word != ")" {
                    let name = take()
                    text += " " + name
                    if self.word == "[" { given.isArray = true; text += try brackets() }
                    own[name] = given
                }
                parameters.append(given); texts.append(text)
            }
            let shape = Shape(type) ?? .unknown, head = "\(type) \(name)(\(texts.joined(separator: ", ")))"
            if functions[name]?.contains(where: { $0.parameters == parameters }) != true { functions[name, default: []].append((shape, parameters)) }
            if takes(";") { return head + ";" }
            guard word == "{" else { throw Failure() }
            result = shape
            scopes.append(own)
            defer { scopes.removeLast() }
            return head + " " + (try statement())
        }

        private mutating func brackets() throws -> String {
            try expect("[")
            if takes("]") { return "[]" }
            let size = try expression()
            try expect("]")
            return "[\(size.text)]"
        }

        /// The names after a type, with what they start as.
        private mutating func variables(_ kind: String, _ type: String) throws -> String {
            var parts: [String] = []
            var base = Shape(type) ?? .unknown, sizes = ""
            if word == "[" { base.isArray = true; sizes = try brackets() }
            repeat {
                guard tokens[at].kind == .name else { throw Failure() }
                let name = take()
                var shape = base, text = name
                if word == "[" { shape.isArray = true; text += try brackets() }
                if takes("=") {
                    let value = word == "{" ? Value(text: try list(type), shape: .unknown) : try assignment()
                    text += " = " + converted(value, to: shape).text
                }
                scopes[scopes.count - 1][name] = shape
                parts.append(text)
            } while takes(",")
            return kind + type + sizes + " " + parts.joined(separator: ", ")
        }

        /// `{a, b}` is written with the name of its type.
        private mutating func list(_ type: String) throws -> String {
            try expect("{")
            var values: [String] = []
            while !takes("}") { if takes(",") { continue }; values.append(converted(try assignment(), to: Shape(type) ?? .unknown).text) }
            return "\(type)[](\(values.joined(separator: ", ")))"
        }

        private mutating func statement() throws -> String {
            guard tokens[at].kind != .end else { throw Failure() }
            switch word {
            case "{":
                at += 1
                scopes.append([:])
                defer { scopes.removeLast() }
                var text = "{\n"
                while !takes("}") { text += try statement() + "\n" }
                return text + "}"
            case ";": at += 1; return ";"
            case "if":
                at += 1
                try expect("(")
                let test = try expression()
                try expect(")")
                var text = "if (\(condition(test))) " + (try statement())
                if takes("else") { text += " else " + (try statement()) }
                return text
            case "for":
                at += 1
                try expect("(")
                scopes.append([:])
                defer { scopes.removeLast() }
                let first = word == ";" ? "" : try simple()
                try expect(";")
                let test = word == ";" ? "" : condition(try expression())
                try expect(";")
                let step = word == ")" ? "" : try expression().text
                try expect(")")
                return "for (\(first); \(test); \(step)) " + (try statement())
            case "while":
                at += 1
                try expect("(")
                let test = try expression()
                try expect(")")
                return "while (\(condition(test))) " + (try statement())
            case "do":
                at += 1
                let body = try statement()
                try expect("while"); try expect("(")
                let test = try expression()
                try expect(")"); try expect(";")
                return "do \(body) while (\(condition(test)));"
            case "return":
                at += 1
                if takes(";") { return "return;" }
                let value = try expression()
                try expect(";")
                return "return \(converted(value, to: result).text);"
            case "break", "continue", "discard":
                let text = take()
                try expect(";")
                return text + ";"
            case "switch", "case", "default": throw Failure()
            default:
                let text = try simple()
                try expect(";")
                return text + ";"
            }
        }

        private mutating func simple() throws -> String {
            let start = at, kind = qualified()
            if isType(word), ahead(1) != "(", ahead(1) != "." { return try variables(kind, take()) }
            at = start
            return try expression().text
        }

        // MARK: Expressions

        private func condition(_ value: Value) -> String { converted(value, to: .bool).text }

        private func converted(_ value: Value, to wanted: Shape) -> Value {
            let given = value.shape
            guard wanted.isNumber, given.isNumber, wanted != given else { return value }
            var text = value.text
            if given.size > wanted.size { text = "(\(text)).\("xyzw".prefix(wanted.size))" }
            else if given.size < wanted.size, given.size > 1 { return value }
            if given.base != wanted.base || given.size < wanted.size {
                if wanted.base == .bool, wanted.size == 1 { text = "(\(text) != \(given.base == .float ? "0.0" : given.base == .uint ? "0u" : "0"))" }
                else { text = "\(wanted.word)(\(text))" }
            }
            return Value(text: text, shape: wanted)
        }

        /// What two values become when they meet.
        private func common(_ left: Shape, _ right: Shape) -> Shape? {
            guard left.isNumber, right.isNumber else { return nil }
            let order: [Shape.Base] = [.bool, .int, .uint, .float], base = order[max(order.firstIndex(of: left.base)!, order.firstIndex(of: right.base)!)]
            return Shape(base: base, size: left.size == 1 ? right.size : right.size == 1 ? left.size : min(left.size, right.size))
        }

        private mutating func expression() throws -> Value {
            var value = try assignment()
            while word == "," { at += 1; let next = try assignment(); value = Value(text: value.text + ", " + next.text, shape: next.shape) }
            return value
        }

        private mutating func assignment() throws -> Value {
            let left = try choice()
            guard tokens[at].kind == .sign, ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains(word) else { return left }
            let sign = take(), right = try assignment()
            guard left.shape.isNumber, right.shape.isNumber, sign != "=" else { return Value(text: "\(left.text) \(sign) \(converted(right, to: left.shape).text)", shape: left.shape) }
            let whole = combined(left, String(sign.dropLast()), right)
            return Value(text: "\(left.text) = \(converted(whole, to: left.shape).text)", shape: left.shape)
        }

        private mutating func choice() throws -> Value {
            let test = try binary(1)
            guard takes("?") else { return test }
            let first = try assignment()
            try expect(":")
            let second = try assignment()
            let shape = common(first.shape, second.shape)
            let a = shape.map { converted(first, to: $0) } ?? first, b = shape.map { converted(second, to: $0) } ?? second
            // One condition for each part picks each part by itself.
            if test.shape.isNumber, test.shape.size > 1, let shape, shape.base == .float {
                let wide = shape.sized(test.shape.size)
                return Value(text: "mix(\(converted(second, to: wide).text), \(converted(first, to: wide).text), \(converted(test, to: Shape(base: .bool, size: test.shape.size)).text))", shape: wide)
            }
            return Value(text: "(\(condition(test)) ? \(a.text) : \(b.text))", shape: shape ?? first.shape)
        }

        private static func level(_ sign: String) -> Int {
            switch sign { case "||": 1; case "^^": 2; case "&&": 3; case "|": 4; case "^": 5; case "&": 6; case "==", "!=": 7; case "<", ">", "<=", ">=": 8; case "<<", ">>": 9; case "+", "-": 10; case "*", "/", "%": 11; default: 0 }
        }

        private mutating func binary(_ least: Int) throws -> Value {
            var left = try unary()
            while tokens[at].kind == .sign, Parser.level(word) >= least, Parser.level(word) > 0 {
                let sign = take(), right = try binary(Parser.level(sign) + 1)
                left = combined(left, sign, right)
            }
            return left
        }

        private func combined(_ left: Value, _ sign: String, _ right: Value) -> Value {
            func plain(_ shape: Shape) -> Value { Value(text: "(\(left.text) \(sign) \(right.text))", shape: shape) }
            switch sign {
            case "||", "&&", "^^":
                return Value(text: "(\(condition(left)) \(sign) \(condition(right)))", shape: .bool)
            case "==", "!=", "<", ">", "<=", ">=":
                guard var shape = common(left.shape, right.shape) else { return plain(.bool) }
                if shape.base == .bool, sign.first != "=", sign.first != "!" { shape.base = .int }
                let a = converted(left, to: shape).text, b = converted(right, to: shape).text
                guard shape.size > 1 else { return Value(text: "(\(a) \(sign) \(b))", shape: .bool) }
                let name = ["==": "equal", "!=": "notEqual", "<": "lessThan", ">": "greaterThan", "<=": "lessThanEqual", ">=": "greaterThanEqual"][sign]!
                return Value(text: "\(name)(\(a), \(b))", shape: Shape(base: .bool, size: shape.size))
            default:
                if left.shape.base == .matrix || right.shape.base == .matrix {
                    guard sign == "*", !left.shape.isArray, !right.shape.isArray else { return plain(left.shape.base == .matrix ? left.shape : right.shape) }
                    if left.shape.base == .matrix, right.shape.base == .matrix { return plain(left.shape) }
                    let matrix = left.shape.base == .matrix ? left.shape : right.shape, other = left.shape.base == .matrix ? right.shape : left.shape
                    if other.size == 1 { return plain(other.isNumber ? matrix : .unknown) }
                    let columns = Int(matrix.name.dropFirst(3).prefix(1)) ?? matrix.size, rows = matrix.size
                    let takes = left.shape.base == .matrix ? columns : rows, gives = left.shape.base == .matrix ? rows : columns
                    let wanted = Shape(base: .float, size: takes)
                    let a = left.shape.base == .matrix ? left : converted(left, to: wanted), b = left.shape.base == .matrix ? converted(right, to: wanted) : right
                    return Value(text: "(\(a.text) \(sign) \(b.text))", shape: Shape(base: .float, size: gives))
                }
                guard var shape = common(left.shape, right.shape) else { return plain(left.shape.isNumber ? right.shape : left.shape) }
                if shape.base == .bool { shape.base = .int }
                let a = converted(left, to: shape).text, b = converted(right, to: shape).text
                if sign == "%", shape.base == .float { return Value(text: "(\(a) - \(b) * trunc(\(a) / \(b)))", shape: shape) }
                return Value(text: "(\(a) \(sign) \(b))", shape: shape)
            }
        }

        private mutating func unary() throws -> Value {
            if tokens[at].kind == .sign {
                switch word {
                case "!": at += 1; return Value(text: "(!\(condition(try unary())))", shape: .bool)
                case "-", "+", "~":
                    let sign = take()
                    var value = try unary()
                    if value.shape.base == .bool { value = converted(value, to: Shape(base: .int, size: value.shape.size)) }
                    return Value(text: "(\(sign)\(value.text))", shape: value.shape)
                case "++", "--": let sign = take(), value = try unary(); return Value(text: "\(sign)\(value.text)", shape: value.shape)
                default: break
                }
            }
            return try suffixed(try primary())
        }

        private mutating func suffixed(_ start: Value) throws -> Value {
            var value = start
            while tokens[at].kind == .sign {
                if takes(".") {
                    let part = take()
                    if part == "length", takes("(") { try expect(")"); value = Value(text: "\(value.text).length()", shape: .int); continue }
                    let isSwizzle = !part.isEmpty && part.count <= 4 && part.allSatisfy { "xyzwrgbastpq".contains($0) }
                    guard value.shape.isNumber, isSwizzle else { value = Value(text: "\(value.text).\(part)", shape: .unknown); continue }
                    // A single number can be asked for its first part as often as wanted.
                    if value.shape.size == 1 { value = part.count == 1 ? value : Value(text: "\(value.shape.sized(part.count).word)(\(value.text))", shape: value.shape.sized(part.count)) }
                    else { value = Value(text: "\(value.text).\(part)", shape: value.shape.sized(part.count)) }
                } else if word == "[" {
                    at += 1
                    let index = converted(try expression(), to: .int)
                    try expect("]")
                    var shape = value.shape
                    if shape.isArray { shape.isArray = false } else if shape.base == .matrix { shape = Shape(base: .float, size: shape.size) } else if shape.isNumber { shape = shape.sized(1) }
                    value = Value(text: "\(value.text)[\(index.text)]", shape: shape)
                } else if word == "++" || word == "--" { value = Value(text: value.text + take(), shape: value.shape) }
                else { break }
            }
            return value
        }

        private mutating func primary() throws -> Value {
            let token = tokens[at]
            switch token.kind {
            case .end: throw Failure()
            case .number:
                at += 1
                let text = token.text, isHexadecimal = text.hasPrefix("0x")
                if !isHexadecimal, text.contains(where: { ".eE".contains($0) }) || text.last?.lowercased() == "f" || text.last?.lowercased() == "h" {
                    let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "fFhH"))
                    return Value(text: digits.contains(where: { ".eE".contains($0) }) ? digits : digits + ".0", shape: .float)
                }
                return Value(text: text, shape: text.last?.lowercased() == "u" ? Shape(base: .uint) : .int)
            case .sign:
                guard token.text == "(" else { throw Failure() }
                at += 1
                // A type in brackets turns what follows into it.
                if let shape = Shape(word), shape.isNumber, ahead(1) == ")" {
                    at += 2
                    return converted(try unary(), to: shape)
                }
                let value = try expression()
                try expect(")")
                return Value(text: "(\(value.text))", shape: value.shape)
            case .name:
                at += 1
                if token.text == "true" || token.text == "false" { return Value(text: token.text, shape: .bool) }
                if isType(token.text), word == "[" {
                    let sizes = try brackets(), values = try arguments()
                    var shape = Shape(token.text) ?? .unknown
                    let texts = values.map { converted($0, to: shape).text }
                    shape.isArray = true
                    return Value(text: "\(token.text)\(sizes)(\(texts.joined(separator: ", ")))", shape: shape)
                }
                guard word == "(" else { return Value(text: token.text, shape: shape(of: token.text) ?? Parser.known[token.text] ?? .unknown) }
                return call(token.text, try arguments())
            }
        }

        private static let known: [String: Shape] = ["gl_Position": Shape(base: .float, size: 4), "gl_FragCoord": Shape(base: .float, size: 4), "gl_PointCoord": Shape(base: .float, size: 2),
                                                     "gl_PointSize": .float, "gl_FragDepth": .float, "gl_VertexID": .int, "gl_InstanceID": .int, "gl_FrontFacing": .bool]

        private mutating func arguments() throws -> [Value] {
            try expect("(")
            var values: [Value] = []
            while !takes(")") { if takes(",") { continue }; values.append(try assignment()) }
            return values
        }

        private func call(_ name: String, _ given: [Value]) -> Value {
            func made(_ name: String, _ values: [Value], _ shape: Shape) -> Value { Value(text: "\(name)(\(values.map(\.text).joined(separator: ", ")))", shape: shape) }
            if let shape = Shape(name) {
                if shape.base == .matrix { return made(name, given, shape) }
                if given.count == 1, given[0].shape.isNumber { return Value(text: "(\(converted(given[0], to: shape).text))", shape: shape) }
                return made(name, given, shape)
            }
            // The helpers that lead every shader stand for what they are called after.
            let plain = name.hasPrefix("scene_") ? String(name.dropFirst(6)) : name
            if !["max", "min", "pow"].contains(plain), let known = functions[name]?.filter({ $0.parameters.count == given.count }), !known.isEmpty {
                func fit(_ parameters: [Shape]) -> Int {
                    zip(parameters, given).reduce(0) { sum, pair in
                        let (wanted, value) = (pair.0, pair.1.shape)
                        guard wanted.isNumber, value.isNumber else { return sum }
                        return sum + (wanted == value ? 0 : wanted.size == value.size ? 1 : value.size == 1 ? 3 : value.size > wanted.size ? 4 + value.size - wanted.size : 50)
                    }
                }
                let best = known.min { fit($0.parameters) < fit($1.parameters) }!
                return made(name, zip(given, best.parameters).map { converted($0, to: $1) }, best.result)
            }
            func float(_ shape: Shape) -> Shape { Shape(base: .float, size: shape.size) }
            func fitted(_ values: [Value], wholes: Bool = false) -> ([Value], Shape)? {
                guard var shape = values.first?.shape, shape.isNumber else { return nil }
                for value in values.dropFirst() { guard let next = common(shape, value.shape) else { return nil }; shape = next }
                if !wholes || shape.base == .bool { shape.base = .float }
                return (values.map { converted($0, to: shape) }, shape)
            }
            switch plain {
            case "texture", "textureLod", "textureGrad", "textureOffset", "texelFetch", "textureProj":
                guard given.count >= 2 else { break }
                let isShadow = given[0].shape.name.contains("Shadow") , size = given[0].shape.name.contains("3D") || given[0].shape.name.contains("Cube") || isShadow ? 3 : 2
                var values = given
                if plain != "textureProj" { values[1] = converted(given[1], to: Shape(base: plain == "texelFetch" ? .int : .float, size: size)) }
                if given.count > 2, plain == "texture" || plain == "textureLod" { values[2] = converted(given[2], to: .float) }
                return made(name, values, isShadow ? .float : Shape(base: .float, size: 4))
            case "textureSize": return made(name, given, Shape(base: .int, size: 2))
            case "max", "min", "clamp", "abs", "sign":
                if let (values, shape) = fitted(given, wholes: true) { return made(plain == "max" || plain == "min" ? plain : name, values, shape) }
            case "pow", "mod", "mix", "step", "smoothstep", "atan", "reflect", "faceforward":
                if plain == "mix", given.count == 3, given[2].shape.base == .bool, given[2].shape.size > 1 { break }
                if let (values, shape) = fitted(given) { return made(plain, values, shape) }
            case "refract":
                if given.count == 3, let (values, shape) = fitted(Array(given.prefix(2))) { return made(name, values + [converted(given[2], to: .float)], shape) }
            case "dot", "distance":
                if let (values, _) = fitted(given) { return made(name, values, .float) }
            case "cross": return made(name, given.map { converted($0, to: Shape(base: .float, size: 3)) }, Shape(base: .float, size: 3))
            case "length":
                if let (values, _) = fitted(given) { return made(name, values, .float) }
            case "sin", "cos", "tan", "asin", "acos", "sinh", "cosh", "tanh", "exp", "exp2", "log", "log2", "sqrt", "inversesqrt", "floor", "ceil", "fract", "trunc", "round", "normalize", "radians", "degrees", "dFdx", "dFdy", "fwidth":
                if let (values, shape) = fitted(given) { return made(name, values, shape) }
            case "any", "all":
                if given.count == 1, given[0].shape.isNumber {
                    return given[0].shape.size == 1 ? converted(given[0], to: .bool) : made(name, [converted(given[0], to: Shape(base: .bool, size: given[0].shape.size))], .bool)
                }
            case "transpose", "inverse": return made(name, given, given.first?.shape ?? .unknown)
            case "determinant": return made(name, given, .float)
            default: break
            }
            return made(name, given, .unknown)
        }
    }
}

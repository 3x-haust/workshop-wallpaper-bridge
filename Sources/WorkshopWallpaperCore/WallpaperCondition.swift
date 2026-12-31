import Foundation

/// The expression that decides whether a wallpaper's setting is shown, such as `clock.value && style.value != "off"`.
/// A setting nobody defined counts as having no value; what cannot be understood gives `nil`.
struct WallpaperCondition {
    private indirect enum Value: Equatable {
        case none, bool(Bool), number(Double), text(String), list([Value])

        var isTrue: Bool {
            switch self {
            case .none: false
            case .bool(let value): value
            case .number(let value): value != 0 && !value.isNaN
            case .text(let value): !value.isEmpty
            case .list: true
            }
        }
        var number: Double {
            switch self {
            case .none, .list: .nan
            case .bool(let value): value ? 1 : 0
            case .number(let value): value
            case .text(let value):
                value.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Double(value.trimmingCharacters(in: .whitespaces)) ?? .nan
            }
        }
        var text: String {
            switch self {
            case .none: "undefined"
            case .bool(let value): value ? "true" : "false"
            case .number(let value): WallpaperPropertyValue.number(value).argument
            case .text(let value): value
            case .list(let values): values.map(\.text).joined(separator: ",")
            }
        }
        func matches(_ other: Value, strictly: Bool) -> Bool {
            switch (self, other) {
            case (.none, .none): true
            case (.none, _), (_, .none): false
            case (.text(let left), .text(let right)): left == right
            case (.bool(let left), .bool(let right)): left == right
            case (.number(let left), .number(let right)): left == right
            case (.list, _), (_, .list): !strictly && text == other.text
            default: !strictly && number == other.number
            }
        }
    }
    private enum Token: Equatable { case name(String), number(Double), text(String), sign(String) }
    private struct Problem: Error {}

    private var tokens: [Token], index = 0, depth = 0
    private let values: [String: WallpaperPropertyValue]

    static func evaluate(_ source: String, values: [String: WallpaperPropertyValue]) -> Bool? {
        guard source.utf8.count <= 4096, let tokens = tokens(source) else { return nil }
        var reader = WallpaperCondition(tokens: tokens, values: values)
        guard let result = try? reader.choice(), reader.index == tokens.count else { return nil }
        return result.isTrue
    }

    private init(tokens: [Token], values: [String: WallpaperPropertyValue]) { self.tokens = tokens; self.values = values }

    private static func tokens(_ source: String) -> [Token]? {
        let characters = Array(source), signs = ["===", "!==", "==", "!=", "<=", ">=", "&&", "||", "<", ">", "!", "(", ")", "?", ":", ".", ",", "+", "-", "[", "]"]
        var result: [Token] = [], index = 0
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace { index += 1; continue }
            if character == "'" || character == "\"" {
                var text = ""; index += 1
                while index < characters.count, characters[index] != character {
                    if characters[index] == "\\", index + 1 < characters.count { index += 1 }
                    text.append(characters[index]); index += 1
                }
                guard index < characters.count else { return nil }
                result.append(.text(text)); index += 1
            } else if character.isASCII, character.isNumber {
                let start = index
                while index < characters.count, characters[index].isASCII, characters[index].isNumber || characters[index] == "." { index += 1 }
                guard let number = Double(String(characters[start..<index])) else { return nil }
                result.append(.number(number))
            } else if character.isLetter || character == "_" {
                let start = index
                while index < characters.count, characters[index].isLetter || characters[index].isNumber || characters[index] == "_" { index += 1 }
                result.append(.name(String(characters[start..<index])))
            } else if let sign = signs.first(where: { characters[index...].starts(with: $0) }) {
                result.append(.sign(sign)); index += sign.count
            } else { return nil }
        }
        return result
    }

    private mutating func take(_ sign: String) -> Bool {
        guard index < tokens.count, tokens[index] == .sign(sign) else { return false }
        index += 1; return true
    }
    private mutating func expect(_ sign: String) throws { if !take(sign) { throw Problem() } }

    private mutating func choice() throws -> Value {
        depth += 1; defer { depth -= 1 }
        guard depth < 64 else { throw Problem() }
        let condition = try either()
        guard take("?") else { return condition }
        let yes = try choice(); try expect(":")
        let no = try choice()
        return condition.isTrue ? yes : no
    }
    private mutating func either() throws -> Value {
        var left = try both()
        while take("||") { let right = try both(); left = left.isTrue ? left : right }
        return left
    }
    private mutating func both() throws -> Value {
        var left = try equality()
        while take("&&") { let right = try equality(); left = left.isTrue ? right : left }
        return left
    }
    private mutating func equality() throws -> Value {
        var left = try order()
        while true {
            if take("===") { left = .bool(left.matches(try order(), strictly: true)) }
            else if take("!==") { left = .bool(!left.matches(try order(), strictly: true)) }
            else if take("==") { left = .bool(left.matches(try order(), strictly: false)) }
            else if take("!=") { left = .bool(!left.matches(try order(), strictly: false)) }
            else { return left }
        }
    }
    private mutating func order() throws -> Value {
        var left = try sum()
        func compare(_ right: Value, _ number: (Double, Double) -> Bool, _ text: (String, String) -> Bool) -> Value {
            if case .text(let first) = left, case .text(let second) = right { return .bool(text(first, second)) }
            return .bool(number(left.number, right.number))
        }
        while true {
            if take("<=") { left = compare(try sum(), <=, <=) }
            else if take(">=") { left = compare(try sum(), >=, >=) }
            else if take("<") { left = compare(try sum(), <, <) }
            else if take(">") { left = compare(try sum(), >, >) }
            else { return left }
        }
    }
    private mutating func sum() throws -> Value {
        var left = try prefix()
        while true {
            if take("+") {
                let right = try prefix()
                if case .text = left { left = .text(left.text + right.text) }
                else if case .text = right { left = .text(left.text + right.text) }
                else { left = .number(left.number + right.number) }
            } else if take("-") { left = .number(left.number - (try prefix()).number) }
            else { return left }
        }
    }
    private mutating func prefix() throws -> Value {
        depth += 1; defer { depth -= 1 }
        guard depth < 64 else { throw Problem() }
        if take("!") { return .bool(!(try prefix()).isTrue) }
        if take("-") { return .number(-(try prefix()).number) }
        return try member()
    }
    private mutating func member() throws -> Value {
        guard index < tokens.count else { throw Problem() }
        var value: Value
        let token = tokens[index]; index += 1
        switch token {
        case .number(let number): value = .number(number)
        case .text(let text): value = .text(text)
        case .sign("("): value = try choice(); try expect(")")
        case .name("true"): value = .bool(true)
        case .name("false"): value = .bool(false)
        case .name("null"), .name("undefined"): value = .none
        case .name(let name):
            try expect(".")
            guard index < tokens.count, tokens[index] == .name("value") else { throw Problem() }
            index += 1
            value = switch values[name] {
            case .bool(let kept): .bool(kept)
            case .number(let kept): .number(kept)
            case .string(let kept): .text(kept)
            case nil: .none
            }
        default: throw Problem()
        }
        while true {
            if take("[") {
                let place = try choice(); try expect("]")
                guard case .list(let items) = value, let index = Int(exactly: place.number) else { throw Problem() }
                value = items.indices.contains(index) ? items[index] : .none
            } else if take(".") {
                guard index < tokens.count, case .name(let name) = tokens[index] else { throw Problem() }
                index += 1
                if name == "length" {
                    switch value {
                    case .text(let text): value = .number(Double(text.utf16.count))
                    case .list(let items): value = .number(Double(items.count))
                    default: value = .none
                    }
                    continue
                }
                try expect("(")
                var arguments: [Value] = []
                if !take(")") {
                    repeat { arguments.append(try choice()) } while take(",")
                    try expect(")")
                }
                value = try call(name, on: value, arguments)
            } else { return value }
        }
    }
    private func call(_ name: String, on value: Value, _ arguments: [Value]) throws -> Value {
        guard let first = arguments.first else { throw Problem() }
        if case .list(let items) = value {
            switch name {
            case "includes": return .bool(items.contains { $0.matches(first, strictly: true) })
            case "indexOf": return .number(Double(items.firstIndex { $0.matches(first, strictly: true) } ?? -1))
            default: throw Problem()
            }
        }
        guard case .text(let text) = value else { throw Problem() }
        let part = first.text
        switch name {
        case "includes": return .bool(part.isEmpty || text.contains(part))
        case "startsWith": return .bool(part.isEmpty || text.hasPrefix(part))
        case "endsWith": return .bool(part.isEmpty || text.hasSuffix(part))
        case "indexOf": return .number(part.isEmpty ? 0 : Double(text.range(of: part).map { text.utf16.distance(from: text.startIndex, to: $0.lowerBound) } ?? -1))
        case "split": return .list((part.isEmpty ? text.map(String.init) : text.components(separatedBy: part)).map(Value.text))
        default: throw Problem()
        }
    }
}

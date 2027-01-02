import Foundation
import MachO
import os

// The user's choice. The sampler reads the same file for its notifications and the daily report.
enum Language: String, CaseIterable {
    case el, en

    static func file(in state: URL) -> URL { state.appendingPathComponent("language") }
    static func saved(in state: URL) -> Language {
        let text = try? String(contentsOf: file(in: state), encoding: .utf8)
        return text.flatMap { Language(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? .el
    }

    // Words and decimals follow the language. The 12 or 24 hour clock stays as set on this Mac.
    var locale: Locale {
        var parts = Locale.Components(identifier: self == .el ? "el_GR" : "en_GB")
        parts.hourCycle = Locale.current.hourCycle
        return Locale(components: parts)
    }
}

// strings/el.json and strings/en.json are linked into each executable, so they cannot go missing or differ from the code.
struct Catalog {
    enum Entry: Decodable {
        case text(String), plural(one: String, other: String)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let text = try? value.decode(String.self) { self = .text(text); return }
            let forms = try value.decode([String: String].self)
            guard forms.count == 2, let one = forms["one"], let other = forms["other"]
            else { throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected one and other") }
            self = .plural(one: one, other: other)
        }
        var forms: [String] {
            switch self { case .text(let text): return [text]; case .plural(let one, let other): return [one, other] }
        }
    }

    let locale: Locale
    let entries: [String: Entry]

    init(_ language: Language) {
        var size: UInt = 0
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        guard let start = getsectiondata(header, "__TEXT", "__strings_" + language.rawValue, &size),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: Data(bytesNoCopy: start, count: Int(size), deallocator: .none))
        else { fatalError("Unreadable text for " + language.rawValue) }
        (locale, self.entries) = (language.locale, entries)
    }

    // The language changes on the main thread while the log may be read on another.
    private static let shared = OSAllocatedUnfairLock(uncheckedState: Catalog(.el))
    static var current: Catalog {
        get { shared.withLockUnchecked { $0 } }
        set { shared.withLockUnchecked { $0 = newValue } }
    }
    // Tests replace this with a failure. The app shows the key, so a gap is visible instead of blank.
    static var missing: (String) -> Void = { fputs("Missing text: \($0)\n", stderr) }
}

// What to say, without the words. Anything stored keeps a phrase, so it changes with the language.
struct Phrase: Hashable {
    indirect enum Value: Hashable, ExpressibleByStringInterpolation, ExpressibleByIntegerLiteral {
        case text(String), count(Int), number(Double, Int), reading(String), phrase(Phrase)
        init(stringLiteral value: String) { self = .text(value) }
        init(integerLiteral value: Int) { self = .count(value) }

        func text(in catalog: Catalog) -> String {
            switch self {
            case .text(let value): return value
            case .count(let value): return value.formatted(.number.locale(catalog.locale))
            case .number(let value, let digits): return value.formatted(.number.precision(.fractionLength(digits)).locale(catalog.locale))
            case .phrase(let value): return value.text(in: catalog)
            // Values copied from the log, such as "node 85.0%, mds 12.5%". Names keep their dots.
            case .reading(let value):
                return value.replacingOccurrences(of: #"(?<=[0-9])\.(?=[0-9](?:%| GB|$))"#, with: catalog.locale.decimalSeparator ?? ".", options: .regularExpression)
            }
        }
    }

    let key: String
    var values = [String: Value]()
    init(_ key: String, _ values: [String: Value] = [:]) { (self.key, self.values) = (key, values) }

    // ALERT and ERROR lines keep their English sentence and end with fields such as "alert.cpu | name=node | pid=12".
    init?(logged fields: [String]) {
        guard let index = fields.lastIndex(where: { ($0.hasPrefix("alert.") || $0.hasPrefix("failure.")) && Catalog.current.entries[$0] != nil }) else { return nil }
        key = fields[index]
        for field in fields[(index + 1)...] {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return nil }
            values[parts[0]] = ["name", "pid"].contains(parts[0]) ? .text(parts[1]) : .reading(parts[1])
        }
    }

    var text: String { text(in: .current) }

    func text(in catalog: Catalog) -> String {
        let template: String
        switch catalog.entries[key] {
        case .text(let text): template = text
        case .plural(let one, let other):
            guard case .count(let count) = values["count"] else { Catalog.missing(key + " {count}"); return "[" + key + "]" }
            template = count == 1 ? one : other
        case nil: Catalog.missing(key); return "[" + key + "]"
        }
        guard !values.isEmpty || template.contains("{") else { return template }
        // One pass, so braces inside a process name are never expanded.
        var result = "", rest = template[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let name = String(rest[rest.index(after: open)..<close])
            result += rest[..<open]
            if let value = values[name] { result += value.text(in: catalog) }
            else { Catalog.missing(key + " {" + name + "}"); result += "{" + name + "}" }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}

func L(_ key: String, _ values: [String: Phrase.Value] = [:]) -> String { Phrase(key, values).text }

// Numbers, sizes and dates in the chosen language. The log and state files never use these.
extension Double {
    func percent(_ digits: Int = 0) -> String { String(format: "%.\(digits)f%%", locale: Catalog.current.locale, self) }
    func decimal(_ digits: Int) -> String { String(format: "%.\(digits)f", locale: Catalog.current.locale, self) }
}
extension Int64 {
    func size(_ style: ByteCountFormatStyle.Style) -> String {
        formatted(ByteCountFormatStyle(style: style, spellsOutZero: false, locale: Catalog.current.locale))
    }
}
extension Date {
    func formatted(_ style: Date.FormatStyle, in catalog: Catalog) -> String { formatted(style.locale(catalog.locale)) }
}

enum StringTests {
    // Both files must offer the same keys, forms and placeholders.
    static func problems(_ a: [String: Catalog.Entry], _ b: [String: Catalog.Entry]) -> [String] {
        func names(_ text: String) -> Set<String> { Set(text.matches(of: #/\{([a-zA-Z]+)\}/#).map { String($0.1) }) }
        var found = Set(a.keys).symmetricDifference(b.keys).map { "only in one language: " + $0 }
        for (key, entry) in a {
            guard let other = b[key] else { continue }
            if entry.forms.count != other.forms.count { found.append("different plural: " + key); continue }
            let sets = (entry.forms + other.forms).map(names)
            if Set(sets).count != 1 { found.append("different placeholders: " + key) }
            if (entry.forms + other.forms).contains(where: \.isEmpty) { found.append("empty: " + key) }
            if entry.forms.count == 2 && !sets[0].contains("count") { found.append("plural without count: " + key) }
        }
        return found.sorted()
    }
}

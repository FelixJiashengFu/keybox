import Foundation

/// Only literal text supplied by the user. No shell, interpolation, file lookup or URL extraction.
public enum KeyPaste {
    public static let byteLimit = 256 * 1024

    public struct Item {
        public let key: String
        public let variable: String?
    }

    public struct Preview {
        public let candidates: [EnvCandidate]
        public let skipped: Int
        public let repeated: Int
    }

    public enum Error: Swift.Error, LocalizedError {
        case tooLarge, unsupported, multiple
        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "一次最多粘贴 256 KiB、500 项，请分批导入。"
            case .unsupported: return "未识别为单个 Key 或字面量赋值，请检查内容。"
            case .multiple: return "检测到多条内容，请用「智能粘贴」逐项预览。"
            }
        }
    }

    public static func single(_ text: String) throws -> Item {
        let items = try parse(text)
        guard items.count <= 1 else { throw Error.multiple }
        guard let first = items.first, let item = first else { throw Error.unsupported }
        return item
    }

    public static func preview(_ text: String, stored: [ApiEntry]) throws -> Preview {
        let items = try parse(text)
        let storedKeys = Set(stored.map { $0.key.trimmed })
        var seen = Set<String>()
        var rows: [EnvCandidate] = []
        var repeated = 0
        for case let item? in items {
            guard seen.insert(item.key).inserted else { repeated += 1; continue }
            rows.append(EnvCandidate(name: item.variable ?? "", value: item.key, source: "剪贴板", storedKeys: storedKeys))
        }
        return Preview(candidates: rows, skipped: items.count - rows.count - repeated, repeated: repeated)
    }

    private static func parse(_ text: String) throws -> [Item?] {
        guard text.utf8.count <= byteLimit else { throw Error.tooLarge }
        let source = String(text.trimmed.drop(while: { $0 == "\u{FEFF}" })).trimmed
        if source.hasPrefix("{") {
            guard let map = (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any],
                  propertyCount(source) == map.count else {
                throw Error.unsupported
            }
            guard map.count <= 500 else { throw Error.tooLarge }
            return map.keys.sorted().map { literal(map[$0] as? String ?? "", variable: $0) }
        }
        let lines = source.split(whereSeparator: \.isNewline).map { String($0).trimmed }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard lines.count <= 500 else { throw Error.tooLarge }
        return lines.map { parseLine($0, batch: lines.count > 1) }
    }

    // Foundation keeps only one value for duplicate keys. Count top-level separators in
    // validated JSON to reject ambiguous assignments, including differently escaped names.
    private static func propertyCount(_ source: String) -> Int {
        var quoted = false, escaped = false
        var depth = 0, count = 0
        for byte in source.utf8 {
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue } // backslash
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            switch byte {
            case 91, 123: depth += 1
            case 93, 125: depth -= 1
            case 58 where depth == 1: count += 1
            default: break
            }
        }
        return count
    }

    private static func parseLine(_ line: String, batch: Bool) -> Item? {
        let lower = line.lowercased()
        for prefix in ["authorization:", "bearer ", "bearer\t", "x-api-key:", "x-goog-api-key:", "api-key:"] where lower.hasPrefix(prefix) {
            var token = String(line.dropFirst(prefix.count)).trimmed
            if prefix == "authorization:" {
                guard token.lowercased().hasPrefix("bearer ") || token.lowercased().hasPrefix("bearer\t") else { return nil }
                token = String(token.dropFirst(7)).trimmed
            }
            return literal(token, variable: nil)
        }
        let bash = lower.hasPrefix("export ") || lower.hasPrefix("export\t")
        let powershell = lower.hasPrefix("$env:")
        let assignment = String(line.dropFirst(bash ? 7 : powershell ? 5 : 0)).trimmed
        if let eq = assignment.firstIndex(of: "=") {
            let rhs = String(assignment[assignment.index(after: eq)...]).trimmed
            // A raw base64 token can end in "=" or "==".
            let name = String(assignment[..<eq]).trimmed
            if line.utf8.count < 8 && rhs.allSatisfy({ $0 == "=" }) { return nil }
            // literal() validates every assignment name. Only a possible padded
            // raw token needs a name check here to decide which path to take.
            if bash || powershell || !rhs.allSatisfy({ $0 == "=" }) || EnvScanner.isSecretName(name) {
                if let first = rhs.first, first == "'" || first == "\"" {
                    guard let end = rhs.dropFirst().firstIndex(of: first) else { return nil }
                    let tail = String(rhs[rhs.index(after: end)...]).trimmed
                    guard tail.isEmpty || tail.hasPrefix("#") else { return nil }
                    return literal(String(rhs[rhs.index(after: rhs.startIndex)..<end]), variable: name)
                }
                let word = String(rhs.prefix { !$0.isWhitespace })
                let tail = String(rhs.dropFirst(word.count)).trimmed
                guard tail.isEmpty || tail.hasPrefix("#") else { return nil }
                return literal(word, variable: name)
            }
        }
        guard !bash, !powershell, !line.contains(":"), !batch || Providers.guess(fromKey: line) != nil else { return nil }
        return literal(line, variable: nil)
    }

    private static func literal(_ value: String, variable: String?) -> Item? {
        if let variable, !EnvScanner.isSecretName(variable) { return nil }
        guard Snippets.isKey(value), !value.allSatisfy({ $0 == "=" }), !value.contains("://"),
              !value.contains(where: { "$\u{60};|&()<>\"'\\{}".contains($0) }),
              !value.hasPrefix("#"), !value.hasPrefix("["), !value.contains("****"), !value.contains("...") else { return nil }
        return Item(key: value, variable: variable)
    }
}

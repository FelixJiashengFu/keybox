import Foundation

/// Ready-to-paste lines that set an environment variable to a key (same quoting as the Windows version).
public enum Snippets {
    public static func isKey(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 16_384 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func valid(_ name: String, _ value: String) -> Bool {
        isValidName(name) && !value.isEmpty && value.utf8.count <= 16_384 && value.utf8.allSatisfy { (32...126).contains($0) }
    }

    public static func bash(_ name: String, _ value: String) -> String {
        guard valid(name, value) else { return "" }
        return "export \(name)='\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    public static func powerShell(_ name: String, _ value: String) -> String {
        guard valid(name, value) else { return "" }
        return "$env:\(name) = '\(value.replacingOccurrences(of: "'", with: "''"))'"
    }

    public static func dotEnv(_ name: String, _ value: String) -> String {
        guard valid(name, value), !value.contains("$"), !value.contains("\u{60}") else { return "" }
        if value.allSatisfy({ $0.isLetter || $0.isNumber || "-_./+:".contains($0) }) { return "\(name)=\(value)" }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\(name)=\"\(escaped)\""
    }

    public static func isValidName(_ name: String) -> Bool {
        guard name.utf8.count <= 256, let first = name.unicodeScalars.first, first.isASCII,
              first == "_" || CharacterSet.letters.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && ($0 == "_" || CharacterSet.alphanumerics.contains($0)) }
    }
}

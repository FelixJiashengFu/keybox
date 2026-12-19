import Darwin
import Foundation

public struct EnvCandidate: Identifiable, Hashable {
    public let id = UUID()
    public let name: String
    public let value: String
    /// Where it was found: a shell file such as ".zshrc", or "当前环境".
    public let source: String
    public let guess: ProviderPreset?
    public let alreadyStored: Bool
    public let conflict: Bool

    init(name: String, value: String, source: String, storedKeys: Set<String>) {
        self.name = name
        self.value = value
        self.source = source
        let byName = Providers.guess(fromEnvVar: name)
        let byKey = Providers.guess(fromKey: value)
        conflict = byName != nil && byKey != nil && byName != byKey
        guess = conflict ? nil : byName ?? byKey
        alreadyStored = storedKeys.contains(value)
    }
}

/// Finds key-looking variables in the user's shell startup files (~/.zshrc and friends) and in the
/// app's own environment. macOS has no user-level environment store like Windows' HKCU\Environment;
/// those files are where people keep `export OPENAI_API_KEY=…`.
public enum EnvScanner {
    public static let shellFiles = [".zshenv", ".zprofile", ".zshrc", ".bash_profile", ".bashrc", ".profile"]

    static let secretName = try! NSRegularExpression(
        pattern: "(?:^|_)(?:API_?KEY|ACCESS_?KEY|KEY|TOKEN|SECRET|PAT|API_?TOKEN|AUTH_?TOKEN)(?:_[0-9]+)?$", options: [.caseInsensitive])

    public static func looksLikeSecret(_ name: String) -> Bool {
        secretName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
            || Providers.all.contains { !$0.envVar.isEmpty && $0.envVar.caseInsensitiveCompare(name) == .orderedSame }
    }

    public static func isSecretName(_ name: String) -> Bool {
        Snippets.isValidName(name) && looksLikeSecret(name)
    }

    /// `export NAME=value` / `NAME=value` lines with literal values. Values that need the shell to
    /// expand them ($VAR, $(…), `…`) are skipped.
    public static func parseAssignments(_ text: String) -> [(name: String, value: String)] {
        var found: [(name: String, value: String)] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = Substring(raw).drop { $0 == " " || $0 == "\t" }
            if line.hasPrefix("export ") || line.hasPrefix("export\t") {
                line = line.dropFirst(7).drop { $0 == " " || $0 == "\t" }
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<eq])
            guard Snippets.isValidName(name), let value = shellWord(line[line.index(after: eq)...]) else { continue }
            found.append((name, value))
        }
        return found
    }

    /// Reads one shell word: '…' literal, "…" with \-escapes, bare characters up to whitespace or ';'.
    static func shellWord(_ s: Substring) -> String? {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            switch c {
            case " ", "\t", ";":
                return out
            case "'":
                guard let close = s[s.index(after: i)...].firstIndex(of: "'") else { return nil }
                out += s[s.index(after: i)..<close]
                i = s.index(after: close)
                continue
            case "\"":
                var j = s.index(after: i)
                var closed = false
                while j < s.endIndex {
                    let d = s[j]
                    if d == "\"" { closed = true; break }
                    if d == "$" || d == "`" { return nil }
                    if d == "\\", s.index(after: j) < s.endIndex, "\"\\$`".contains(s[s.index(after: j)]) {
                        j = s.index(after: j)
                    }
                    out.append(s[j])
                    j = s.index(after: j)
                }
                guard closed else { return nil }
                i = s.index(after: j)
                continue
            case "\\":
                let next = s.index(after: i)
                guard next < s.endIndex else { return out }
                out.append(s[next])
                i = s.index(after: next)
                continue
            case "$", "`":
                return nil
            default:
                out.append(c)
            }
            i = s.index(after: i)
        }
        return out
    }

    public static func scan(home: URL, environment: [String: String], stored: [ApiEntry]) -> [EnvCandidate] {
        var raw: [(name: String, value: String, source: String)] = []
        for file in shellFiles {
            guard let text = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8) else { continue }
            raw += parseAssignments(text).map { (name: $0.name, value: $0.value, source: "~/" + file) }
        }
        raw += environment.map { (name: $0.key, value: $0.value, source: "当前环境") }

        let storedKeys = Set(stored.map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) })
        var seen = Set<String>()
        var result: [EnvCandidate] = []
        for r in raw {
            let value = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count >= 8, isSecretName(r.name), Snippets.isKey(value), seen.insert(value).inserted else { continue }
            result.append(EnvCandidate(name: r.name, value: value, source: r.source, storedKeys: storedKeys))
        }
        return result.sorted {
            $0.alreadyStored != $1.alreadyStored ? !$0.alreadyStored
                : $0.name.caseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public static func toEntry(_ c: EnvCandidate) -> ApiEntry {
        ApiEntry(name: c.guess?.name ?? (c.name.isEmpty ? "未命名" : c.name), provider: c.guess?.name ?? "", key: c.value,
                 baseUrl: c.guess?.baseUrl ?? "", envVar: c.name.isEmpty ? c.guess?.envVar ?? "" : c.name,
                 consoleUrl: c.guess?.consoleUrl ?? "", notes: c.source == "剪贴板" ? "" : "从 \(c.source) 里的 \(c.name) 导入")
    }
}

/// Reads and writes `export NAME='value'` lines in a shell startup file (normally ~/.zshrc).
public enum ShellProfile {
    public static func zshrc(home: URL) -> URL { home.appendingPathComponent(".zshrc") }

    /// The value the file's last literal assignment of NAME sets, if any.
    public static func value(of name: String, in file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return EnvScanner.parseAssignments(text).last { $0.name == name }?.value
    }

    /// All literal assignments in the file, keeping the last value for each variable name.
    public static func values(in file: URL) -> [String: String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        var map: [String: String] = [:]
        for item in EnvScanner.parseAssignments(text) {
            map[item.name] = item.value
        }
        return map
    }

    /// A symlinked profile must resolve inside the same home directory. Keep both plaintext
    /// files private from the start, including the short interval before the final rename.
    public static func set(_ name: String, to value: String, in file: URL) throws {
        guard EnvScanner.isSecretName(name), Snippets.isKey(value) else { throw CocoaError(.fileWriteInvalidFileName) }
        let home = file.deletingLastPathComponent().resolvingSymlinksInPath()
        let target = home.appendingPathComponent(file.lastPathComponent).resolvingSymlinksInPath()
        guard target.path.hasPrefix(home.path + "/") else { throw CocoaError(.fileWriteNoPermission) }
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: target.path)
        if exists {
            let attrs = try fm.attributesOfItem(atPath: target.path)
            guard (attrs[.type] as? FileAttributeType) == .typeRegular,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
            else { throw CocoaError(.fileWriteNoPermission) }
        }
        let old = exists ? try String(contentsOf: target, encoding: .utf8) : ""
        let line = Snippets.bash(name, value)
        var lines = old.components(separatedBy: "\n")
        var replaced = false
        for i in lines.indices where isAssignment(lines[i], of: name) {
            lines[i] = line
            replaced = true
        }
        var text: String
        if replaced {
            text = lines.joined(separator: "\n")
        } else {
            text = old
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += "\n# added by KeyBox\n" + line + "\n"
        }
        if exists { try writePrivate(old, to: target.appendingPathExtension("keybox.bak")) }
        try writePrivate(text, to: target)
    }

    private static func writePrivate(_ text: String, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".keybox-\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); Darwin.unlink(temp.path) }
        try file.write(contentsOf: Data(text.utf8))
        try file.synchronize()
        guard Darwin.rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func isAssignment(_ line: String, of name: String) -> Bool {
        var s = Substring(line).drop { $0 == " " || $0 == "\t" }
        if s.hasPrefix("export ") || s.hasPrefix("export\t") { s = s.dropFirst(7).drop { $0 == " " || $0 == "\t" } }
        return s.hasPrefix(name + "=")
    }
}

/// Caches parsed assignments from a shell profile file (such as ~/.zshrc) so UI status checks
/// perform O(1) dictionary lookups instead of reading and parsing the file on every render.
public struct ShellProfileCache {
    public struct FileStamp: Equatable {
        let resolvedPath: String
        let modificationDate: Date?
        let fileSize: UInt64?
        let inode: UInt64?

        static func current(for url: URL) -> FileStamp? {
            let resolved = url.resolvingSymlinksInPath()
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path) else {
                return nil
            }
            return FileStamp(
                resolvedPath: resolved.path,
                modificationDate: attrs[.modificationDate] as? Date,
                fileSize: (attrs[.size] as? NSNumber)?.uint64Value,
                inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            )
        }
    }

    public private(set) var url: URL
    public private(set) var values: [String: String] = [:]
    public private(set) var readCount = 0

    private var stamp: FileStamp?
    private var hasLoaded = false

    public init(url: URL) {
        self.url = url
    }

    /// O(1) lookup of a cached variable value without touching disk.
    public func value(for name: String) -> String? {
        values[name]
    }

    /// Updates the target file URL and reloads the cache immediately.
    @discardableResult
    public mutating func setURL(_ newURL: URL) -> Bool {
        url = newURL
        return refresh(force: true)
    }

    /// Reloads from disk when `force` is true or when the file's metadata has changed.
    /// Returns true if the cached assignment map changed.
    @discardableResult
    public mutating func refresh(force: Bool = false) -> Bool {
        let currentStamp = FileStamp.current(for: url)
        if !force && hasLoaded && currentStamp == stamp {
            return false
        }
        stamp = currentStamp
        hasLoaded = true
        let updated: [String: String]
        if currentStamp == nil {
            updated = [:]
        } else {
            readCount += 1
            updated = ShellProfile.values(in: url)
        }
        let changed = updated != values
        values = updated
        return changed
    }

    /// Clears cached assignments and metadata (e.g. when the vault locks).
    public mutating func clear() {
        values = [:]
        stamp = nil
        hasLoaded = false
    }
}

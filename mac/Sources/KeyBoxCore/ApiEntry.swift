import Foundation

/// One stored key. Field names match the Windows version's JSON (camelCase).
public struct ApiEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    public var name = ""
    public var provider = ""
    public var key = ""
    public var baseUrl = ""
    public var envVar = ""
    public var consoleUrl = ""
    public var notes = ""
    public var created = Date()
    public var updated = Date()
    public var lastCopied: Date?
    /// Pinned entries sort before the rest. Omitted from JSON while false, like the Windows version.
    public var pinned = false

    public init(name: String = "", provider: String = "", key: String = "", baseUrl: String = "",
                envVar: String = "", consoleUrl: String = "", notes: String = "") {
        self.name = name
        self.provider = provider
        self.key = key
        self.baseUrl = baseUrl
        self.envVar = envVar
        self.consoleUrl = consoleUrl
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, name, provider, key, baseUrl, envVar, consoleUrl, notes, created, updated, lastCopied, pinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl) ?? ""
        envVar = try c.decodeIfPresent(String.self, forKey: .envVar) ?? ""
        consoleUrl = try c.decodeIfPresent(String.self, forKey: .consoleUrl) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? created
        lastCopied = try c.decodeIfPresent(Date.self, forKey: .lastCopied)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(provider, forKey: .provider)
        try c.encode(key, forKey: .key)
        try c.encode(baseUrl, forKey: .baseUrl)
        try c.encode(envVar, forKey: .envVar)
        try c.encode(consoleUrl, forKey: .consoleUrl)
        try c.encode(notes, forKey: .notes)
        try c.encode(created, forKey: .created)
        try c.encode(updated, forKey: .updated)
        try c.encodeIfPresent(lastCopied, forKey: .lastCopied)
        if pinned { try c.encode(true, forKey: .pinned) }
    }

    public var displayName: String {
        let n = name.trimmed, p = provider.trimmed
        return !n.isEmpty ? n : !p.isEmpty ? p : "未命名"
    }

    public var initial: String { String(displayName.prefix(1)).uppercased() }

    public var subtitle: String { [provider.trimmed, envVar.trimmed].filter { !$0.isEmpty }.joined(separator: " · ") }

    public var color: String { Providers.color(for: provider, fallbackSeed: displayName) }

    public var maskedKey: String { ApiEntry.mask(key) }

    public var pinLabel: String { pinned ? "取消置顶" : "置顶" }
    public var pinSymbol: String { pinned ? "pin.fill" : "pin" }

    public static func mask(_ secret: String) -> String {
        let s = secret.trimmed
        if s.isEmpty { return "（空）" }
        if s.count <= 12 { return String(repeating: "•", count: 10) }
        return String(s.prefix(4)) + String(repeating: "•", count: 12) + String(s.suffix(4))
    }

    /// Copies the user-editable fields, trimmed the same way the Windows version does.
    public mutating func copyFields(from other: ApiEntry) {
        name = other.name.trimmed
        provider = other.provider.trimmed
        key = other.key.trimmed
        baseUrl = other.baseUrl.trimmed
        envVar = other.envVar.trimmed
        consoleUrl = other.consoleUrl.trimmed
        notes = other.notes.replacing(#/\s+$/#, with: "")
    }

    public static func searchTerms(for query: String) -> [Substring] {
        query.split(separator: " ")
    }

    public func matches<S: StringProtocol>(terms: [S]) -> Bool {
        guard !terms.isEmpty else { return true }
        return terms.allSatisfy { t in
            name.range(of: t, options: [.caseInsensitive]) != nil
                || provider.range(of: t, options: [.caseInsensitive]) != nil
                || envVar.range(of: t, options: [.caseInsensitive]) != nil
                || baseUrl.range(of: t, options: [.caseInsensitive]) != nil
                || notes.range(of: t, options: [.caseInsensitive]) != nil
        }
    }

    /// Compares the trimmed user-editable fields against another entry snapshot.
    public func hasSameEditableFields(as other: ApiEntry) -> Bool {
        name.trimmed == other.name.trimmed
            && provider.trimmed == other.provider.trimmed
            && key.trimmed == other.key.trimmed
            && baseUrl.trimmed == other.baseUrl.trimmed
            && envVar.trimmed == other.envVar.trimmed
            && consoleUrl.trimmed == other.consoleUrl.trimmed
            && notes.replacing(#/\s+$/#, with: "")
                == other.notes.replacing(#/\s+$/#, with: "")
    }

    /// Creates a fresh unsaved draft carrying this entry's non-secret configuration (key cleared).
    public func duplicateDraft() -> ApiEntry {
        ApiEntry(
            name: displayName + " 副本",
            provider: provider,
            key: "",
            baseUrl: baseUrl,
            envVar: envVar,
            consoleUrl: consoleUrl,
            notes: notes
        )
    }

    /// Formats a concise Chinese relative age with a rotation reminder past 180 days.
    public static func relativeAge(from updated: Date, now: Date = Date()) -> String {
        let days = max(0, Int(now.timeIntervalSince(updated) / 86_400))
        if days == 0 { return "今天" }
        if days < 30 { return "\(days) 天前" }
        if days < VaultStats.staleDaysThreshold { return "\(days / 30) 个月前" }
        return "\(days) 天前 · 建议检查轮换"
    }

    public func matches(_ query: String, filter: EntryFilter) -> Bool {
        if filter == .pinned && !pinned { return false }
        if filter == .testable && !KeyTester.canTest(self) { return false }
        return matches(query)
    }

    public func matches(_ query: String) -> Bool {
        matches(terms: Self.searchTerms(for: query))
    }
}

public enum EntryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case testable

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .pinned: return "置顶"
        case .testable: return "可测"
        }
    }
}

public enum EntryFilterCopy {
    public static func isFiltered(query: String, filter: EntryFilter) -> Bool {
        filter != .all || !query.trimmed.isEmpty
    }

    public static func sidebarEmptyHint(totalEntries: Int, query: String, filter: EntryFilter) -> String {
        if totalEntries == 0 { return "保存的 Key 会列在这里" }
        let hasQuery = !query.trimmed.isEmpty
        if filter == .all { return hasQuery ? "没有匹配的 Key" : "当前筛选下没有 Key" }
        return hasQuery ? "「\(filter.label)」筛选下没有匹配的 Key" : "「\(filter.label)」筛选下没有 Key"
    }

    public static func detailEmptyDescription(totalEntries: Int, visibleEntries: Int, query: String, filter: EntryFilter) -> String {
        if totalEntries == 0 {
            return "粘贴单个 Key、请求头、.env 或 JSON。先在本机识别，再由你确认保存。"
        }
        if visibleEntries > 0 {
            return "在左边选一个，或者换个搜索词。"
        }
        let hasQuery = !query.trimmed.isEmpty
        if filter == .all {
            return hasQuery ? "当前搜索没有匹配的 Key，可以换个搜索词或重置筛选。" : "在左边选一个，或者换个搜索词。"
        }
        return hasQuery
            ? "当前「\(filter.label)」筛选与搜索隐藏了全部 Key，可重置筛选查看全部。"
            : "当前「\(filter.label)」筛选隐藏了全部 Key，可重置筛选查看全部。"
    }
}

public struct VaultStats: Equatable, Sendable {
    public static let staleDaysThreshold = 180
    public static let empty = VaultStats(total: 0, pinned: 0, testable: 0, missingEnvVar: 0, stale: 0)

    public let total: Int
    public let pinned: Int
    public let testable: Int
    public let missingEnvVar: Int
    public let stale: Int

    public static func compute(_ entries: [ApiEntry], now: Date = Date()) -> VaultStats {
        var pinned = 0
        var testable = 0
        var missingEnv = 0
        var stale = 0
        let threshold = TimeInterval(staleDaysThreshold * 86_400)
        for entry in entries {
            if entry.pinned { pinned += 1 }
            if KeyTester.canTest(entry) { testable += 1 }
            if entry.envVar.trimmed.isEmpty { missingEnv += 1 }
            if now.timeIntervalSince(entry.updated) >= threshold { stale += 1 }
        }
        return VaultStats(total: entries.count, pinned: pinned, testable: testable, missingEnvVar: missingEnv, stale: stale)
    }

    public var summary: String {
        guard total > 0 else { return "暂无条目" }
        return "共 \(total) 个 · 置顶 \(pinned) · 可测 \(testable) · 未填变量名 \(missingEnvVar) · 超 \(Self.staleDaysThreshold) 天未更新 \(stale)"
    }
}

/// Caches aggregate vault statistics so unrelated UI updates do not re-scan every entry.
public struct VaultStatsCache {
    public private(set) var stats: VaultStats = .empty
    public private(set) var computeCount = 0

    private var cachedEntries: [ApiEntry] = []
    private var cachedDay: Date?
    private var hasComputed = false

    public init() {}

    @discardableResult
    public mutating func update(entries: [ApiEntry], now: Date = Date(), calendar: Calendar = .current) -> VaultStats {
        let day = calendar.startOfDay(for: now)
        if hasComputed && cachedDay == day && cachedEntries == entries {
            return stats
        }
        cachedEntries = entries
        cachedDay = day
        hasComputed = true
        computeCount += 1
        stats = VaultStats.compute(entries, now: now)
        return stats
    }
}

/// Caches the filtered and locale-sorted entry list so unrelated UI updates do not re-sort.
public struct EntryFilterCache {
    public static let sortLocale = Locale(identifier: "zh_CN")

    public private(set) var filtered: [ApiEntry] = []
    public private(set) var sortCount = 0

    private var cachedEntries: [ApiEntry] = []
    private var cachedQuery = ""
    private var cachedFilter: EntryFilter = .all
    private var hasComputed = false

    public init() {}

    public static func filterAndSort(_ entries: [ApiEntry], query: String, filter: EntryFilter = .all) -> [ApiEntry] {
        let terms = ApiEntry.searchTerms(for: query)
        let matched = entries.filter { entry in
            if filter == .pinned && !entry.pinned { return false }
            if filter == .testable && !KeyTester.canTest(entry) { return false }
            return terms.isEmpty || entry.matches(terms: terms)
        }
        return matched.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.displayName.compare($1.displayName, locale: sortLocale) == .orderedAscending
        }
    }

    @discardableResult
    public mutating func update(entries: [ApiEntry], query: String, filter: EntryFilter = .all) -> [ApiEntry] {
        if hasComputed && cachedQuery == query && cachedFilter == filter && cachedEntries == entries {
            return filtered
        }
        cachedEntries = entries
        cachedQuery = query
        cachedFilter = filter
        hasComputed = true
        sortCount += 1
        filtered = Self.filterAndSort(entries, query: query, filter: filter)
        return filtered
    }
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

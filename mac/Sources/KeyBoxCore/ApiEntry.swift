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
    public var secretRotatedAt: Date?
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
        case id, name, provider, key, baseUrl, envVar, consoleUrl, notes, created, updated, secretRotatedAt, lastCopied, pinned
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
        secretRotatedAt = try c.decodeIfPresent(Date.self, forKey: .secretRotatedAt)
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
        try c.encodeIfPresent(secretRotatedAt, forKey: .secretRotatedAt)
        try c.encodeIfPresent(lastCopied, forKey: .lastCopied)
        if pinned { try c.encode(true, forKey: .pinned) }
    }

    /// Effective timestamp of the last secret rotation, falling back to `updated` (which itself falls back to `created`).
    public var effectiveSecretRotatedAt: Date { secretRotatedAt ?? updated }

    public func secretAgeDays(now: Date = Date(), calendar: Calendar = .current) -> Int {
        Self.calendarDays(from: effectiveSecretRotatedAt, to: now, calendar: calendar)
    }

    public func isStale(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        secretAgeDays(now: now, calendar: calendar) >= VaultStats.staleDaysThreshold
    }

    /// Counts days the way people do: last night is one day ago this morning, even if only hours passed.
    static func calendarDays(from: Date, to now: Date, calendar: Calendar) -> Int {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: now)).day
        return max(0, days ?? 0)
    }

    public var isMissingEnvVar: Bool { envVar.trimmed.isEmpty }

    /// Applies a validated draft to create a new entry or update an existing one.
    /// Sets `secretRotatedAt` on new entries and on edits only when the trimmed `key` changes;
    /// metadata-only edits preserve the effective rotation timestamp so stale status is not reset.
    public static func applyEdit(existing: ApiEntry?, draft: ApiEntry, now: Date = Date()) -> ApiEntry {
        var prepared = draft
        if prepared.name.trimmed.isEmpty { prepared.name = prepared.displayName }
        if var target = existing {
            let keyChanged = target.key.trimmed != prepared.key.trimmed
            let preservedRotation = target.effectiveSecretRotatedAt
            target.copyFields(from: prepared)
            target.updated = now
            target.secretRotatedAt = keyChanged ? now : preservedRotation
            return target
        } else {
            var fresh = ApiEntry()
            fresh.copyFields(from: prepared)
            fresh.created = now
            fresh.updated = now
            fresh.secretRotatedAt = now
            return fresh
        }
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
        let shown = s.count < 20 ? 2 : 4 // never give away half of a shorter key
        return String(s.prefix(shown)) + String(repeating: "•", count: 12) + String(s.suffix(shown))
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
        // Any whitespace separates terms, including the full-width space a Chinese IME types.
        query.split(whereSeparator: \.isWhitespace)
    }

    public func matches<S: StringProtocol>(terms: [S]) -> Bool {
        terms.allSatisfy { t in
            let term = String(t)
            let ascii = term.utf8.allSatisfy { $0 < 128 }
            func contains(_ field: String) -> Bool {
                guard !field.isEmpty else { return false }
                // NSString is faster on ASCII. Keep Swift's grapheme boundaries and
                // Unicode case folding for both non-ASCII queries and non-ASCII fields.
                if ascii && field.utf8.allSatisfy({ $0 < 128 }) {
                    return (field as NSString).range(of: term, options: .caseInsensitive).location != NSNotFound
                }
                return field.range(of: term, options: .caseInsensitive) != nil
            }
            return contains(name) || contains(provider) || contains(envVar) || contains(baseUrl) || contains(notes)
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

    /// "X" → "X 副本" → "X 副本 2", instead of stacking suffixes when a copy is copied.
    static func nextCopyName(_ name: String, takenNames: [String]) -> String {
        let stem = name.replacing(#/ 副本(?: [0-9]+)?$/#, with: "")
        let taken = Set(takenNames.map { $0.lowercased() })
        var candidate = stem + " 副本"
        var n = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(stem) 副本 \(n)"
            n += 1
        }
        return candidate
    }

    /// Creates a fresh unsaved draft carrying this entry's non-secret configuration (key cleared).
    public func duplicateDraft(takenNames: [String] = []) -> ApiEntry {
        ApiEntry(
            name: Self.nextCopyName(displayName, takenNames: takenNames),
            provider: provider,
            key: "",
            baseUrl: baseUrl,
            envVar: envVar,
            consoleUrl: consoleUrl,
            notes: notes
        )
    }

    /// Formats a concise Chinese relative age with a rotation reminder past 180 days.
    public static func relativeAge(from updated: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendarDays(from: updated, to: now, calendar: calendar)
        if days == 0 { return "今天" }
        if days == 1 { return "昨天" }
        if days < 30 { return "\(days) 天前" }
        if days < VaultStats.staleDaysThreshold { return "\(days / 30) 个月前" }
        return "\(days) 天前 · 建议检查轮换"
    }

    public static func relativeAge(for entry: ApiEntry, now: Date = Date(), calendar: Calendar = .current) -> String {
        relativeAge(from: entry.effectiveSecretRotatedAt, now: now, calendar: calendar)
    }

    public func matches(_ query: String, filter: EntryFilter, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        matches(filter: filter, now: now, calendar: calendar) && matches(query)
    }

    fileprivate func matches(filter: EntryFilter, now: Date, calendar: Calendar = .current) -> Bool {
        switch filter {
        case .all: return true
        case .pinned: return pinned
        case .testable: return KeyTester.canTest(self)
        case .stale: return isStale(now: now, calendar: calendar)
        case .missingEnvVar: return isMissingEnvVar
        }
    }

    public func matches(_ query: String) -> Bool {
        matches(terms: Self.searchTerms(for: query))
    }
}

public enum EntryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case testable
    case stale
    case missingEnvVar

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .pinned: return "置顶"
        case .testable: return "可测"
        case .stale: return "待轮换"
        case .missingEnvVar: return "缺变量名"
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

    public static func compute(_ entries: [ApiEntry], now: Date = Date(), calendar: Calendar = .current) -> VaultStats {
        var pinned = 0
        var testable = 0
        var missingEnv = 0
        var stale = 0
        for entry in entries {
            if entry.pinned { pinned += 1 }
            if KeyTester.canTest(entry) { testable += 1 }
            if entry.isMissingEnvVar { missingEnv += 1 }
            if entry.isStale(now: now, calendar: calendar) { stale += 1 }
        }
        return VaultStats(total: entries.count, pinned: pinned, testable: testable, missingEnvVar: missingEnv, stale: stale)
    }

    public var summary: String {
        guard total > 0 else { return "暂无条目" }
        return "共 \(total) 个 · 置顶 \(pinned) · 可测 \(testable) · 未填变量名 \(missingEnvVar) · 超 \(Self.staleDaysThreshold) 天未轮换 \(stale)"
    }
}

// A copy (or rolling its timestamp back after a failed save) updates the detail view,
// but cannot change the order, filter membership, search results or counts.
private extension Array where Element == ApiEntry {
    func matchesIgnoringCopyTimes(_ other: Self) -> Bool {
        count == other.count && elementsEqual(other) { old, new in
            var adjusted = old
            adjusted.lastCopied = new.lastCopied
            return adjusted == new
        }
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
        if hasComputed && cachedDay == day &&
            (cachedEntries == entries || cachedEntries.matchesIgnoringCopyTimes(entries)) {
            cachedEntries = entries
            return stats
        }
        cachedEntries = entries
        cachedDay = day
        hasComputed = true
        computeCount += 1
        stats = VaultStats.compute(entries, now: now, calendar: calendar)
        return stats
    }
}

/// A filter or search only removes rows from the pinned, locale-sorted order.
/// Keep indices into the current snapshot, not extra copies of the secrets.
public struct EntryFilterCache {
    public static let sortLocale = Locale(identifier: "zh_CN")

    public private(set) var filtered: [ApiEntry] = []
    public private(set) var sortCount = 0

    private var cachedEntries: [ApiEntry] = []
    private var order: [Int] = []
    private var candidates: [Int] = []
    private var visible: [Int] = []
    private var cachedQuery = ""
    private var cachedFilter: EntryFilter = .all
    private var cachedStaleDay: Date?
    private var hasComputed = false

    public init() {}

    public static func filterAndSort(_ entries: [ApiEntry], query: String, filter: EntryFilter = .all, now: Date = Date()) -> [ApiEntry] {
        var cache = EntryFilterCache()
        return cache.update(entries: entries, query: query, filter: filter, now: now)
    }

    private static func sortedIndices(_ entries: [ApiEntry]) -> [Int] {
        let names = entries.map(\.displayName)
        return entries.indices.sorted {
            if entries[$0].pinned != entries[$1].pinned { return entries[$0].pinned }
            return names[$0].compare(names[$1], locale: sortLocale) == .orderedAscending
        }
    }

    @discardableResult
    public mutating func update(entries: [ApiEntry], query: String, filter: EntryFilter = .all, now: Date = Date(), calendar: Calendar = .current) -> [ApiEntry] {
        let staleDay = filter == .stale ? calendar.startOfDay(for: now) : nil
        let changed = cachedEntries != entries
        let rebuild = !hasComputed || (changed && !cachedEntries.matchesIgnoringCopyTimes(entries))
        let refilter = rebuild || cachedFilter != filter || cachedStaleDay != staleDay
        let search = refilter || cachedQuery != query
        guard changed || search else { return filtered }

        if rebuild {
            order = Self.sortedIndices(entries)
            sortCount += 1
        }
        if refilter {
            candidates = filter == .all ? order : order.filter { entries[$0].matches(filter: filter, now: now, calendar: calendar) }
        }
        if search {
            let terms = ApiEntry.searchTerms(for: query).map(String.init)
            visible = terms.isEmpty ? candidates : candidates.filter { entries[$0].matches(terms: terms) }
        }
        cachedEntries = entries
        cachedQuery = query
        cachedFilter = filter
        cachedStaleDay = staleDay
        hasComputed = true
        filtered = visible.map { entries[$0] }
        return filtered
    }
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

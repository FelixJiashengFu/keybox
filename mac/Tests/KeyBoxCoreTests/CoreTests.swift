import Foundation
import XCTest
@testable import KeyBoxCore

final class ProvidersTests: XCTestCase {
    func testGuessFromKeyPrefix() {
        XCTAssertEqual(Providers.guess(fromKey: "sk-ant-api03-xyz")?.name, "Anthropic")
        XCTAssertEqual(Providers.guess(fromKey: "sk-or-v1-abc")?.name, "OpenRouter")
        XCTAssertEqual(Providers.guess(fromKey: "sk-proj-abc")?.name, "OpenAI")
        XCTAssertEqual(Providers.guess(fromKey: "github_pat_11ABC")?.name, "GitHub")
        XCTAssertEqual(Providers.guess(fromKey: "AIzaSyA-1234")?.name, "Google Gemini")
        XCTAssertNil(Providers.guess(fromKey: "sk-0123456789"))
    }

    func testGuessFromEnvVar() {
        XCTAssertEqual(Providers.guess(fromEnvVar: "DEEPSEEK_API_KEY")?.name, "DeepSeek")
        XCTAssertEqual(Providers.guess(fromEnvVar: "HF_TOKEN")?.name, "Hugging Face")
        XCTAssertEqual(Providers.guess(fromEnvVar: "GH_TOKEN")?.name, "GitHub")
        XCTAssertNotEqual(Providers.guess(fromEnvVar: "MY_HF_TOKEN")?.name, "Hugging Face")
    }

    func testColours() {
        XCTAssertEqual(Providers.color(for: "DeepSeek", fallbackSeed: "x"), "#4D6BFE")
        XCTAssertEqual(Providers.color(for: "Foo Cloud", fallbackSeed: "x"), Providers.color(for: "foo cloud", fallbackSeed: "y"))
    }

    func testMaskAndSearch() {
        XCTAssertEqual(ApiEntry.mask("sk-0123456789abcdefWXYZ"), "sk-0" + String(repeating: "•", count: 12) + "WXYZ")
        XCTAssertEqual(ApiEntry.mask("abcdefghijklmnop"), "ab" + String(repeating: "•", count: 12) + "op")
        XCTAssertEqual(ApiEntry.mask("short123"), String(repeating: "•", count: 10))
        let e = ApiEntry(name: "工作账号", provider: "OpenAI", envVar: "OPENAI_API_KEY", notes: "MolAstria 用")
        XCTAssertTrue(e.matches("openai molastria"))
        XCTAssertFalse(e.matches("openai deepseek"))
    }

    func testPreTokenizedSearchEquivalence() {
        let entries = [
            ApiEntry(name: "工作账号", provider: "OpenAI", baseUrl: "https://api.openai.com/v1", envVar: "OPENAI_API_KEY", notes: "MolAstria 用"),
            ApiEntry(name: "DeepSeek 主账号", provider: "DeepSeek", baseUrl: "https://api.deepseek.com", envVar: "DEEPSEEK_API_KEY", notes: "每月看余额"),
            ApiEntry(name: "本地代理", provider: "", baseUrl: "http://localhost:8080/v1", envVar: "LOCAL_API_KEY", notes: "测试环境"),
        ]
        let queries = [
            "",
            "   ",
            "openai",
            "OPENAI molastria",
            "deepseek 余额",
            "LOCALHOST:8080 测试",
            "openai deepseek",
            "OPENAI_API_KEY api.openai.com",
            "  multi   space   query  ",
        ]
        for query in queries {
            let terms = ApiEntry.searchTerms(for: query)
            for entry in entries {
                XCTAssertEqual(
                    entry.matches(terms: terms),
                    entry.matches(query),
                    "Mismatch for query '\(query)' on entry '\(entry.name)'"
                )
            }
        }
    }

    func testSearchPreservesUnicodeBoundariesAndExcludesSecrets() {
        let entry = ApiEntry(name: "工作👩‍💻", provider: "OpenAI", key: "hidden-credential",
                             baseUrl: "https://example.test/v1", envVar: "PROJECT_TOKEN",
                             consoleUrl: "https://console-only.test", notes: "Cafe\u{301} · Straße")
        let fields = [entry.name, entry.provider, entry.baseUrl, entry.envVar, entry.notes]
        for query in ["PROJECT　v1", "café", "STRASSE", "👩", "👩‍💻", "\u{301}", "工作 openai",
                      "hidden-credential", "console-only", "EXAMPLE.TEST\tproj", "", " \n"] {
            let expected = ApiEntry.searchTerms(for: query).allSatisfy { term in
                fields.contains { $0.range(of: term, options: .caseInsensitive) != nil }
            }
            XCTAssertEqual(entry.matches(query), expected, query)
        }
    }

    func testEntryFilterCacheOrderingAndCachingRegression() {
        var pinned = ApiEntry(name: "张伟", provider: "OpenAI", key: "sk-1")
        pinned.pinned = true
        let beta = ApiEntry(name: "Beta", provider: "DeepSeek", key: "sk-2")
        let alpha = ApiEntry(name: "Alpha", provider: "Anthropic", key: "sk-3")
        let entries = [beta, pinned, alpha]

        var cache = EntryFilterCache()
        let first = cache.update(entries: entries, query: "")
        XCTAssertEqual(first.map(\.id), [pinned.id, alpha.id, beta.id])
        XCTAssertEqual(cache.sortCount, 1)

        // Repeated reads and unchanged updates must not re-sort.
        for _ in 0..<20 {
            XCTAssertEqual(cache.filtered.count, 3)
            _ = cache.update(entries: entries, query: "")
        }
        XCTAssertEqual(cache.sortCount, 1, "Unchanged entries/query must not trigger re-sorting")

        // Typing, backspacing and switching filters preserve the same stable order.
        XCTAssertEqual(cache.update(entries: entries, query: "a"), first)
        XCTAssertEqual(cache.update(entries: entries, query: "al"), [alpha])
        XCTAssertEqual(cache.update(entries: entries, query: "", filter: .pinned), [pinned])
        XCTAssertEqual(cache.update(entries: entries, query: ""), first)
        XCTAssertEqual(cache.sortCount, 1)

        var edited = entries
        edited[0].name = "Aardvark"
        XCTAssertEqual(cache.update(entries: edited, query: ""), [pinned, edited[0], alpha])
        XCTAssertEqual(cache.sortCount, 2)
        edited[2].pinned = true
        let bothPinned = cache.update(entries: edited, query: "", filter: .pinned)
        XCTAssertEqual(Set(bothPinned.map(\.id)), Set([pinned.id, alpha.id]))
        XCTAssertEqual(cache.update(entries: edited, query: "").last, edited[0])
        XCTAssertEqual(cache.sortCount, 3)
        XCTAssertEqual(cache.update(entries: [], query: ""), [])
        XCTAssertTrue(cache.filtered.isEmpty)
    }

    func testFilteredRowsAndStatsFollowCopyAndRollbackWithoutRebuilding() {
        var entries = [ApiEntry(name: "工作", provider: "OpenAI", key: "sample", notes: "Project"),
                       ApiEntry(name: "Home", provider: "Custom", key: "other")]
        var cache = EntryFilterCache()
        var stats = VaultStatsCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let initial = stats.update(entries: entries, now: now)
        for stamp in [nil, now, nil] as [Date?] {
            entries[0].lastCopied = stamp
            entries[1].lastCopied = stamp
            XCTAssertEqual(cache.update(entries: entries, query: "工作　PROJ", filter: .testable, now: now), [entries[0]])
            XCTAssertEqual(stats.update(entries: entries, now: now), initial)
        }
        XCTAssertEqual(cache.sortCount, 1)
        XCTAssertEqual(stats.computeCount, 1)

        entries[0].key = "invalid key"
        XCTAssertTrue(cache.update(entries: entries, query: "工作　PROJ", filter: .testable, now: now).isEmpty)
        XCTAssertEqual(stats.update(entries: entries, now: now).testable, 0)
        XCTAssertEqual(stats.computeCount, 2)
    }

    func testStaleFilterCrossesMidnightAndKeepsOrder() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        var entry = ApiEntry(name: "Project")
        entry.secretRotatedAt = try XCTUnwrap(calendar.date(byAdding: .day, value: -179, to: today))
        var cache = EntryFilterCache()
        XCTAssertTrue(cache.update(entries: [entry], query: "pro", filter: .stale, now: today).isEmpty)
        XCTAssertEqual(cache.update(entries: [entry], query: "pro", filter: .stale, now: tomorrow), [entry])
        XCTAssertTrue(cache.update(entries: [entry], query: "pro", filter: .stale, now: today).isEmpty)
        XCTAssertEqual(cache.sortCount, 1)
    }

    func testStaleRolloverAcrossMidnightAndTimezoneUpdatesStatsAndFilter() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))

        // Rotated at 2026-01-01 12:00 UTC. At 2026-06-29 23:59 UTC it is 179 calendar days old in UTC,
        // 180 calendar days old at 2026-06-30 00:00 UTC, and already 180 calendar days old at 2026-06-29 23:59 UTC in UTC+9.
        let rotatedAt = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))
        let beforeMidnight = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 6, day: 29, hour: 23, minute: 59)))
        let afterMidnight = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 6, day: 30, hour: 0, minute: 0)))

        var entry = ApiEntry(name: "Rollover", provider: "OpenAI", key: "sk-proj-rollover", envVar: "OPENAI_API_KEY")
        entry.secretRotatedAt = rotatedAt

        XCTAssertEqual(entry.secretAgeDays(now: beforeMidnight, calendar: utc), 179)
        XCTAssertFalse(entry.isStale(now: beforeMidnight, calendar: utc))
        XCTAssertEqual(entry.secretAgeDays(now: afterMidnight, calendar: utc), 180)
        XCTAssertTrue(entry.isStale(now: afterMidnight, calendar: utc))
        XCTAssertEqual(entry.secretAgeDays(now: beforeMidnight, calendar: tokyo), 180)
        XCTAssertTrue(entry.isStale(now: beforeMidnight, calendar: tokyo))

        var statsCache = VaultStatsCache()
        var filterCache = EntryFilterCache()
        XCTAssertEqual(statsCache.update(entries: [entry], now: beforeMidnight, calendar: utc).stale, 0)
        XCTAssertTrue(filterCache.update(entries: [entry], query: "", filter: .stale, now: beforeMidnight, calendar: utc).isEmpty)

        // Crossing midnight invalidates both caches without changing the entry value.
        XCTAssertEqual(statsCache.update(entries: [entry], now: afterMidnight, calendar: utc).stale, 1)
        XCTAssertEqual(filterCache.update(entries: [entry], query: "", filter: .stale, now: afterMidnight, calendar: utc), [entry])
        XCTAssertEqual(statsCache.computeCount, 2)

        // Timezone shift at the same instant also invalidates the cached day token.
        var tzStats = VaultStatsCache()
        var tzFilter = EntryFilterCache()
        XCTAssertEqual(tzStats.update(entries: [entry], now: beforeMidnight, calendar: utc).stale, 0)
        XCTAssertTrue(tzFilter.update(entries: [entry], query: "", filter: .stale, now: beforeMidnight, calendar: utc).isEmpty)
        XCTAssertEqual(tzStats.update(entries: [entry], now: beforeMidnight, calendar: tokyo).stale, 1)
        XCTAssertEqual(tzFilter.update(entries: [entry], query: "", filter: .stale, now: beforeMidnight, calendar: tokyo), [entry])
    }

    func testEntryFilterCache500EntriesPerformance() {
        let entries: [ApiEntry] = (0..<500).map { i in
            var entry = ApiEntry(
                name: "Entry \(String(format: "%03d", 500 - i))",
                provider: i % 2 == 0 ? "OpenAI" : "DeepSeek",
                key: "sk-synthetic-\(i)",
                baseUrl: "https://api.example\(i % 10).com/v1",
                envVar: "SYNTHETIC_\(i)_API_KEY",
                notes: "Synthetic note #\(i)"
            )
            entry.pinned = (i % 50 == 0)
            return entry
        }

        var cache = EntryFilterCache()
        _ = cache.update(entries: entries, query: "deepseek 2")
        XCTAssertEqual(cache.sortCount, 1)
        let expected = entries.filter { $0.matches("deepseek 2") }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.displayName.compare($1.displayName, locale: EntryFilterCache.sortLocale) == .orderedAscending
        }
        XCTAssertEqual(cache.filtered, expected)

        // Simulate 20 unrelated UI updates reading cached filtered state.
        for _ in 0..<20 {
            XCTAssertEqual(cache.filtered.count, expected.count)
        }
        for query in ["", "d", "de", "deep", "deepseek", "deepseek　2", "deepseek 2"] {
            _ = cache.update(entries: entries, query: query)
        }
        XCTAssertEqual(cache.filtered, expected)
        XCTAssertEqual(cache.sortCount, 1)
    }

    func testEntryFilterCopyMentionsActiveFilterAndSearch() {
        XCTAssertFalse(EntryFilterCopy.isFiltered(query: "", filter: .all))
        XCTAssertFalse(EntryFilterCopy.isFiltered(query: "   ", filter: .all))
        XCTAssertTrue(EntryFilterCopy.isFiltered(query: "deep", filter: .all))
        XCTAssertTrue(EntryFilterCopy.isFiltered(query: "", filter: .pinned))
        XCTAssertTrue(EntryFilterCopy.isFiltered(query: "", filter: .testable))

        XCTAssertEqual(EntryFilterCopy.sidebarEmptyHint(totalEntries: 0, query: "", filter: .all), "保存的 Key 会列在这里")
        XCTAssertEqual(EntryFilterCopy.sidebarEmptyHint(totalEntries: 3, query: "xyz", filter: .all), "没有匹配的 Key")
        XCTAssertTrue(EntryFilterCopy.sidebarEmptyHint(totalEntries: 3, query: "", filter: .pinned).contains("置顶"))
        XCTAssertTrue(EntryFilterCopy.sidebarEmptyHint(totalEntries: 3, query: "", filter: .testable).contains("可测"))
        XCTAssertTrue(EntryFilterCopy.sidebarEmptyHint(totalEntries: 3, query: "xyz", filter: .pinned).contains("置顶"))

        XCTAssertTrue(EntryFilterCopy.detailEmptyDescription(totalEntries: 0, visibleEntries: 0, query: "", filter: .all).contains("粘贴"))
        XCTAssertEqual(EntryFilterCopy.detailEmptyDescription(totalEntries: 3, visibleEntries: 2, query: "", filter: .all), "在左边选一个，或者换个搜索词。")
        XCTAssertTrue(EntryFilterCopy.detailEmptyDescription(totalEntries: 3, visibleEntries: 0, query: "xyz", filter: .all).contains("重置筛选"))
        XCTAssertTrue(EntryFilterCopy.detailEmptyDescription(totalEntries: 3, visibleEntries: 0, query: "", filter: .pinned).contains("置顶"))
        XCTAssertTrue(EntryFilterCopy.detailEmptyDescription(totalEntries: 3, visibleEntries: 0, query: "", filter: .testable).contains("可测"))
        XCTAssertTrue(EntryFilterCopy.detailEmptyDescription(totalEntries: 3, visibleEntries: 0, query: "xyz", filter: .testable).contains("可测"))
    }
}

final class SnippetsTests: XCTestCase {
    func testQuoting() {
        XCTAssertEqual(Snippets.bash("K", "a'b"), "export K='a'\\''b'")
        XCTAssertEqual(Snippets.dotEnv("K", "abc123"), "K=abc123")
        XCTAssertEqual(Snippets.dotEnv("K", "a b\"c"), "K=\"a b\\\"c\"")
    }

    func testNames() {
        XCTAssertTrue(Snippets.isValidName("OPENAI_API_KEY"))
        XCTAssertTrue(Snippets.isValidName("_X1"))
        XCTAssertFalse(Snippets.isValidName("1ABC"))
        XCTAssertFalse(Snippets.isValidName("A-B"))
        XCTAssertFalse(Snippets.isValidName(""))
        XCTAssertFalse(Snippets.isValidName("密钥"))
    }
}

final class EnvTests: XCTestCase {
    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-home-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    func testParsesShellAssignments() {
        let text = """
        export DEEPSEEK_API_KEY="sk-abc"
          export X_TOKEN='a b'
        OPENAI_API_KEY=sk-123 # comment
        export A_KEY='it'\\''s'
        export E_KEY="a\\"b"
        export B_KEY="$OTHER"
        export C_KEY=$(cat ~/.secret)
        # export D_KEY=commented
        export PATH=/usr/bin:$PATH
        alias ll='ls -l'
        """
        let found = Dictionary(EnvScanner.parseAssignments(text).map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        XCTAssertEqual(found["DEEPSEEK_API_KEY"], "sk-abc")
        XCTAssertEqual(found["X_TOKEN"], "a b")
        XCTAssertEqual(found["OPENAI_API_KEY"], "sk-123")
        XCTAssertEqual(found["A_KEY"], "it's")
        XCTAssertEqual(found["E_KEY"], "a\"b")
        XCTAssertNil(found["B_KEY"], "needs expansion")
        XCTAssertNil(found["C_KEY"], "command substitution")
        XCTAssertNil(found["D_KEY"], "commented out")
        XCTAssertNil(found["PATH"])
    }

    func testScan() throws {
        try "export DEEPSEEK_API_KEY=\"sk-aaaaaaaaaaaaaaaa\"\nexport SOME_SECRET=short\n".write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try "export GITHUB_TOKEN=ghp_bbbbbbbbbbbbbbbbbbbb\n".write(to: home.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
        let env = ["STRIPE_SECRET_KEY": "sk_test_cccccccccccc", "HOME": "/Users/x", "DEEPSEEK_API_KEY": "sk-aaaaaaaaaaaaaaaa"]
        let stored = [ApiEntry(key: "ghp_bbbbbbbbbbbbbbbbbbbb")]
        let found = EnvScanner.scan(home: home, environment: env, stored: stored)
        XCTAssertEqual(found.map(\.name).sorted(), ["DEEPSEEK_API_KEY", "GITHUB_TOKEN", "STRIPE_SECRET_KEY"], "deduped, short and non-secret skipped")
        XCTAssertTrue(found.first { $0.name == "GITHUB_TOKEN" }!.alreadyStored)
        XCTAssertEqual(found.last?.name, "GITHUB_TOKEN", "already-stored ones sort last")
        XCTAssertEqual(found.first { $0.name == "STRIPE_SECRET_KEY" }?.guess?.name, "Stripe")
        XCTAssertEqual(found.first { $0.name == "DEEPSEEK_API_KEY" }?.source, "~/.zshrc")
        let entry = EnvScanner.toEntry(found.first { $0.name == "DEEPSEEK_API_KEY" }!)
        XCTAssertEqual(entry.provider, "DeepSeek")
        XCTAssertEqual(entry.baseUrl, "https://api.deepseek.com")
    }

    func testWritesZshrc() throws {
        let zshrc = ShellProfile.zshrc(home: home)
        try ShellProfile.set("DEEPSEEK_API_KEY", to: "sk-one", in: zshrc)
        XCTAssertEqual(ShellProfile.value(of: "DEEPSEEK_API_KEY", in: zshrc), "sk-one")

        try "alias ll='ls -l'\nexport DEEPSEEK_API_KEY=old\nexport PATH=/usr/bin\n".write(to: zshrc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zshrc.path)
        try ShellProfile.set("DEEPSEEK_API_KEY", to: "sk-it's", in: zshrc)
        let text = try String(contentsOf: zshrc, encoding: .utf8)
        XCTAssertEqual(text, "alias ll='ls -l'\nexport DEEPSEEK_API_KEY='sk-it'\\''s'\nexport PATH=/usr/bin\n")
        XCTAssertEqual(ShellProfile.value(of: "DEEPSEEK_API_KEY", in: zshrc), "sk-it's")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: zshrc.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zshrc.path + ".keybox.bak"))
    }

    func testFollowsSymlinkedDotfile() throws {
        let real = home.appendingPathComponent("dotfiles-zshrc")
        try "export PATH=/usr/bin\n".write(to: real, atomically: true, encoding: .utf8)
        let link = ShellProfile.zshrc(home: home)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try ShellProfile.set("OPENAI_API_KEY", to: "sk-proj-x", in: link)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertEqual(ShellProfile.value(of: "OPENAI_API_KEY", in: real), "sk-proj-x")
    }

    func testShellProfileValuesFullMapParsing() throws {
        let zshrc = ShellProfile.zshrc(home: home)
        XCTAssertEqual(ShellProfile.values(in: zshrc), [:])

        let content = """
        export OPENAI_API_KEY='sk-first'
        export DEEPSEEK_API_KEY="sk-ds-1"
        export OPENAI_API_KEY='sk-second'
        IGNORED_DYNAMIC="$OTHER"
        """
        try content.write(to: zshrc, atomically: true, encoding: .utf8)
        let map = ShellProfile.values(in: zshrc)
        XCTAssertEqual(map["OPENAI_API_KEY"], "sk-second", "last assignment should win")
        XCTAssertEqual(map["DEEPSEEK_API_KEY"], "sk-ds-1")
        XCTAssertNil(map["IGNORED_DYNAMIC"])
        XCTAssertEqual(map["OPENAI_API_KEY"], ShellProfile.value(of: "OPENAI_API_KEY", in: zshrc))
    }

    func testShellProfileCacheNoRedundantReadsAndDetectsExternalEdits() throws {
        let zshrc = ShellProfile.zshrc(home: home)
        var largeLines = (0..<1000).map { "# padding comment line \($0) for 50 KiB zshrc test file\n" }.joined()
        largeLines += "export DEEPSEEK_API_KEY='sk-initial-key'\n"
        XCTAssertGreaterThan(largeLines.utf8.count, 50_000)
        try largeLines.write(to: zshrc, atomically: true, encoding: .utf8)

        var cache = ShellProfileCache(url: zshrc)
        XCTAssertTrue(cache.refresh(force: true))
        XCTAssertEqual(cache.readCount, 1)
        XCTAssertEqual(cache.value(for: "DEEPSEEK_API_KEY"), "sk-initial-key")

        // 20 unrelated UI renders reading cached state + unchanged metadata refreshes must not re-read disk.
        for _ in 0..<20 {
            XCTAssertEqual(cache.value(for: "DEEPSEEK_API_KEY"), "sk-initial-key")
            XCTAssertFalse(cache.refresh())
        }
        XCTAssertEqual(cache.readCount, 1, "Unchanged file metadata must not trigger disk reads")

        // Writing via ShellProfile.set + forced refresh immediately reflects the new value.
        try ShellProfile.set("DEEPSEEK_API_KEY", to: "sk-written-by-app", in: zshrc)
        XCTAssertTrue(cache.refresh(force: true))
        XCTAssertEqual(cache.readCount, 2)
        XCTAssertEqual(cache.value(for: "DEEPSEEK_API_KEY"), "sk-written-by-app")

        // External edit changes file metadata (atomic write changes inode/size) and is picked up by refresh().
        let external = largeLines + "export OPENAI_API_KEY='sk-external-edit'\n"
        try external.write(to: zshrc, atomically: true, encoding: .utf8)
        XCTAssertTrue(cache.refresh())
        XCTAssertEqual(cache.readCount, 3)
        XCTAssertEqual(cache.value(for: "OPENAI_API_KEY"), "sk-external-edit")

        // Clearing wipes cached values and forces reload on next refresh.
        cache.clear()
        XCTAssertNil(cache.value(for: "OPENAI_API_KEY"))
        XCTAssertTrue(cache.refresh())
        XCTAssertEqual(cache.readCount, 4)
        XCTAssertEqual(cache.value(for: "OPENAI_API_KEY"), "sk-external-edit")
    }

    func testShellProfileCacheDetectsSymlinkTargetEdit() throws {
        let real = home.appendingPathComponent("real-zshrc")
        let link = ShellProfile.zshrc(home: home)
        try "export OPENAI_API_KEY='sk-v1'\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        var cache = ShellProfileCache(url: link)
        XCTAssertTrue(cache.refresh(force: true))
        XCTAssertEqual(cache.value(for: "OPENAI_API_KEY"), "sk-v1")

        try "export OPENAI_API_KEY='sk-v2-longer'\n".write(to: real, atomically: true, encoding: .utf8)
        XCTAssertTrue(cache.refresh())
        XCTAssertEqual(cache.value(for: "OPENAI_API_KEY"), "sk-v2-longer")
    }
}

final class KeychainTests: XCTestCase {
    func testDecodesLegacyAndCurrentPayload() throws {
        let legacy = Data(#"{"salt":"AAAA","key":"BBBB"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(KeychainUnlock.Stored.self, from: legacy)
        XCTAssertEqual(decodedLegacy.key, "BBBB")

        let current = try JSONEncoder().encode(KeychainUnlock.Stored(key: "BBBB"))
        XCTAssertFalse(try XCTUnwrap(String(data: current, encoding: .utf8)).contains("salt"))
        let decodedCurrent = try JSONDecoder().decode(KeychainUnlock.Stored.self, from: current)
        XCTAssertEqual(decodedCurrent.key, "BBBB")
    }

    func testStoreOpenAndStaleKey() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KEYBOX_KEYCHAIN_TESTS"] == "1",
                          "needs an unlocked throwaway keychain (CI sets one up)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-kc-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DataPaths(dir: dir)
        let vault = try Vault.create(at: paths.vault, password: "keychain-test-1", iterations: 100_000)
        try KeychainUnlock.store(vault, paths: paths)
        defer { KeychainUnlock.remove(paths) }
        XCTAssertEqual(KeychainUnlock.open(paths)?.isOpen, true)
        let prepared = await vault.prepareChange(current: "keychain-test-1", new: "another-password").value
        let pending = try XCTUnwrap(prepared)
        try vault.rekey(pending)
        XCTAssertNil(KeychainUnlock.open(paths), "stale key is refused")
        XCTAssertNil(KeychainUnlock.open(paths), "…and removed")
    }

    @MainActor
    func testQuickUnlockOffMainThreadAndStaleClose() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KEYBOX_KEYCHAIN_TESTS"] == "1",
                          "needs an unlocked throwaway keychain (CI sets one up)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-kc-async-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DataPaths(dir: dir)
        let vault = try Vault.create(at: paths.vault, password: "keychain-async-1", iterations: 100_000)
        vault.data.entries = [ApiEntry(name: "OpenAI", provider: "OpenAI", key: "sk-proj-keychainasync123")]
        try vault.save()
        try KeychainUnlock.store(vault, paths: paths)
        vault.close()
        defer { KeychainUnlock.remove(paths) }

        var lockGeneration = UUID()
        let generation = lockGeneration
        let (ranOnMain, opened) = await Task.detached {
            (Thread.isMainThread, KeychainUnlock.open(paths))
        }.value
        XCTAssertFalse(ranOnMain, "KeychainUnlock.open must run off the main thread")
        let reopened = try XCTUnwrap(opened)
        XCTAssertTrue(reopened.isOpen)
        XCTAssertEqual(reopened.data.entries.count, 1)

        lockGeneration = UUID()
        if generation != lockGeneration {
            reopened.close()
        }
        XCTAssertFalse(reopened.isOpen)
        XCTAssertTrue(reopened.data.entries.isEmpty)
    }
}

/// Answers like an OpenAI-compatible API: "good-key" is accepted, anything else gets 401.
final class MockAPI: URLProtocol {
    private static let lock = NSLock()
    private static var _lastRequest: URLRequest?
    private static var balanceStarted: DispatchSemaphore?
    private static var balanceCancelledSem: DispatchSemaphore?
    private static var _balanceCancelled = false

    static var lastRequest: URLRequest? {
        get { lock.withLock { _lastRequest } }
        set { lock.withLock { _lastRequest = newValue } }
    }

    static var balanceCancelled: Bool {
        lock.withLock { _balanceCancelled }
    }

    static func resetBalanceTracking() {
        lock.withLock {
            balanceStarted = DispatchSemaphore(value: 0)
            balanceCancelledSem = DispatchSemaphore(value: 0)
            _balanceCancelled = false
        }
    }

    private static func signalBalanceStarted() {
        let sem = lock.withLock { balanceStarted }
        sem?.signal()
    }

    private static func markBalanceCancelled() {
        let sem = lock.withLock {
            _balanceCancelled = true
            return balanceCancelledSem
        }
        sem?.signal()
    }

    static func waitBalanceCancelled(timeout: TimeInterval = 1.5) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let (already, sem): (Bool, DispatchSemaphore?) = lock.withLock { (_balanceCancelled, balanceCancelledSem) }
                if already { continuation.resume(returning: true); return }
                guard let sem else { continuation.resume(returning: false); return }
                continuation.resume(returning: sem.wait(timeout: .now() + timeout) == .success)
            }
        }
    }

    static func waitBalanceStartedSync(timeout: TimeInterval = 1.5) -> Bool {
        let sem = lock.withLock { balanceStarted }
        guard let sem else { return false }
        return sem.wait(timeout: .now() + timeout) == .success
    }

    static func waitBalanceStarted(timeout: TimeInterval = 1.5) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: waitBalanceStartedSync(timeout: timeout))
            }
        }
    }

    private let instanceLock = NSLock()
    private var workItem: DispatchWorkItem?
    private var stopped = false
    private var finished = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        let (item, cancelledBeforeFinish): (DispatchWorkItem?, Bool) = instanceLock.withLock {
            stopped = true
            let current = workItem
            workItem = nil
            return (current, !finished)
        }
        item?.cancel()
        if cancelledBeforeFinish && request.url?.path.hasSuffix("/user/balance") == true {
            MockAPI.markBalanceCancelled()
        }
    }

    private func respond(statusCode: Int, body: String) {
        let shouldSend = instanceLock.withLock {
            guard !stopped else { return false }
            finished = true
            return true
        }
        guard shouldSend, let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        MockAPI.lastRequest = request
        let good = request.value(forHTTPHeaderField: "Authorization") == "Bearer good-key"
            || request.value(forHTTPHeaderField: "x-api-key") == "good-key"
        let path = request.url?.path ?? ""

        if path.hasPrefix("/slow/") {
            let body = path.hasSuffix("/user/balance")
                ? #"{"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}"#
                : #"{"object":"list","data":[{"id":"a"},{"id":"b"},{"id":"c"}]}"#
            let item = DispatchWorkItem { [weak self] in
                self?.respond(statusCode: 200, body: body)
            }
            instanceLock.withLock { workItem = item }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.30, execute: item)
            return
        }

        if path.hasPrefix("/cancel-balance/") {
            if path.hasSuffix("/user/balance") {
                MockAPI.signalBalanceStarted()
                let item = DispatchWorkItem { [weak self] in
                    self?.respond(statusCode: 200, body: #"{"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}"#)
                }
                instanceLock.withLock { workItem = item }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5.0, execute: item)
                return
            }
            if path.hasPrefix("/cancel-balance/caller/") {
                let item = DispatchWorkItem { [weak self] in
                    self?.respond(statusCode: 200, body: #"{"object":"list","data":[{"id":"a"}]}"#)
                }
                instanceLock.withLock { workItem = item }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5.0, execute: item)
                return
            }
            let (code, body): (Int, String) = !good
                ? (401, #"{"error":{"message":"invalid key bad-key"}}"#)
                : (200, #"{"error":"good-key"}"#)
            let item = DispatchWorkItem { [weak self] in
                _ = MockAPI.waitBalanceStartedSync(timeout: 0.5)
                self?.respond(statusCode: code, body: body)
            }
            instanceLock.withLock { workItem = item }
            DispatchQueue.global().async(execute: item)
            return
        }

        let (code, body): (Int, String)
        if !good { (code, body) = (401, #"{"error":{"message":"invalid key bad-key"}}"#) }
        else if path.hasPrefix("/balance-fail/") && path.hasSuffix("/user/balance") { (code, body) = (500, #"{"error":"balance unavailable"}"#) }
        else if path.hasSuffix("/user/balance") { (code, body) = (200, #"{"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}"#) }
        else if path.hasPrefix("/limited/") { (code, body) = (429, "good-key") }
        else if path.hasPrefix("/redirect/") { (code, body) = (302, "good-key") }
        else if path.hasPrefix("/malformed/") { (code, body) = (200, #"{"error":"good-key"}"#) }
        else if path.hasPrefix("/large/") { (code, body) = (200, String(repeating: " ", count: 2 * 1024 * 1024) + #"{"data":[]}"#) }
        else { (code, body) = (200, #"{"object":"list","data":[{"id":"a"},{"id":"b"},{"id":"c"}]}"#) }
        respond(statusCode: code, body: body)
    }

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPI.self]
        return URLSession(configuration: config)
    }
}

final class KeyTesterTests: XCTestCase {
    func testDestinationPolicy() {
        XCTAssertNil(KeyTester.confirmationTarget(ApiEntry(provider: "OpenAI", key: "sk-proj-test")))
        XCTAssertEqual(KeyTester.confirmationTarget(ApiEntry(provider: "OpenAI", key: "sk-ant-test")), "https://api.openai.com")
        XCTAssertEqual(KeyTester.confirmationTarget(ApiEntry(provider: "OpenAI", key: "test", envVar: "GITHUB_TOKEN")), "https://api.openai.com")
        XCTAssertEqual(KeyTester.confirmationTarget(ApiEntry(provider: "OpenAI", key: "test", baseUrl: "https://api.openai.com/relay")), "https://api.openai.com")
        XCTAssertEqual(KeyTester.confirmationTarget(ApiEntry(key: "test", baseUrl: "https://RELAY.test:443/v1")), "https://relay.test")
        XCTAssertEqual(KeyTester.confirmationTarget(ApiEntry(key: "test", baseUrl: "https://relay.test:8080/v1")), "https://relay.test:8080")
        for url in ["http://localhost", "http://127.0.0.1:5000", "http://[::1]"] {
            XCTAssertTrue(KeyTester.canTest(ApiEntry(key: "test", baseUrl: url)), url)
        }
        for url in ["http://relay.test", "http://localhost.relay.test", "http://127.1", "http://2130706433",
                    "https://u:p@relay.test", "https://relay.test?key=x", "https://relay.test/#f", "https://relay.test:0",
                    "https://relay.test/a/../v1", "https://relay.test/%2e%2e", "https://relay.test\\v1", "https://relay.test\n",
                    "file:///no", "data:text/plain", "https://"] {
            XCTAssertFalse(KeyTester.canTest(ApiEntry(key: "test", baseUrl: url)), url)
        }
        for key in ["x\r\nInjected: 1", "two words", "a\u{0}b", "a\tb", "密钥", String(repeating: "a", count: 16385)] {
            XCTAssertFalse(KeyTester.canTest(ApiEntry(provider: "OpenAI", key: key)))
        }
    }

    func testUnconfirmedOrStaleOriginSendsNothing() async {
        let e = ApiEntry(key: "good-key", baseUrl: "https://relay.test/v1")
        MockAPI.lastRequest = nil
        let denied = await KeyTester.test(e, session: MockAPI.session)
        let stale = await KeyTester.test(e, session: MockAPI.session, confirmedOrigin: "https://other.test")
        XCTAssertFalse(denied.ok)
        XCTAssertFalse(stale.ok)
        XCTAssertNil(MockAPI.lastRequest)
    }

    func testFailuresNeverEchoBody() async {
        for (path, hint) in [("limited", "429"), ("redirect", "302"), ("malformed", "格式"), ("large", "过大")] {
            let e = ApiEntry(key: "good-key", baseUrl: "https://relay.test/" + path)
            let r = await KeyTester.test(e, session: MockAPI.session, confirmedOrigin: "https://relay.test")
            XCTAssertFalse(r.ok, path)
            XCTAssertTrue(r.message.contains(hint), r.message)
            XCTAssertFalse(r.message.contains("good-key"))
        }
    }

    func testOpenAICompatibleSuccess() async {
        let r = await KeyTester.test(ApiEntry(provider: "我的中转", key: "good-key", baseUrl: "https://relay.test/v1/"),
                                     session: MockAPI.session, confirmedOrigin: "https://relay.test")
        XCTAssertTrue(r.ok)
        XCTAssertTrue(r.message.contains("可用模型 3 个"), r.message)
        XCTAssertEqual(MockAPI.lastRequest?.url?.absoluteString, "https://relay.test/v1/models")
    }

    func testRejectedKey() async {
        let r = await KeyTester.test(ApiEntry(provider: "我的中转", key: "bad-key", baseUrl: "https://relay.test/v1"),
                                     session: MockAPI.session, confirmedOrigin: "https://relay.test")
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.message.contains("401") && !r.message.contains("bad-key"), r.message)
    }

    func testDeepSeekAddsBalance() async {
        let r = await KeyTester.test(ApiEntry(provider: "DeepSeek", key: "good-key", baseUrl: "https://ds.test"),
                                     session: MockAPI.session, confirmedOrigin: "https://ds.test")
        XCTAssertTrue(r.ok)
        XCTAssertTrue(r.message.contains("余额 ¥110.00"), r.message)
    }

    func testDeepSeekProbesRunConcurrently() async {
        let start = Date()
        let r = await KeyTester.test(ApiEntry(provider: "DeepSeek", key: "good-key", baseUrl: "https://ds.test/slow"),
                                     session: MockAPI.session, confirmedOrigin: "https://ds.test")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(r.ok, r.message)
        XCTAssertTrue(r.message.contains("可用模型 3 个"), r.message)
        XCTAssertTrue(r.message.contains("余额 ¥110.00"), r.message)
        XCTAssertLessThan(elapsed, 0.55, "expected concurrent probes (< 0.55s), took \(elapsed)s")
    }

    func testDeepSeekIgnoresBalanceFailure() async {
        let r = await KeyTester.test(ApiEntry(provider: "DeepSeek", key: "good-key", baseUrl: "https://ds.test/balance-fail"),
                                     session: MockAPI.session, confirmedOrigin: "https://ds.test")
        XCTAssertTrue(r.ok, r.message)
        XCTAssertTrue(r.message.contains("可用模型 3 个"), r.message)
        XCTAssertFalse(r.message.contains("余额"), r.message)
    }

    func testDeepSeekModelsFailureCancelsBalance() async {
        MockAPI.resetBalanceTracking()
        var start = Date()
        let r401 = await KeyTester.test(ApiEntry(provider: "DeepSeek", key: "bad-key", baseUrl: "https://ds.test/cancel-balance"),
                                        session: MockAPI.session, confirmedOrigin: "https://ds.test")
        var elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(r401.ok)
        XCTAssertTrue(r401.message.contains("401"), r401.message)
        XCTAssertFalse(r401.message.contains("bad-key"), r401.message)
        XCTAssertLessThan(elapsed, 2.0, "expected fast cancellation on 401, took \(elapsed)s")
        let cancelledOn401 = await MockAPI.waitBalanceCancelled(timeout: 1.5)
        XCTAssertTrue(cancelledOn401, "expected /user/balance probe to be cancelled on 401")

        MockAPI.resetBalanceTracking()
        start = Date()
        let rMalformed = await KeyTester.test(ApiEntry(provider: "DeepSeek", key: "good-key", baseUrl: "https://ds.test/cancel-balance/malformed"),
                                              session: MockAPI.session, confirmedOrigin: "https://ds.test")
        elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(rMalformed.ok)
        XCTAssertTrue(rMalformed.message.contains("格式"), rMalformed.message)
        XCTAssertFalse(rMalformed.message.contains("good-key"), rMalformed.message)
        XCTAssertLessThan(elapsed, 2.0, "expected fast cancellation on malformed JSON, took \(elapsed)s")
        let cancelledOnMalformed = await MockAPI.waitBalanceCancelled(timeout: 1.5)
        XCTAssertTrue(cancelledOnMalformed, "expected /user/balance probe to be cancelled on malformed JSON")
    }

    func testDeepSeekTaskCancellationCancelsBothProbes() async {
        MockAPI.resetBalanceTracking()
        let entry = ApiEntry(provider: "DeepSeek", key: "good-key", baseUrl: "https://ds.test/cancel-balance/caller")
        let task = Task {
            await KeyTester.test(entry, session: MockAPI.session, confirmedOrigin: "https://ds.test")
        }
        let started = await MockAPI.waitBalanceStarted(timeout: 1.5)
        XCTAssertTrue(started)
        task.cancel()
        let r = await task.value
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.message.contains("取消"), r.message)
        let cancelledByCaller = await MockAPI.waitBalanceCancelled(timeout: 1.5)
        XCTAssertTrue(cancelledByCaller)
    }

    func testAnthropicUsesApiKeyHeader() async {
        let r = await KeyTester.test(ApiEntry(provider: "Anthropic", key: "good-key", baseUrl: "https://claude.test"),
                                     session: MockAPI.session, confirmedOrigin: "https://claude.test")
        XCTAssertTrue(r.ok, r.message)
        XCTAssertEqual(MockAPI.lastRequest?.url?.absoluteString, "https://claude.test/v1/models")
        XCTAssertNotNil(MockAPI.lastRequest?.value(forHTTPHeaderField: "anthropic-version"))
    }

    func testUnknownProviderWithoutBaseUrlIsNotTestable() {
        XCTAssertFalse(KeyTester.canTest(ApiEntry(provider: "某云", key: "k")))
    }

    func testSinglePassEligibilityMatchesLegacyHelpers() {
        let samples = [
            ApiEntry(provider: "OpenAI", key: "sk-proj-test"),
            ApiEntry(provider: "OpenAI", key: "sk-ant-test"),
            ApiEntry(provider: "DeepSeek", key: "sk-0123456789abcdef"),
            ApiEntry(provider: "某云", key: "k"),
            ApiEntry(provider: "OpenAI", key: "two words"),
            ApiEntry(key: "test", baseUrl: "https://relay.test:8080/v1"),
            ApiEntry(key: "test", baseUrl: "http://relay.test/v1"),
            ApiEntry(key: "test", baseUrl: "http://localhost:8080/v1"),
        ]
        for entry in samples {
            let e = KeyTester.eligibility(entry)
            XCTAssertEqual(e.canTest, KeyTester.canTest(entry))
            XCTAssertEqual(e.unavailableReason, KeyTester.unavailableReason(entry))
            XCTAssertEqual(e.confirmationTarget, KeyTester.confirmationTarget(entry))
            XCTAssertEqual(e.canTest, e.unavailableReason == nil)
        }

        // Verify 1,000 single-pass eligibility evaluations stay consistent.
        let sample = ApiEntry(provider: "DeepSeek", key: "sk-0123456789abcdef")
        for _ in 0..<1000 {
            let e = KeyTester.eligibility(sample)
            XCTAssertTrue(e.canTest)
            XCTAssertNil(e.unavailableReason)
        }
    }
}

final class AppSettingsTests: XCTestCase {
    func testSaveRoundTripsAndThrowsWhenUnwritable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-settings-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("settings.json")
        var settings = AppSettings()
        settings.autoLockMinutes = 10
        settings.clipboardSeconds = 60
        settings.quickUnlock = true
        try settings.save(to: file)
        XCTAssertEqual(AppSettings.load(from: file), settings)

        // Writing under a path whose parent is a regular file always fails regardless of user privileges.
        let invalidDestination = file.appendingPathComponent("settings.json")
        XCTAssertThrowsError(try settings.save(to: invalidDestination))

        // Writing into a read-only directory also throws for non-root users.
        if geteuid() != 0 {
            let readOnlyDir = dir.appendingPathComponent("readonly")
            try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }
            XCTAssertThrowsError(try settings.save(to: readOnlyDir.appendingPathComponent("settings.json")))
        }
    }
}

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

        // Each search keystroke triggers exactly one sort pass.
        _ = cache.update(entries: entries, query: "a")
        XCTAssertEqual(cache.sortCount, 2)
        _ = cache.update(entries: entries, query: "al")
        XCTAssertEqual(cache.sortCount, 3)
        XCTAssertEqual(cache.filtered.map(\.id), [alpha.id])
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
        let expected = EntryFilterCache.filterAndSort(entries, query: "deepseek 2")
        XCTAssertEqual(cache.filtered, expected)

        // Simulate 20 unrelated UI updates reading cached filtered state.
        for _ in 0..<20 {
            XCTAssertEqual(cache.filtered.count, expected.count)
        }
        XCTAssertEqual(cache.sortCount, 1)
    }
}

final class SnippetsTests: XCTestCase {
    func testQuoting() {
        XCTAssertEqual(Snippets.powerShell("K", "a'b"), "$env:K = 'a''b'")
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
        var largeLines = (0..<900).map { "# padding comment line \($0) for 50 KiB zshrc test file\n" }.joined()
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
    func testStoreOpenAndStaleKey() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KEYBOX_KEYCHAIN_TESTS"] == "1",
                          "needs an unlocked throwaway keychain (CI sets one up)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-kc-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DataPaths(dir: dir)
        let vault = try Vault.create(at: paths.vault, password: "keychain-test-1", iterations: 100_000)
        try KeychainUnlock.store(vault, paths: paths)
        defer { KeychainUnlock.remove(paths) }
        XCTAssertEqual(KeychainUnlock.open(paths)?.isOpen, true)
        try vault.changePassword("another-password")
        XCTAssertNil(KeychainUnlock.open(paths), "stale key is refused")
        XCTAssertNil(KeychainUnlock.open(paths), "…and removed")
    }
}

/// Answers like an OpenAI-compatible API: "good-key" is accepted, anything else gets 401.
final class MockAPI: URLProtocol {
    static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        MockAPI.lastRequest = request
        let good = request.value(forHTTPHeaderField: "Authorization") == "Bearer good-key"
            || request.value(forHTTPHeaderField: "x-api-key") == "good-key"
        let path = request.url?.path ?? ""
        let (code, body): (Int, String)
        if !good { (code, body) = (401, #"{"error":{"message":"invalid key bad-key"}}"#) }
        else if path.hasSuffix("/user/balance") { (code, body) = (200, #"{"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}"#) }
        else if path.hasPrefix("/limited/") { (code, body) = (429, "good-key") }
        else if path.hasPrefix("/redirect/") { (code, body) = (302, "good-key") }
        else if path.hasPrefix("/malformed/") { (code, body) = (200, #"{"error":"good-key"}"#) }
        else if path.hasPrefix("/large/") { (code, body) = (200, String(repeating: " ", count: 2 * 1024 * 1024) + #"{"data":[]}"#) }
        else { (code, body) = (200, #"{"object":"list","data":[{"id":"a"},{"id":"b"},{"id":"c"}]}"#) }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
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

import Foundation
import XCTest
@testable import KeyBoxCore

final class SmartFillTests: XCTestCase {
    func testLiteralForms() throws {
        for source in [
            "DEEPSEEK_API_KEY=test-token",
            "export DEEPSEEK_API_KEY='test-token' # local",
            "$env:DEEPSEEK_API_KEY = \"test-token\"",
            #"{"DEEPSEEK_API_KEY":"test-token"}"#,
        ] {
            let item = try KeyPaste.single(source)
            XCTAssertEqual(item.key, "test-token")
            XCTAssertEqual(item.variable, "DEEPSEEK_API_KEY")
        }
        for source in ["Authorization: Bearer test-token", "Bearer test-token", "X-Api-Key: test-token",
                       "x-goog-api-key:\ttest-token", "api-key:test-token", "test-token"] {
            let item = try KeyPaste.single(source)
            XCTAssertEqual(item.key, "test-token")
            XCTAssertNil(item.variable)
        }
        XCTAssertEqual(try KeyPaste.single("fakepadding==").key, "fakepadding==")
    }

    func testRejectsCommandsAndAmbiguousInput() {
        for text in ["", "A_KEY=", "A_KEY==", "PATH=", "MY_TOKEN=$(echo nope)", "export A_KEY=$OTHER", "X_TOKEN=a;exit",
                     "$env:X_KEY = 'token' & ls", "X_KEY=abc\u{00}", "export PATH=/tmp/bin", "ignored=secret",
                     "A_KEY=token\nB_KEY=second", "X_KEY=\"token\" ignored", "X_KEY='unclosed",
                     "https://example.invalid/path", "X_KEY=****", "X_KEY=abc...", "A_KEY=one\u{202E}two",
                     String(repeating: "k", count: 16_385), String(repeating: "t", count: KeyPaste.byteLimit + 1)] {
            XCTAssertThrowsError(try KeyPaste.single(text))
        }
        XCTAssertThrowsError(try KeyPaste.preview(String(repeating: "A_KEY=fake\n", count: 501), stored: []))
        XCTAssertThrowsError(try KeyPaste.preview(#"{"A_KEY":"first","A_\u004bEY":"second"}"#, stored: []))
        XCTAssertEqual(try KeyPaste.single(#"{"A_KEY":"abc:xyz"}"#).key, "abc:xyz")
    }

    func testPreviewDeduplicationAndConflicts() throws {
        let text = """
        # comment
        OPENAI_API_KEY=sk-proj-demo
        OPENAI_API_KEY=sk-proj-demo
        OPENAI_API_KEY=sk-ant-fake
        OTHER_SECRET=$(do-not-evaluate)
        NAME=ignored
        plainword
        """
        let preview = try KeyPaste.preview(text, stored: [ApiEntry(key: "sk-proj-demo")])
        XCTAssertEqual(preview.skipped, 3)
        XCTAssertEqual(preview.repeated, 1)
        XCTAssertEqual(preview.candidates.count, 2)
        let first = try XCTUnwrap(preview.candidates.first)
        let second = try XCTUnwrap(preview.candidates.last)
        XCTAssertTrue(first.alreadyStored)
        XCTAssertTrue(second.conflict)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(EnvScanner.toEntry(second).baseUrl.isEmpty)
        let json = try KeyPaste.preview(#"{"HF_TOKEN":"hf_demo","PATH":"/tmp","X_KEY":true}"#, stored: [])
        XCTAssertEqual(json.candidates.count, 1)
        XCTAssertEqual(json.skipped, 2)
    }

    func testAutoFieldsTrackChangesAndRespectOverrides() {
        var draft = ApiEntry()
        var fill = DraftFill(draft)
        draft.key = "sk-ant-test"
        _ = fill.update(&draft, changed: .key)
        XCTAssertEqual(draft.provider, "Anthropic")
        XCTAssertEqual(draft.envVar, "ANTHROPIC_API_KEY")
        draft.name = "Work"
        _ = fill.update(&draft, changed: .name)
        draft.consoleUrl = ""
        _ = fill.update(&draft, changed: .consoleUrl)
        draft.key = "sk-generic"
        _ = fill.update(&draft, changed: .key, variable: "DEEPSEEK_API_KEY")
        XCTAssertEqual(draft.name, "Work")
        XCTAssertEqual(draft.consoleUrl, "")
        XCTAssertEqual(draft.provider, "DeepSeek")
        XCTAssertEqual(draft.baseUrl, "https://api.deepseek.com")
        draft.key = "sk-ant-test"
        _ = fill.update(&draft, changed: .key, variable: "DEEPSEEK_API_KEY")
        XCTAssertTrue(fill.conflict)
        XCTAssertTrue(draft.baseUrl.isEmpty)
        XCTAssertTrue(draft.provider.isEmpty)
    }

    func testOfficialURLAndCustomTargets() {
        var draft = ApiEntry()
        var fill = DraftFill(draft)
        draft.baseUrl = "https://api.openai.com/v1"
        _ = fill.update(&draft, changed: .baseUrl)
        XCTAssertEqual(draft.provider, "OpenAI")
        draft.baseUrl = "https://api.openai.com.invalid/v1"
        _ = fill.update(&draft, changed: .baseUrl)
        XCTAssertTrue(draft.provider.isEmpty)
        draft.provider = "My service"
        _ = fill.update(&draft, changed: .provider)
        draft.key = "sk-ant-test"
        _ = fill.update(&draft, changed: .key)
        XCTAssertEqual(draft.provider, "My service")
        XCTAssertEqual(draft.baseUrl, "https://api.openai.com.invalid/v1")
    }

    func testNoDangerousSnippetsOrPlaintextProfileRewrites() throws {
        XCTAssertTrue(Snippets.bash("X;echo", "demo").isEmpty)
        XCTAssertTrue(Snippets.bash("X_KEY", "hello\nworld").isEmpty)
        XCTAssertTrue(Snippets.dotEnv("X_KEY", "$(echo)").isEmpty)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profile = ShellProfile.zshrc(home: dir)
        XCTAssertThrowsError(try ShellProfile.set("PATH", to: "demo", in: profile))
        XCTAssertThrowsError(try ShellProfile.set("X_KEY", to: "a\nb", in: profile))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.path))
        try ShellProfile.set("X_KEY", to: "demo-value", in: profile)
        try ShellProfile.set("X_KEY", to: "second-value", in: profile)
        for file in [profile, profile.appendingPathExtension("keybox.bak")] {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        let binary = Data([0xff, 0xff])
        try binary.write(to: profile)
        XCTAssertThrowsError(try ShellProfile.set("X_KEY", to: "demo", in: profile))
        XCTAssertEqual(try Data(contentsOf: profile), binary)
    }
}

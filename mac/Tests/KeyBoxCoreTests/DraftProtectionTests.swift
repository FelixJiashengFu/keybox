import Foundation
import XCTest
@testable import KeyBoxCore

final class DraftProtectionTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-draft-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testDirtyComparisonTrimsEditableFields() {
        let baseline = ApiEntry(
            name: "DeepSeek 主账号",
            provider: "DeepSeek",
            key: "sk-original-0123456789abcdef",
            baseUrl: "https://api.deepseek.com/v1",
            envVar: "DEEPSEEK_API_KEY",
            consoleUrl: "https://platform.deepseek.com",
            notes: "本地开发用途"
        )
        var draft = baseline
        XCTAssertTrue(draft.hasSameEditableFields(as: baseline))

        draft.name = "  DeepSeek 主账号  "
        draft.key = " sk-original-0123456789abcdef\t"
        draft.notes = "本地开发用途   \n"
        XCTAssertTrue(draft.hasSameEditableFields(as: baseline))

        draft.notes = "本地开发用途，新增配额说明"
        XCTAssertFalse(draft.hasSameEditableFields(as: baseline))
        draft.notes = "本地开发用途"
        XCTAssertTrue(draft.hasSameEditableFields(as: baseline))

        draft.key = "sk-rotated-fedcba9876543210"
        XCTAssertFalse(draft.hasSameEditableFields(as: baseline))

        var emptyNew = ApiEntry()
        XCTAssertTrue(emptyNew.hasSameEditableFields(as: ApiEntry()))
        emptyNew.key = "sk-new-draft-secret"
        XCTAssertFalse(emptyNew.hasSameEditableFields(as: ApiEntry()))
    }

    func testEncryptedDraftStashRoundTripAndGuards() throws {
        let urlA = dir.appendingPathComponent("vault-a.json")
        let urlB = dir.appendingPathComponent("vault-b.json")
        let passwordA = "stash-password-alpha"
        let passwordB = "stash-password-beta"

        let baseline = ApiEntry(
            name: "DeepSeek 主账号",
            provider: "DeepSeek",
            key: "sk-original-0123456789abcdef",
            baseUrl: "https://api.deepseek.com/v1",
            envVar: "DEEPSEEK_API_KEY",
            consoleUrl: "https://platform.deepseek.com",
            notes: "本地开发用途"
        )
        let vaultA = try Vault.create(at: urlA, password: passwordA, iterations: 100_000)
        vaultA.data.entries = [baseline]
        try vaultA.save()

        let stash = DraftStash()
        var unsavedDraft = baseline
        unsavedDraft.key = "sk-unsaved-secret-99999999"
        unsavedDraft.notes = "自动锁定前未保存的备注"
        stash.stash(vault: vaultA, editingID: baseline.id, draft: unsavedDraft, baseline: baseline)
        XCTAssertTrue(stash.hasDraft)

        let cipher = try XCTUnwrap(stash.ciphertextCopyForTests)
        XCTAssertFalse(cipher.isEmpty)
        let cipherText = String(decoding: cipher, as: UTF8.self)
        XCTAssertFalse(cipherText.contains("sk-unsaved-secret-99999999"))
        XCTAssertFalse(cipherText.contains("自动锁定前未保存的备注"))

        vaultA.close()
        XCTAssertTrue(stash.hasDraft)

        let reopenedA = try Vault.open(at: urlA, password: passwordA)
        let restored = try XCTUnwrap(stash.restore(using: reopenedA))
        XCTAssertEqual(restored.editingID, baseline.id)
        XCTAssertEqual(restored.draft.key, "sk-unsaved-secret-99999999")
        XCTAssertEqual(restored.draft.notes, "自动锁定前未保存的备注")
        XCTAssertTrue(restored.baseline.hasSameEditableFields(as: baseline))
        XCTAssertFalse(restored.draft.hasSameEditableFields(as: restored.baseline))
        XCTAssertFalse(stash.hasDraft)
        XCTAssertNil(stash.restore(using: reopenedA))

        // Unlocking a different vault file must reject and clear the stash immediately.
        stash.stash(vault: reopenedA, editingID: baseline.id, draft: unsavedDraft, baseline: baseline)
        reopenedA.close()
        let vaultB = try Vault.create(at: urlB, password: passwordB, iterations: 100_000)
        XCTAssertNil(stash.restore(using: vaultB))
        XCTAssertFalse(stash.hasDraft)
        vaultB.close()

        // Rekeying invalidates any previously stashed draft.
        let reopenedAgain = try Vault.open(at: urlA, password: passwordA)
        let newDraft = ApiEntry(name: "新建条目", key: "sk-new-secret-123456")
        stash.stash(vault: reopenedAgain, editingID: nil, draft: newDraft, baseline: ApiEntry())
        try reopenedAgain.rekey(Vault.prepareKey("stash-password-rotated"))
        XCTAssertNil(stash.restore(using: reopenedAgain))
        XCTAssertFalse(stash.hasDraft)

        // Explicit clear (e.g. app quit) discards stashed draft.
        stash.stash(vault: reopenedAgain, editingID: nil, draft: newDraft, baseline: ApiEntry())
        XCTAssertTrue(stash.hasDraft)
        stash.clear()
        XCTAssertFalse(stash.hasDraft)
        XCTAssertNil(stash.restore(using: reopenedAgain))
        reopenedAgain.close()
    }
}

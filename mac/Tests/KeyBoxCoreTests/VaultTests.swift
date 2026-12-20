import Foundation
import XCTest
@testable import KeyBoxCore

final class VaultTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keybox-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    var file: URL { dir.appendingPathComponent("vault.json") }

    func makeVault(_ password: String = "correct horse 电池") throws -> Vault {
        let v = try Vault.create(at: file, password: password, iterations: 100_000)
        v.data.entries = [ApiEntry(name: "DeepSeek 主账号", provider: "DeepSeek", key: "sk-test-0123456789abcdef", envVar: "DEEPSEEK_API_KEY")]
        try v.save()
        return v
    }

    func testRoundTripAndNoPlaintextOnDisk() throws {
        _ = try makeVault()
        let raw = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(raw.contains("0123456789abcdef"))
        XCTAssertFalse(raw.contains("DeepSeek"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path + ".bak"), "previous version kept as .bak")

        let reopened = try Vault.open(at: file, password: "correct horse 电池")
        XCTAssertEqual(reopened.data.entries.count, 1)
        XCTAssertEqual(reopened.data.entries[0].key, "sk-test-0123456789abcdef")
        XCTAssertEqual(reopened.data.entries[0].name, "DeepSeek 主账号")
    }

    func testWrongPassword() throws {
        _ = try makeVault()
        XCTAssertThrowsError(try Vault.open(at: file, password: "correct horse 电池!")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
    }

    func testPasswordIsUnicodeNormalised() throws {
        _ = try Vault.create(at: file, password: "caf\u{e9}-password", iterations: 100_000)
        XCTAssertTrue(try Vault.open(at: file, password: "cafe\u{301}-password").isOpen)
    }

    func mutateHeader(_ change: (inout [String: Any]) -> Void) throws -> URL {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        change(&json)
        let out = dir.appendingPathComponent("tampered.json")
        try JSONSerialization.data(withJSONObject: json).write(to: out)
        return out
    }

    func testTamperedCiphertextIsDetected() throws {
        _ = try makeVault()
        let bad = try mutateHeader { json in
            var blob = Data(base64Encoded: json["data"] as! String)!
            blob[3] ^= 0x01
            json["data"] = blob.base64EncodedString()
        }
        XCTAssertThrowsError(try Vault.open(at: bad, password: "correct horse 电池")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
    }

    func testTamperedHeaderIsDetected() throws {
        _ = try makeVault()
        let bad = try mutateHeader { json in
            var kdf = json["kdf"] as! [String: Any]
            kdf["iterations"] = 100_001
            json["kdf"] = kdf
        }
        XCTAssertThrowsError(try Vault.open(at: bad, password: "correct horse 电池")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
    }

    func testAbsurdIterationCountIsRefused() throws {
        _ = try makeVault()
        let bad = try mutateHeader { json in
            var kdf = json["kdf"] as! [String: Any]
            kdf["iterations"] = 10
            json["kdf"] = kdf
        }
        XCTAssertThrowsError(try Vault.open(at: bad, password: "correct horse 电池")) { error in
            guard case .corrupt? = error as? VaultError else { return XCTFail("expected corrupt, got \(error)") }
        }
    }

    func testPinnedFlagRoundTrips() throws {
        let v = try makeVault()
        v.data.entries[0].pinned = true
        try v.save()
        let reopened = try Vault.open(at: file, password: "correct horse 电池")
        XCTAssertTrue(reopened.data.entries[0].pinned)

        // Unpinned entries omit the field so vaults keep the same shape as before, and vaults
        // written before pinning existed (or by an older Windows build) still decode.
        let plain = try Vault.jsonEncoder().encode(ApiEntry(name: "旧条目", provider: "OpenAI", key: "sk-old-0123456789abcdef"))
        XCTAssertFalse(String(data: plain, encoding: .utf8)!.contains("pinned"))
        let legacy = try Vault.jsonDecoder().decode(ApiEntry.self, from: Data(#"{"id":"a","name":"旧条目","key":"sk-old-0123456789abcdef"}"#.utf8))
        XCTAssertFalse(legacy.pinned)
        XCTAssertEqual(legacy.pinLabel, "置顶")
        let pinned = try Vault.jsonDecoder().decode(ApiEntry.self, from: Data(#"{"id":"b","name":"置顶","key":"sk-pin-0123456789abcdef","pinned":true}"#.utf8))
        XCTAssertTrue(pinned.pinned)
        XCTAssertEqual(pinned.pinLabel, "取消置顶")
        XCTAssertEqual(pinned.pinSymbol, "pin.fill")
    }

    func testChangePassword() throws {
        let v = try makeVault()
        XCTAssertTrue(v.checkPassword("correct horse 电池"))
        XCTAssertFalse(v.checkPassword("nope nope"))
        try v.changePassword("a brand new secret")
        XCTAssertEqual(try Vault.open(at: file, password: "a brand new secret").data.entries.count, 1)
        XCTAssertThrowsError(try Vault.open(at: file, password: "correct horse 电池"))
        let backup = file.appendingPathExtension("bak")
        XCTAssertThrowsError(try Vault.open(at: backup, password: "correct horse 电池"))
        XCTAssertEqual(try Vault.open(at: backup, password: "a brand new secret").data.entries.count, 1)
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual((header["kdf"] as? [String: Any])?["iterations"] as? Int, Vault.defaultIterations)
    }

    func testUntrustedHeaderLimits() throws {
        XCTAssertThrowsError(try Vault.create(at: file, password: "example", iterations: Int.max))
        _ = try makeVault()
        for field in ["iterations", "salt", "nonce"] {
            let bad = try mutateHeader { json in
                var kdf = json["kdf"] as! [String: Any]
                switch field {
                case "iterations": kdf["iterations"] = 5_000_001
                case "salt": kdf["salt"] = "AQ=="
                default: json["nonce"] = "AQ=="
                }
                json["kdf"] = kdf
            }
            XCTAssertThrowsError(try Vault.open(at: bad, password: "example")) {
                guard case .corrupt? = $0 as? VaultError else { return XCTFail("bad header must be refused before deriving") }
            }
        }
        XCTAssertThrowsError(try Vault.open(at: file, key: Data(count: 16)))
    }

    func testOversizeVaultAndFailedRekey() throws {
        let v = try makeVault()
        let original = try Data(contentsOf: file)
        v.data.entries[0].notes = String(repeating: "a", count: Vault.maxFileSize * 3 / 4)
        XCTAssertThrowsError(try v.save())
        XCTAssertThrowsError(try v.changePassword("other password"))
        XCTAssertTrue(v.checkPassword("correct horse 电池"))
        XCTAssertEqual(try Data(contentsOf: file), original)
        let large = dir.appendingPathComponent("large.json")
        try Data(count: Vault.maxFileSize + 1).write(to: large)
        XCTAssertThrowsError(try Vault.open(at: large, password: "example"))
    }

    func testOpenWithExportedKey() throws {
        let v = try makeVault()
        let again = try Vault.open(at: file, key: v.exportKey())
        XCTAssertEqual(again.data.entries.first?.key, "sk-test-0123456789abcdef")
        XCTAssertThrowsError(try Vault.open(at: file, key: Data(repeating: 7, count: 32))) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
    }

    func testCreateRefusesOverwriteAndCloseForgets() throws {
        let v = try makeVault()
        XCTAssertThrowsError(try Vault.create(at: file, password: "whatever123")) {
            XCTAssertEqual($0 as? VaultError, .alreadyExists)
        }
        v.close()
        XCTAssertFalse(v.isOpen)
        XCTAssertTrue(v.data.entries.isEmpty)
        XCTAssertThrowsError(try v.save()) { XCTAssertEqual($0 as? VaultError, .locked) }
    }

    func testDatesAsWrittenByDotNet() throws {
        let date = try XCTUnwrap(ISODate.parse("2026-10-29T16:08:48.7538952-04:00"))
        let utc = try XCTUnwrap(ISODate.parse("2026-10-29T20:08:48.7538952Z"))
        XCTAssertEqual(date.timeIntervalSince1970, utc.timeIntervalSince1970, accuracy: 1e-6)
        XCTAssertEqual(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.7538952, accuracy: 1e-6)
        XCTAssertNotNil(ISODate.parse("2026-10-29T20:08:48Z"))
        let now = Date()
        XCTAssertEqual(try XCTUnwrap(ISODate.parse(ISODate.format(now))).timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)
    }

    func testCopyOnlySavePreservesPreDeletionBackup() throws {
        let password = "correct horse 电池"
        let v = try makeVault(password)
        v.data.entries.append(ApiEntry(name: "Deleted Entry", provider: "OpenAI", key: "sk-proj-delete-me-0123456789"))
        try v.save()
        v.data.entries.removeLast()
        try v.save() // structural delete: .bak now holds the 2-entry pre-deletion snapshot

        let backup = Vault.backupURL(for: file)
        let preDeleteBackup = try Data(contentsOf: backup)
        v.data.entries[0].lastCopied = Date()
        try v.save(rotateBackup: false)

        XCTAssertEqual(try Data(contentsOf: backup), preDeleteBackup)
        let restoredCheck = try Vault.open(at: backup, password: password)
        XCTAssertEqual(restoredCheck.data.entries.count, 2)
        let primaryCheck = try Vault.open(at: file, password: password)
        XCTAssertEqual(primaryCheck.data.entries.count, 1)
        XCTAssertNotNil(primaryCheck.data.entries[0].lastCopied)
    }

    func testPlainLanguageErrorsNeverExposeInternalTokens() throws {
        _ = try makeVault()
        let badBase64 = try mutateHeader { json in
            json["data"] = "!not-valid-base64!"
        }
        do {
            _ = try Vault.open(at: badBase64, password: "correct horse 电池")
            XCTFail("expected corrupt error")
        } catch {
            let rawDesc = error.localizedDescription.lowercased()
            let userDesc = Vault.describeOpenError(error).lowercased()
            XCTAssertFalse(rawDesc.contains("salt"))
            XCTAssertFalse(rawDesc.contains("base64"))
            XCTAssertFalse(userDesc.contains("salt"))
            XCTAssertFalse(userDesc.contains("base64"))
        }

        let sizeMsg = Vault.describeOpenError(VaultError.corrupt("文件为空或超过 16 MiB"))
        let formatMsg = Vault.describeOpenError(VaultError.corrupt("不认识的密钥库格式"))
        let permMsg = Vault.describeOpenError(CocoaError(.fileReadNoPermission))
        XCTAssertTrue(sizeMsg.contains("16 MiB"))
        XCTAssertTrue(formatMsg.contains("格式"))
        XCTAssertTrue(permMsg.contains("权限"))
    }

    func testRestoreFromBackupArchivesCorruptAndUnlocks() throws {
        let password = "correct horse 电池"
        let v = try makeVault(password)
        v.data.entries.append(ApiEntry(name: "Second", provider: "Anthropic", key: "sk-ant-api03-second-0123456789"))
        try v.save()
        v.data.entries.removeLast()
        try v.save() // .bak has 2 entries
        v.close()

        let backup = Vault.backupURL(for: file)
        let backupData = try Data(contentsOf: backup)
        let damaged = Data("{truncated-json".utf8)
        try damaged.write(to: file)

        XCTAssertTrue(Vault.hasValidBackup(for: file))

        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 19
        components.hour = 16
        components.minute = 30
        components.second = 45
        let stamp = try XCTUnwrap(Calendar.current.date(from: components))
        let expectedArchive = dir.appendingPathComponent("vault.json.corrupt.20261219-163045")

        XCTAssertThrowsError(try Vault.restoreFromBackup(at: file, password: "wrong-password", timestamp: stamp)) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try Data(contentsOf: backup), backupData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedArchive.path))

        let restored = try Vault.restoreFromBackup(at: file, password: password, timestamp: stamp)
        XCTAssertTrue(restored.isOpen)
        XCTAssertEqual(restored.fileURL, file)
        XCTAssertEqual(restored.data.entries.count, 2)
        XCTAssertEqual(try Data(contentsOf: expectedArchive), damaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))

        try restored.save()
        XCTAssertEqual(try Vault.open(at: file, password: password).data.entries.count, 2)
        XCTAssertTrue(Vault.hasValidBackup(for: file))

        try Data("not-json".utf8).write(to: backup)
        XCTAssertFalse(Vault.hasValidBackup(for: file))
    }
}

import Foundation
import Security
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

    func testChangePassword() async throws {
        let v = try makeVault()
        let wrong = await v.prepareChange(current: "nope nope", new: "a brand new secret").value
        XCTAssertNil(wrong)
        let prepared = await v.prepareChange(current: "correct horse 电池", new: "a brand new secret").value
        let pending = try XCTUnwrap(prepared)
        try v.rekey(pending)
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

    func testOversizeVaultAndFailedRekey() async throws {
        let v = try makeVault()
        let original = try Data(contentsOf: file)
        v.data.entries[0].notes = String(repeating: "a", count: Vault.maxFileSize * 3 / 4)
        XCTAssertThrowsError(try v.save())
        let prepared = await v.prepareChange(current: "correct horse 电池", new: "other password").value
        let pending = try XCTUnwrap(prepared)
        XCTAssertThrowsError(try v.rekey(pending))
        let stillOld = await v.prepareChange(current: "correct horse 电池", new: "still works").value
        XCTAssertNotNil(stillOld)
        let notNew = await v.prepareChange(current: "other password", new: "should fail").value
        XCTAssertNil(notNew)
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

    @MainActor
    func testQuickUnlockOffMainThreadAndStaleClose() async throws {
        let v = try makeVault()
        let url = file
        let key = v.exportKey()
        v.close()

        let (ranOnMain, opened) = try await Task.detached {
            (Thread.isMainThread, try Vault.open(at: url, key: key))
        }.value
        XCTAssertFalse(ranOnMain, "quick unlock vault open must run off the main thread")
        XCTAssertTrue(opened.isOpen)
        XCTAssertEqual(opened.data.entries.first?.key, "sk-test-0123456789abcdef")
        opened.close()

        var lockGeneration = UUID()
        let generation = lockGeneration
        let staleOpened = try await Task.detached {
            try Vault.open(at: url, key: key)
        }.value
        lockGeneration = UUID()
        var unlocked = false
        if generation != lockGeneration {
            staleOpened.close()
        } else {
            unlocked = true
        }
        XCTAssertFalse(unlocked)
        XCTAssertFalse(staleOpened.isOpen)
        XCTAssertTrue(staleOpened.data.entries.isEmpty)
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

    func testDatesAsWrittenByDotNet() async throws {
        let date = try XCTUnwrap(ISODate.parse("2026-10-29T16:08:48.7538952-04:00"))
        let utc = try XCTUnwrap(ISODate.parse("2026-10-29T20:08:48.7538952Z"))
        XCTAssertEqual(date.timeIntervalSince1970, utc.timeIntervalSince1970, accuracy: 1e-6)
        XCTAssertEqual(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.7538952, accuracy: 1e-6)
        XCTAssertNotNil(ISODate.parse("2026-10-29T20:08:48Z"))
        let now = Date()
        XCTAssertEqual(try XCTUnwrap(ISODate.parse(ISODate.format(now))).timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)

        let expectedUtc = utc.timeIntervalSince1970
        let baseTimestamp = 1_793_000_000.0
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<100 {
                        let sample = Date(timeIntervalSince1970: baseTimestamp + Double(worker * 100 + i) + 0.123)
                        let formatted = ISODate.format(sample)
                        let parsed = try XCTUnwrap(ISODate.parse(formatted))
                        XCTAssertEqual(parsed.timeIntervalSince1970, sample.timeIntervalSince1970, accuracy: 0.001)

                        let dotNet = try XCTUnwrap(ISODate.parse("2026-10-29T16:08:48.7538952-04:00"))
                        XCTAssertEqual(dotNet.timeIntervalSince1970, expectedUtc, accuracy: 1e-6)
                        let whole = try XCTUnwrap(ISODate.parse("2026-10-29T20:08:48Z"))
                        XCTAssertEqual(whole.timeIntervalSince1970, floor(expectedUtc), accuracy: 1e-6)
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    func testVaultJsonSerializationPerformance() throws {
        let base = Date(timeIntervalSince1970: 1_793_000_000.456)
        let entries: [ApiEntry] = (0..<200).map { i in
            var entry = ApiEntry(
                name: "Entry \(i)",
                provider: i.isMultiple(of: 2) ? "OpenAI" : "DeepSeek",
                key: "sk-bench-\(i)-0123456789abcdef",
                baseUrl: "https://api.example.com/v1",
                envVar: "BENCH_KEY_\(i)",
                notes: "Benchmark entry \(i)"
            )
            entry.created = base.addingTimeInterval(Double(i))
            entry.updated = base.addingTimeInterval(Double(i) + 60)
            if i.isMultiple(of: 2) {
                entry.lastCopied = base.addingTimeInterval(Double(i) + 120)
            }
            return entry
        }
        let payload = VaultData(entries: entries)

        measure {
            do {
                let encoded = try Vault.jsonEncoder().encode(payload)
                let decoded = try Vault.jsonDecoder().decode(VaultData.self, from: encoded)
                XCTAssertEqual(decoded.entries.count, entries.count)
            } catch {
                XCTFail("Unexpected serialization error: \(error)")
            }
        }
    }

    func posixPermissions(of url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    func testOwnerOnlyPosixPermissions() throws {
        let nestedDir = dir.appendingPathComponent("nested-vault-dir")
        let nestedVault = nestedDir.appendingPathComponent("vault.json")
        let nestedBackup = nestedVault.appendingPathExtension("bak")

        let v = try Vault.create(at: nestedVault, password: "correct horse 电池", iterations: 100_000)
        XCTAssertEqual(try posixPermissions(of: nestedDir), 0o700)
        XCTAssertEqual(try posixPermissions(of: nestedVault), 0o600)

        v.data.entries = [ApiEntry(name: "DeepSeek 主账号", provider: "DeepSeek", key: "sk-test-0123456789abcdef", envVar: "DEEPSEEK_API_KEY")]
        try v.save()
        XCTAssertEqual(try posixPermissions(of: nestedVault), 0o600)
        XCTAssertEqual(try posixPermissions(of: nestedBackup), 0o600)

        try v.rekey(Vault.prepareKey("a brand new secret"))
        XCTAssertEqual(try posixPermissions(of: nestedVault), 0o600)
        XCTAssertEqual(try posixPermissions(of: nestedBackup), 0o600)

        XCTAssertThrowsError(try Vault.writeKeepingBackup(Data("x".utf8), to: nestedVault, creating: true, rekeying: false)) {
            XCTAssertEqual($0 as? VaultError, .alreadyExists)
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: nestedDir.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty)

        let freshDataDir = dir.appendingPathComponent("fresh-data")
        _ = DataPaths(dir: freshDataDir)
        XCTAssertEqual(try posixPermissions(of: freshDataDir), 0o700)

        let existingDataDir = dir.appendingPathComponent("existing-data")
        try FileManager.default.createDirectory(at: existingDataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(try posixPermissions(of: existingDataDir), 0o755)
        _ = DataPaths(dir: existingDataDir)
        XCTAssertEqual(try posixPermissions(of: existingDataDir), 0o700)
    }

    func testConcurrentSaveAsyncIsSerialized() async throws {
        let v = try makeVault()
        var tasks: [Task<Void, Error>] = []
        for i in 1...10 {
            let entry = ApiEntry(
                name: "entry-\(i)",
                provider: "OpenAI",
                key: "sk-concurrent-\(i)-0123456789",
                notes: String(repeating: "a", count: 32 * 1024)
            )
            tasks.append(Task { try await v.saveAsync(entries: [entry]) })
        }
        for task in tasks { try await task.value }
        let reopened = try Vault.open(at: file, password: "correct horse 电池")
        XCTAssertEqual(reopened.data.entries.count, 1)
        XCTAssertTrue(reopened.data.entries[0].name.hasPrefix("entry-"))
        reopened.close()
        await v.closeAsync()
    }

    func testSaveAsyncOverflowAndIOFailurePreserveFiles() async throws {
        let v = try makeVault()
        let original = try Data(contentsOf: file)
        let originalBak = try Data(contentsOf: file.appendingPathExtension("bak"))

        let oversized = [ApiEntry(name: "too-big", key: "sk-big", notes: String(repeating: "a", count: Vault.maxFileSize * 3 / 4))]
        do {
            try await v.saveAsync(entries: oversized)
            XCTFail("expected oversized saveAsync to throw")
        } catch let error as VaultError {
            guard case .corrupt = error else { return XCTFail("expected corrupt, got \(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("bak")), originalBak)
        XCTAssertEqual(v.data.entries.first?.name, "DeepSeek 主账号")

        // Replace backup path with a directory to simulate an I/O failure during backup write.
        let bak = file.appendingPathExtension("bak")
        try FileManager.default.removeItem(at: bak)
        try FileManager.default.createDirectory(at: bak, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bak) }
        do {
            try await v.saveAsync(entries: [ApiEntry(name: "should-not-commit", key: "sk-fail-0000")])
            XCTFail("expected simulated I/O failure to throw")
        } catch {
            // Expected I/O error
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(v.data.entries.first?.name, "DeepSeek 主账号")
        await v.closeAsync()
    }

    func testCloseAndRekeyDuringActiveSaveAsync() async throws {
        let v = try makeVault()
        let pending = Vault.prepareKey("a brand new secret")
        let beforeRekey = [ApiEntry(name: "before-rekey", key: "sk-rekey-0000", notes: String(repeating: "r", count: 256 * 1024))]
        async let saveBeforeRekey: Void = v.saveAsync(entries: beforeRekey)
        async let rekeyOp: Void = v.rekeyAsync(pending)
        _ = try await (saveBeforeRekey, rekeyOp)

        let afterRekey = try Vault.open(at: file, password: "a brand new secret")
        XCTAssertEqual(afterRekey.data.entries.first?.name, "before-rekey")
        afterRekey.close()
        XCTAssertThrowsError(try Vault.open(at: file, password: "correct horse 电池"))

        let beforeClose = [ApiEntry(name: "before-close", key: "sk-close-0000", notes: String(repeating: "c", count: 256 * 1024))]
        let saveTask = Task { try await v.saveAsync(entries: beforeClose) }
        await v.closeAsync()
        var saveThrewLocked = false
        do {
            try await saveTask.value
        } catch VaultError.locked {
            saveThrewLocked = true
        }
        XCTAssertFalse(v.isOpen)
        XCTAssertTrue(v.data.entries.isEmpty)
        let afterClose = try Vault.open(at: file, password: "a brand new secret")
        XCTAssertTrue(saveThrewLocked || afterClose.data.entries.first?.name == "before-close")
        afterClose.close()

        do {
            try await v.saveAsync(entries: [ApiEntry(name: "late", key: "sk-late")])
            XCTFail("expected VaultError.locked")
        } catch let error as VaultError {
            XCTAssertEqual(error, .locked)
        }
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

        let sizeMsg = Vault.describeOpenError(VaultError.corrupt("文件为空或超过 16 MB"))
        let legacySizeMsg = Vault.describeOpenError(VaultError.corrupt("文件为空或超过 16 MiB"))
        let exportSizeMsg = Vault.describeExportError(VaultError.corrupt("密钥库超过 16 MB"))
        let exportLegacySizeMsg = Vault.describeExportError(VaultError.corrupt("密钥库超过 16 MiB"))
        let formatMsg = Vault.describeOpenError(VaultError.corrupt("不认识的密钥库格式"))
        let permMsg = Vault.describeOpenError(CocoaError(.fileReadNoPermission))
        XCTAssertTrue(sizeMsg.contains("16 MB"))
        XCTAssertTrue(legacySizeMsg.contains("16 MB"))
        XCTAssertTrue(exportSizeMsg.contains("16 MB"))
        XCTAssertTrue(exportLegacySizeMsg.contains("16 MB"))
        XCTAssertTrue(formatMsg.contains("格式"))
        XCTAssertTrue(permMsg.contains("权限"))
    }

    func testDescribeShellProfileWriteErrorsUsePlainChinese() {
        let invalidName = ShellProfile.describeWriteError(CocoaError(.fileWriteInvalidFileName))
        let noPerm = ShellProfile.describeWriteError(CocoaError(.fileWriteNoPermission))
        let posixPerm = ShellProfile.describeWriteError(POSIXError(.EACCES))
        let bridgedPerm = ShellProfile.describeWriteError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError))
        let outOfSpace = ShellProfile.describeWriteError(CocoaError(.fileWriteOutOfSpace))
        let posixSpace = ShellProfile.describeWriteError(POSIXError(.ENOSPC))
        let readOnly = ShellProfile.describeWriteError(CocoaError(.fileWriteVolumeReadOnly))
        let badEncoding = ShellProfile.describeWriteError(CocoaError(.fileReadInapplicableStringEncoding))
        let missing = ShellProfile.describeWriteError(POSIXError(.ENOENT))
        let fallback = ShellProfile.describeWriteError(NSError(domain: "TestDomain", code: 999))

        XCTAssertTrue(invalidName.contains("格式"))
        XCTAssertEqual(noPerm, posixPerm)
        XCTAssertEqual(noPerm, bridgedPerm)
        XCTAssertTrue(noPerm.contains("权限"))
        XCTAssertEqual(outOfSpace, posixSpace)
        XCTAssertTrue(outOfSpace.contains("空间"))
        XCTAssertTrue(readOnly.contains("只读"))
        XCTAssertTrue(badEncoding.contains("UTF-8"))
        XCTAssertTrue(missing.contains("路径"))
        XCTAssertTrue(fallback.contains("~/.zshrc"))

        for msg in [invalidName, noPerm, outOfSpace, readOnly, badEncoding, missing, fallback] {
            XCTAssertFalse(msg.contains("NSCocoaErrorDomain"))
            XCTAssertFalse(msg.contains("NSPOSIXErrorDomain"))
            XCTAssertFalse(msg.contains("TestDomain"))
        }
    }

    func testDescribeKeychainStoreErrorsUsePlainChinese() {
        let canceled = KeychainUnlock.describeStoreError(KeychainError(status: errSecUserCanceled))
        let authFailed = KeychainUnlock.describeStoreError(KeychainError(status: errSecAuthFailed))
        let noInteract = KeychainUnlock.describeStoreError(KeychainError(status: errSecInteractionNotAllowed))
        let unavailable = KeychainUnlock.describeStoreError(KeychainError(status: errSecNotAvailable))
        let readOnly = KeychainUnlock.describeStoreError(KeychainError(status: errSecReadOnly))
        let duplicate = KeychainUnlock.describeStoreError(KeychainError(status: errSecDuplicateItem))
        let unknownStatus = KeychainUnlock.describeStoreError(KeychainError(status: -99999))
        let nonKeychain = KeychainUnlock.describeStoreError(NSError(domain: "TestDomain", code: 1))

        XCTAssertTrue(canceled.contains("取消"))
        XCTAssertEqual(authFailed, noInteract)
        XCTAssertTrue(authFailed.contains("访问"))
        XCTAssertTrue(unavailable.contains("钥匙串"))
        XCTAssertTrue(readOnly.contains("不可写"))
        XCTAssertTrue(duplicate.contains("已存在"))
        XCTAssertEqual(unknownStatus, nonKeychain)
        XCTAssertFalse(unknownStatus.contains("-99999"))
        XCTAssertFalse(nonKeychain.contains("TestDomain"))
    }

    func testDescribeRekeyErrorsUsePlainChinese() {
        let locked = Vault.describeRekeyError(VaultError.locked)
        let wrongPwd = Vault.describeRekeyError(VaultError.wrongPassword)
        let sizeMB = Vault.describeRekeyError(VaultError.corrupt("密钥库超过 16 MB"))
        let sizeLegacy = Vault.describeRekeyError(VaultError.corrupt("密钥库超过 16 MiB"))
        let corrupt = Vault.describeRekeyError(VaultError.corrupt("数据异常"))
        let exists = Vault.describeRekeyError(VaultError.alreadyExists)
        let noPerm = Vault.describeRekeyError(CocoaError(.fileWriteNoPermission))
        let posixPerm = Vault.describeRekeyError(POSIXError(.EPERM))
        let outOfSpace = Vault.describeRekeyError(CocoaError(.fileWriteOutOfSpace))
        let posixSpace = Vault.describeRekeyError(POSIXError(.ENOSPC))
        let readOnly = Vault.describeRekeyError(POSIXError(.EROFS))
        let missing = Vault.describeRekeyError(CocoaError(.fileNoSuchFile))
        let fallback = Vault.describeRekeyError(NSError(domain: "TestDomain", code: 42))

        XCTAssertTrue(locked.contains("已锁定"))
        XCTAssertTrue(wrongPwd.contains("主密码"))
        XCTAssertEqual(sizeMB, sizeLegacy)
        XCTAssertTrue(sizeMB.contains("16 MB"))
        XCTAssertTrue(corrupt.contains("原密码"))
        XCTAssertTrue(exists.contains("原密码"))
        XCTAssertEqual(noPerm, posixPerm)
        XCTAssertTrue(noPerm.contains("权限"))
        XCTAssertEqual(outOfSpace, posixSpace)
        XCTAssertTrue(outOfSpace.contains("空间"))
        XCTAssertTrue(readOnly.contains("只读"))
        XCTAssertTrue(missing.contains("路径"))
        XCTAssertTrue(fallback.contains("原密码"))

        for msg in [locked, wrongPwd, sizeMB, corrupt, exists, noPerm, outOfSpace, readOnly, missing, fallback] {
            XCTAssertFalse(msg.contains("NSCocoaErrorDomain"))
            XCTAssertFalse(msg.contains("NSPOSIXErrorDomain"))
            XCTAssertFalse(msg.contains("TestDomain"))
        }
    }

    func testDescribeOpenErrorMapsBridgedNSErrorsAndFallbacks() {
        let expectedPermission = "没有权限读取密钥库文件，请检查文件访问权限。"
        let expectedMissing = "找不到密钥库文件 vault.json。"
        let expectedCorrupt = "密钥库文件可能已损坏，无法读取。"
        let expectedGeneric = "无法读取密钥库文件，请检查文件是否损坏或被占用。"

        let bridgedPermissionErrors: [Error] = [
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EPERM.rawValue)),
            POSIXError(.EACCES),
            POSIXError(.EPERM),
        ]
        for error in bridgedPermissionErrors {
            XCTAssertEqual(Vault.describeOpenError(error), expectedPermission)
        }

        let bridgedMissingErrors: [Error] = [
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError),
            NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOENT.rawValue)),
            POSIXError(.ENOENT),
        ]
        for error in bridgedMissingErrors {
            XCTAssertEqual(Vault.describeOpenError(error), expectedMissing)
        }

        let decodingError = DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: [], debugDescription: "corrupt")
        )
        XCTAssertEqual(Vault.describeOpenError(decodingError), expectedCorrupt)

        let unrecognizedErrors: [Error] = [
            CocoaError(.fileReadUnknown),
            POSIXError(.EIO),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EIO.rawValue)),
        ]
        for error in unrecognizedErrors {
            XCTAssertEqual(Vault.describeOpenError(error), expectedGeneric)
        }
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

    func testKeyBox12HelpersAndEncryptedBackupExport() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var testableEntry = ApiEntry(name: "DeepSeek 主账号", provider: "DeepSeek", key: "sk-0123456789abcdef0123456789abcd", envVar: "DEEPSEEK_API_KEY")
        testableEntry.updated = now
        testableEntry.pinned = true
        var staleEntry = ApiEntry(name: "内部网关", provider: "Custom", key: "sk-custom-0123456789abcdef", envVar: "")
        staleEntry.updated = now.addingTimeInterval(-200 * 86_400)
        var recentEntry = ApiEntry(name: "普通条目", provider: "Custom", key: "sk-plain-0123456789abcdef", envVar: "PLAIN_API_KEY")
        recentEntry.updated = now.addingTimeInterval(-45 * 86_400)

        XCTAssertTrue(testableEntry.matches("", filter: .all))
        XCTAssertTrue(testableEntry.matches("", filter: .pinned))
        XCTAssertFalse(staleEntry.matches("", filter: .pinned))
        XCTAssertTrue(testableEntry.matches("", filter: .testable))
        XCTAssertFalse(staleEntry.matches("", filter: .testable))

        var cache = EntryFilterCache()
        XCTAssertEqual(cache.update(entries: [testableEntry, staleEntry, recentEntry], query: "", filter: .pinned), [testableEntry])
        XCTAssertEqual(cache.update(entries: [testableEntry, staleEntry, recentEntry], query: "", filter: .testable), [testableEntry])

        XCTAssertEqual(ApiEntry.relativeAge(from: now, now: now), "今天")
        XCTAssertEqual(ApiEntry.relativeAge(from: now.addingTimeInterval(-5 * 86_400), now: now), "5 天前")
        XCTAssertEqual(ApiEntry.relativeAge(from: now.addingTimeInterval(-45 * 86_400), now: now), "1 个月前")
        XCTAssertEqual(ApiEntry.relativeAge(from: now.addingTimeInterval(-200 * 86_400), now: now), "200 天前 · 建议检查轮换")

        // Ages count calendar days, not 24-hour periods.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 8)))
        XCTAssertEqual(ApiEntry.relativeAge(from: morning.addingTimeInterval(-9 * 3600), now: morning, calendar: calendar), "昨天")
        XCTAssertEqual(ApiEntry.relativeAge(from: morning.addingTimeInterval(-7 * 3600), now: morning, calendar: calendar), "今天")
        var rotated = ApiEntry()
        rotated.secretRotatedAt = calendar.date(from: DateComponents(year: 2026, month: 6, day: 26, hour: 23)) // 180 days, across a DST change
        XCTAssertTrue(rotated.isStale(now: morning, calendar: calendar))
        rotated.secretRotatedAt = calendar.date(from: DateComponents(year: 2026, month: 6, day: 27, hour: 0))
        XCTAssertFalse(rotated.isStale(now: morning.addingTimeInterval(15 * 3600), calendar: calendar))

        // Copies are numbered instead of stacking suffixes.
        XCTAssertEqual(testableEntry.duplicateDraft(takenNames: ["DeepSeek 主账号", "deepseek 主账号 副本"]).name, "DeepSeek 主账号 副本 2")
        XCTAssertEqual(ApiEntry(name: "Demo 副本 2").duplicateDraft(takenNames: ["Demo", "Demo 副本", "Demo 副本 2"]).name, "Demo 副本 3")
        XCTAssertEqual(ApiEntry(name: "副本").duplicateDraft(takenNames: ["副本"]).name, "副本 副本")

        let dup = testableEntry.duplicateDraft()
        XCTAssertNotEqual(dup.id, testableEntry.id)
        XCTAssertFalse(dup.pinned)
        XCTAssertEqual(dup.key, "")
        XCTAssertEqual(dup.name, "DeepSeek 主账号 副本")
        XCTAssertEqual(dup.provider, testableEntry.provider)
        XCTAssertEqual(dup.envVar, testableEntry.envVar)

        let stats = VaultStats.compute([testableEntry, staleEntry, recentEntry], now: now)
        XCTAssertEqual(stats, VaultStats(total: 3, pinned: 1, testable: 1, missingEnvVar: 1, stale: 1))
        XCTAssertTrue(stats.summary.contains("超 180 天未轮换 1"))

        XCTAssertFalse(testableEntry.matches("", filter: .stale, now: now))
        XCTAssertTrue(staleEntry.matches("", filter: .stale, now: now))
        XCTAssertFalse(recentEntry.matches("", filter: .stale, now: now))
        XCTAssertFalse(testableEntry.matches("", filter: .missingEnvVar, now: now))
        XCTAssertTrue(staleEntry.matches("", filter: .missingEnvVar, now: now))
        XCTAssertFalse(recentEntry.matches("", filter: .missingEnvVar, now: now))

        XCTAssertEqual(cache.update(entries: [testableEntry, staleEntry, recentEntry], query: "", filter: .stale, now: now), [staleEntry])
        XCTAssertEqual(cache.update(entries: [testableEntry, staleEntry, recentEntry], query: "", filter: .missingEnvVar, now: now), [staleEntry])

        let legacyWithUpdated = try Vault.jsonDecoder().decode(
            ApiEntry.self,
            from: Data(#"{"id":"leg1","name":"旧条目","key":"sk-legacy-0123456789","created":"2025-01-01T00:00:00Z","updated":"2026-01-01T00:00:00Z"}"#.utf8)
        )
        XCTAssertNil(legacyWithUpdated.secretRotatedAt)
        XCTAssertEqual(legacyWithUpdated.effectiveSecretRotatedAt, legacyWithUpdated.updated)
        XCTAssertTrue(legacyWithUpdated.isStale(now: now))
        let legacyEncoded = try XCTUnwrap(String(data: Vault.jsonEncoder().encode(legacyWithUpdated), encoding: .utf8))
        XCTAssertFalse(legacyEncoded.contains("secretRotatedAt"))

        let legacyCreatedOnly = try Vault.jsonDecoder().decode(
            ApiEntry.self,
            from: Data(#"{"id":"leg2","name":"仅创建日期","key":"sk-legacy2-0123456789","created":"2025-06-01T00:00:00Z"}"#.utf8)
        )
        XCTAssertNil(legacyCreatedOnly.secretRotatedAt)
        XCTAssertEqual(legacyCreatedOnly.effectiveSecretRotatedAt, legacyCreatedOnly.created)
        XCTAssertTrue(legacyCreatedOnly.isStale(now: now))

        let createdNew = ApiEntry.applyEdit(
            existing: nil,
            draft: ApiEntry(name: "新密钥", provider: "OpenAI", key: "sk-proj-new-0123456789"),
            now: now
        )
        XCTAssertEqual(createdNew.secretRotatedAt, now)
        let newEncoded = try XCTUnwrap(String(data: Vault.jsonEncoder().encode(createdNew), encoding: .utf8))
        XCTAssertTrue(newEncoded.contains("\"secretRotatedAt\""))

        var metaDraft = staleEntry
        metaDraft.notes = "仅修改备注"
        metaDraft.name = "改名后的内部网关"
        let afterMetaEdit = ApiEntry.applyEdit(existing: staleEntry, draft: metaDraft, now: now)
        XCTAssertEqual(afterMetaEdit.updated, now)
        XCTAssertEqual(afterMetaEdit.secretRotatedAt, staleEntry.updated)
        XCTAssertTrue(afterMetaEdit.isStale(now: now))
        XCTAssertTrue(afterMetaEdit.matches("", filter: .stale, now: now))
        XCTAssertEqual(ApiEntry.relativeAge(for: afterMetaEdit, now: now), "200 天前 · 建议检查轮换")

        var wsDraft = afterMetaEdit
        wsDraft.key = "  " + afterMetaEdit.key + "  "
        let afterWsEdit = ApiEntry.applyEdit(existing: afterMetaEdit, draft: wsDraft, now: now.addingTimeInterval(86_400))
        XCTAssertEqual(afterWsEdit.secretRotatedAt, afterMetaEdit.secretRotatedAt)
        XCTAssertTrue(afterWsEdit.isStale(now: now.addingTimeInterval(86_400)))

        var rotatedDraft = afterMetaEdit
        rotatedDraft.key = "sk-rotated-9876543210fedcba"
        let afterRotation = ApiEntry.applyEdit(existing: afterMetaEdit, draft: rotatedDraft, now: now)
        XCTAssertEqual(afterRotation.secretRotatedAt, now)
        XCTAssertFalse(afterRotation.isStale(now: now))
        XCTAssertFalse(afterRotation.matches("", filter: .stale, now: now))
        XCTAssertEqual(ApiEntry.relativeAge(for: afterRotation, now: now), "今天")
        XCTAssertEqual(VaultStats.compute([afterMetaEdit, afterRotation], now: now).stale, 1)

        let src = dir.appendingPathComponent("src/vault.json")
        let dst = dir.appendingPathComponent("dst/keybox-backup.json")
        let vault = try Vault.create(at: src, password: "export-pass-123", iterations: 100_000)
        vault.data.entries = [testableEntry]
        try vault.save()
        vault.close()

        try Vault.exportEncryptedBackup(from: src, to: dst)
        XCTAssertEqual(try Data(contentsOf: src), try Data(contentsOf: dst))
        XCTAssertEqual(try posixPermissions(of: dst), 0o600)
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: src, to: src)) { error in
            guard case .invalidDestination(let msg) = error as? VaultError else {
                return XCTFail("expected invalidDestination, got \(error)")
            }
            XCTAssertFalse(msg.contains("密钥库文件有问题"))
            XCTAssertFalse(error.localizedDescription.contains("密钥库文件有问题"))
        }
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: src, to: Vault.backupURL(for: src))) { error in
            guard case .invalidDestination = error as? VaultError else {
                return XCTFail("expected invalidDestination, got \(error)")
            }
        }
        let bad = dir.appendingPathComponent("bad.json")
        try Data("not-json".utf8).write(to: bad)
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: bad, to: dir.appendingPathComponent("never.json")))
    }

    func testVaultStatsCacheCachesRepeatedReadsAndInvalidatesOnChangeOrDayRollover() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day1 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12, minute: 0, second: 0)))
        let sameDayLater = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 18, minute: 30, second: 0)))
        let nextDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12, minute: 0, second: 0)))

        var testableEntry = ApiEntry(name: "DeepSeek 主账号", provider: "DeepSeek", key: "sk-0123456789abcdef0123456789abcd", envVar: "DEEPSEEK_API_KEY")
        testableEntry.updated = day1
        testableEntry.pinned = true
        var almostStaleEntry = ApiEntry(name: "内部网关", provider: "Custom", key: "sk-custom-0123456789abcdef", envVar: "")
        almostStaleEntry.updated = day1.addingTimeInterval(-179.5 * 86_400)
        var entries = [testableEntry, almostStaleEntry]

        var cache = VaultStatsCache()
        let first = cache.update(entries: entries, now: day1, calendar: calendar)
        XCTAssertEqual(first, VaultStats(total: 2, pinned: 1, testable: 1, missingEnvVar: 1, stale: 0))
        XCTAssertEqual(cache.computeCount, 1)

        // Repeated reads on the same calendar day with unchanged entries must hit the cache.
        for _ in 0..<20 {
            let cached = cache.update(entries: entries, now: sameDayLater, calendar: calendar)
            XCTAssertEqual(cached, first)
        }
        XCTAssertEqual(cache.computeCount, 1)

        // Mutating entries invalidates the cache.
        var added = ApiEntry(name: "OpenAI", provider: "OpenAI", key: "sk-proj-0123456789abcdef0123456789", envVar: "OPENAI_API_KEY")
        added.updated = sameDayLater
        entries.append(added)
        let afterAdd = cache.update(entries: entries, now: sameDayLater, calendar: calendar)
        XCTAssertEqual(afterAdd, VaultStats(total: 3, pinned: 1, testable: 2, missingEnvVar: 1, stale: 0))
        XCTAssertEqual(cache.computeCount, 2)

        // Advancing to the next calendar day invalidates the cache and refreshes the 180-day stale count.
        let afterDayAdvance = cache.update(entries: entries, now: nextDay, calendar: calendar)
        XCTAssertEqual(afterDayAdvance, VaultStats(total: 3, pinned: 1, testable: 2, missingEnvVar: 1, stale: 1))
        XCTAssertEqual(cache.computeCount, 3)

        // Further reads on the new day hit the cache again.
        XCTAssertEqual(cache.update(entries: entries, now: nextDay.addingTimeInterval(60), calendar: calendar), afterDayAdvance)
        XCTAssertEqual(cache.computeCount, 3)
    }

    func testVaultStatsCache500Entries60ReadsBenchmark() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let baseNow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12, minute: 0, second: 0)))

        let entries: [ApiEntry] = (0..<500).map { i in
            var entry = ApiEntry(
                name: "Entry \(String(format: "%03d", i))",
                provider: i % 2 == 0 ? "OpenAI" : "DeepSeek",
                key: "sk-synthetic-\(i)-0123456789abcdef",
                baseUrl: i % 5 == 0 ? "https://api.example\(i % 10).com/v1" : "",
                envVar: i % 4 == 0 ? "" : "SYNTHETIC_\(i)_API_KEY",
                notes: "Synthetic note #\(i)"
            )
            entry.pinned = (i % 50 == 0)
            entry.updated = baseNow.addingTimeInterval(i % 10 == 0 ? -200 * 86_400 : -10 * 86_400)
            return entry
        }

        let expected = VaultStats.compute(entries, now: baseNow)
        var cache = VaultStatsCache()
        // Simulate 30 1-Hz countdown ticks + 30 password keystrokes on the same day.
        for tick in 0..<60 {
            let result = cache.update(entries: entries, now: baseNow.addingTimeInterval(Double(tick)), calendar: calendar)
            XCTAssertEqual(result, expected)
        }
        XCTAssertEqual(cache.computeCount, 1, "60 unchanged same-day reads must compute VaultStats only once")
        XCTAssertEqual(cache.stats, expected)
    }

    func testDescribeExportErrorLocalizesWithoutRawDomains() {
        let destMsg = Vault.describeExportError(VaultError.invalidDestination("不能覆盖正在使用的密钥库或自动备份文件"))
        let permMsg = Vault.describeExportError(CocoaError(.fileWriteNoPermission))
        let spaceMsg = Vault.describeExportError(CocoaError(.fileWriteOutOfSpace))
        let posixSpaceMsg = Vault.describeExportError(POSIXError(.ENOSPC))
        let readOnlyMsg = Vault.describeExportError(POSIXError(.EROFS))
        let lockedMsg = Vault.describeExportError(VaultError.locked)

        XCTAssertTrue(destMsg.contains("不能覆盖"))
        XCTAssertFalse(destMsg.contains("密钥库文件有问题"))
        XCTAssertTrue(permMsg.contains("权限"))
        XCTAssertTrue(spaceMsg.contains("空间"))
        XCTAssertTrue(posixSpaceMsg.contains("空间"))
        XCTAssertTrue(readOnlyMsg.contains("只读"))
        XCTAssertTrue(lockedMsg.contains("锁定"))

        for msg in [destMsg, permMsg, spaceMsg, posixSpaceMsg, readOnlyMsg, lockedMsg] {
            XCTAssertFalse(msg.contains("NSCocoaErrorDomain"))
            XCTAssertFalse(msg.contains("NSPOSIXErrorDomain"))
        }
    }

    func testAsyncExportAndFileRestoreMergeReplace() async throws {
        let backupPassword = "backup-pass-123"
        let livePassword = "live-pass-456"
        let srcURL = dir.appendingPathComponent("src-async/vault.json")
        let exportedURL = dir.appendingPathComponent("exported/keybox-backup-20261223.json")

        let srcVault = try Vault.create(at: srcURL, password: backupPassword, iterations: 100_000)
        let entryA = ApiEntry(name: "Primary", provider: "OpenAI", key: "sk-proj-primary-0123456789")
        let entryB = ApiEntry(name: "Secondary", provider: "DeepSeek", key: "sk-ds-secondary-0123456789")
        try await srcVault.saveAsync(entries: [entryA, entryB])

        try await srcVault.exportEncryptedBackupAsync(to: exportedURL)
        XCTAssertEqual(try Data(contentsOf: srcURL), try Data(contentsOf: exportedURL))
        XCTAssertEqual(try posixPermissions(of: exportedURL), 0o600)

        do {
            try await srcVault.exportEncryptedBackupAsync(to: srcURL)
            XCTFail("expected invalidDestination")
        } catch let error as VaultError {
            guard case .invalidDestination = error else { return XCTFail("expected invalidDestination, got \(error)") }
        }
        await srcVault.closeAsync()

        // 1. Fresh install restore from exported backup file.
        let freshURL = dir.appendingPathComponent("fresh/vault.json")
        XCTAssertThrowsError(try Vault.restoreFromFile(at: exportedURL, to: freshURL, password: "wrong")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: freshURL.path))

        let freshRestored = try Vault.restoreFromFile(at: exportedURL, to: freshURL, password: backupPassword)
        XCTAssertTrue(freshRestored.isOpen)
        XCTAssertEqual(freshRestored.data.entries.count, 2)
        XCTAssertEqual(try posixPermissions(of: freshURL), 0o600)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))
        await freshRestored.closeAsync()

        // 2. Corrupt vault recovery from exported backup file when .bak is absent.
        let damagedURL = dir.appendingPathComponent("damaged/vault.json")
        try FileManager.default.createDirectory(at: damagedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damagedBytes = Data("{corrupted-primary".utf8)
        try damagedBytes.write(to: damagedURL)

        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 23
        components.hour = 10
        components.minute = 15
        components.second = 30
        let stamp = try XCTUnwrap(Calendar.current.date(from: components))
        let expectedArchive = damagedURL.deletingLastPathComponent().appendingPathComponent("vault.json.corrupt.20261223-101530")

        XCTAssertThrowsError(try Vault.restoreFromFile(at: exportedURL, to: damagedURL, password: "wrong", timestamp: stamp)) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
        XCTAssertEqual(try Data(contentsOf: damagedURL), damagedBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedArchive.path))

        let recovered = try Vault.restoreFromFile(at: exportedURL, to: damagedURL, password: backupPassword, timestamp: stamp)
        XCTAssertTrue(recovered.isOpen)
        XCTAssertEqual(recovered.data.entries.count, 2)
        XCTAssertEqual(try Data(contentsOf: expectedArchive), damagedBytes)
        XCTAssertEqual(try posixPermissions(of: damagedURL), 0o600)
        XCTAssertEqual(try posixPermissions(of: expectedArchive), 0o600)
        await recovered.closeAsync()

        // 3. MergeEntries & replaceFromFileAsync (.bak rotation + keyChanged).
        let liveURL = dir.appendingPathComponent("live/vault.json")
        let liveVault = try Vault.create(at: liveURL, password: livePassword, iterations: 100_000)
        let localOnly = ApiEntry(name: "Local Only", provider: "Anthropic", key: "sk-ant-local-0123456789")
        let sameKeyDup = ApiEntry(name: "Dup Key", provider: "OpenAI", key: entryA.key)
        try await liveVault.saveAsync(entries: [localOnly, sameKeyDup])

        let mergeResult = Vault.mergeEntries(existing: liveVault.data.entries, incoming: [entryA, entryB])
        XCTAssertEqual(mergeResult.addedCount, 1)
        XCTAssertEqual(mergeResult.skippedCount, 1)
        XCTAssertEqual(mergeResult.merged.count, 3)
        try await liveVault.saveAsync(entries: mergeResult.merged, rotateBackup: true)

        let preReplaceBytes = try Data(contentsOf: liveURL)
        do {
            _ = try await liveVault.replaceFromFileAsync(at: exportedURL, password: "wrong")
            XCTFail("expected wrongPassword")
        } catch let error as VaultError {
            XCTAssertEqual(error, .wrongPassword)
        }
        XCTAssertEqual(try Data(contentsOf: liveURL), preReplaceBytes)
        XCTAssertEqual(liveVault.data.entries.count, 3)

        let replaceResult = try await liveVault.replaceFromFileAsync(at: exportedURL, password: backupPassword)
        XCTAssertEqual(replaceResult.entryCount, 2)
        XCTAssertTrue(replaceResult.keyChanged)
        XCTAssertEqual(liveVault.data.entries.count, 2)
        XCTAssertEqual(try Data(contentsOf: Vault.backupURL(for: liveURL)), preReplaceBytes)
        XCTAssertEqual(try Data(contentsOf: liveURL), try Data(contentsOf: exportedURL))
        XCTAssertEqual(try posixPermissions(of: liveURL), 0o600)
        XCTAssertEqual(try posixPermissions(of: Vault.backupURL(for: liveURL)), 0o600)

        let sameKeyResult = try await liveVault.replaceFromFileAsync(at: exportedURL, password: backupPassword)
        XCTAssertFalse(sameKeyResult.keyChanged)
        XCTAssertEqual(sameKeyResult.entryCount, 2)
        await liveVault.closeAsync()
    }

    func testEncryptedBackupExportSinglePassValidationAndOffMainThread() async throws {
        let src = dir.appendingPathComponent("single-pass/vault.json")
        let vault = try Vault.create(at: src, password: "single-pass-secret", iterations: 100_000)
        vault.data.entries = [
            ApiEntry(name: "Test Key", provider: "OpenAI", key: "sk-single-pass-0123456789abcdef", envVar: "OPENAI_API_KEY")
        ]
        try vault.save()
        vault.close()

        let validBytes = try Data(contentsOf: src)
        _ = try Vault.parseHeader(from: validBytes)

        XCTAssertThrowsError(try Vault.parseHeader(from: Data("not-json".utf8))) {
            XCTAssertEqual($0 as? VaultError, .corrupt("文件头解析失败"))
        }

        // Wrong format field in otherwise valid header JSON
        var badFormatObj = try XCTUnwrap(JSONSerialization.jsonObject(with: validBytes) as? [String: Any])
        badFormatObj["format"] = "other-format"
        let badFormatData = try JSONSerialization.data(withJSONObject: badFormatObj)
        XCTAssertThrowsError(try Vault.parseHeader(from: badFormatData)) {
            XCTAssertEqual($0 as? VaultError, .corrupt("不认识的密钥库格式"))
        }
        let badFormatFile = dir.appendingPathComponent("bad-format.json")
        let badFormatDest = dir.appendingPathComponent("bad-format-out.json")
        try badFormatData.write(to: badFormatFile)
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: badFormatFile, to: badFormatDest)) {
            XCTAssertEqual($0 as? VaultError, .corrupt("不认识的密钥库格式"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: badFormatDest.path))

        // Invalid KDF iterations
        var badIterObj = try XCTUnwrap(JSONSerialization.jsonObject(with: validBytes) as? [String: Any])
        var badKdf = try XCTUnwrap(badIterObj["kdf"] as? [String: Any])
        badKdf["iterations"] = 1_000
        badIterObj["kdf"] = badKdf
        let badIterData = try JSONSerialization.data(withJSONObject: badIterObj)
        XCTAssertThrowsError(try Vault.parseHeader(from: badIterData)) {
            XCTAssertEqual($0 as? VaultError, .corrupt("参数异常"))
        }

        // Empty and oversized (> 16 MiB) files must be rejected before creating destination
        let emptySrc = dir.appendingPathComponent("empty.json")
        let emptyDest = dir.appendingPathComponent("empty-out.json")
        try Data().write(to: emptySrc)
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: emptySrc, to: emptyDest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: emptyDest.path))

        let hugeSrc = dir.appendingPathComponent("huge.json")
        let hugeDest = dir.appendingPathComponent("huge-out.json")
        try Data(count: Vault.maxFileSize + 1).write(to: hugeSrc)
        XCTAssertThrowsError(try Vault.exportEncryptedBackup(from: hugeSrc, to: hugeDest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: hugeDest.path))

        // Off-main-thread export via Task.detached preserves byte-for-byte output and 0o600 permissions
        let asyncDest = dir.appendingPathComponent("detached/keybox-backup.json")
        try await Task.detached(priority: .userInitiated) {
            try Vault.exportEncryptedBackup(from: src, to: asyncDest)
        }.value

        XCTAssertEqual(try Data(contentsOf: asyncDest), validBytes)
        XCTAssertEqual(try posixPermissions(of: asyncDest), 0o600)
        let reopened = try Vault.open(at: asyncDest, password: "single-pass-secret")
        defer { reopened.close() }
        XCTAssertEqual(reopened.data.entries.count, 1)
        XCTAssertEqual(reopened.data.entries[0].key, "sk-single-pass-0123456789abcdef")
    }
}

import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import os

public enum VaultError: Error, Equatable, LocalizedError {
    case wrongPassword
    case corrupt(String)
    case invalidDestination(String)
    case alreadyExists
    case locked

    public var errorDescription: String? {
        switch self {
        case .wrongPassword: return "主密码错误"
        case .corrupt(let why): return "密钥库文件有问题：" + why
        case .invalidDestination(let why): return why
        case .alreadyExists: return "密钥库已经存在"
        case .locked: return "密钥库已锁定"
        }
    }
}

public struct BackupMergeResult: Sendable {
    public let merged: [ApiEntry]
    public let addedCount: Int
    public let skippedCount: Int
}

public struct BackupReplaceResult: Sendable {
    public let entryCount: Int
    public let keyChanged: Bool
}

/// Everything inside the encrypted blob.
public struct VaultData: Codable, Sendable {
    public var entries: [ApiEntry] = []
    public init(entries: [ApiEntry] = []) { self.entries = entries }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([ApiEntry].self, forKey: .entries)
    }
}

/// vault.json — the same format as the Windows version (src/KeyBox/Core/Vault.cs), so the file can be
/// copied between the two: a plaintext header (KDF parameters, nonce) plus one AES-256-GCM blob holding
/// the JSON-encoded VaultData. The key is PBKDF2-HMAC-SHA256 over the NFC-normalised master password;
/// the header is bound to the ciphertext as associated data.
public final class Vault {
    public static let defaultIterations = 600_000
    static let validIterations = 100_000...5_000_000
    static let maxFileSize = 16 * 1024 * 1024
    static let formatName = "keybox-vault", cipherName = "AES-256-GCM", kdfName = "PBKDF2-HMAC-SHA256"
    static let saltSize = 16, keySize = 32, nonceSize = 12, tagSize = 16

    public let fileURL: URL
    private let writeQueue = DispatchQueue(label: "keybox.vault.writer", qos: .userInitiated)
    private let stateLock = NSLock()
    private var _data: VaultData
    private var key: Data
    private var salt: Data
    private var iterations: Int

    public var data: VaultData {
        get { withStateLock { _data } }
        set { withStateLock { _data = newValue } }
    }

    private init(fileURL: URL, key: Data, salt: Data, iterations: Int, data: VaultData) {
        self.fileURL = fileURL
        self.key = key
        self.salt = salt
        self.iterations = iterations
        self._data = data
    }

    private func withStateLock<T>(_ body: () throws -> T) rethrows -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return try body()
    }

    public var isOpen: Bool { withStateLock { !key.isEmpty } }
    /// Salt bytes bound into DraftStash AES-GCM AAD so recovered drafts only unlock the exact same vault.
    public var saltData: Data { withStateLock { salt } }

    public static func exists(at url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    public static func create(at url: URL, password: String, iterations: Int = defaultIterations) throws -> Vault {
        if exists(at: url) { throw VaultError.alreadyExists }
        guard validIterations.contains(iterations) else { throw VaultError.corrupt("参数异常") }
        let salt = randomBytes(saltSize)
        let vault = Vault(fileURL: url, key: deriveKey(password, salt: salt, iterations: iterations),
                          salt: salt, iterations: iterations, data: VaultData())
        do {
            try vault.writeQueue.sync {
                try vault.writeLocked(entries: [], creating: true, updateData: false)
            }
            return vault
        } catch {
            vault.close()
            throw error
        }
    }

    public static func open(at url: URL, password: String) throws -> Vault {
        let header = try readHeader(url)
        guard let salt = Data(base64Encoded: header.kdf.salt) else { throw VaultError.corrupt("文件头参数无效") }
        return try decrypt(url, header: header, key: deriveKey(password, salt: salt, iterations: header.kdf.iterations))
    }

    /// Opens with an already-derived key (Touch ID unlock). Throws wrongPassword if it no longer fits.
    public static func open(at url: URL, key: Data) throws -> Vault {
        try decrypt(url, header: try readHeader(url), key: key)
    }

    public func exportKey() -> Data { withStateLock { key } }

    public func save(rotateBackup: Bool = true) throws {
        let snapshot = withStateLock { _data.entries }
        try writeQueue.sync {
            try writeLocked(entries: snapshot, updateData: false, rotateBackup: rotateBackup)
        }
    }

    /// Captures a value-type snapshot of entries on the calling thread, then serializes JSON encoding,
    /// AES-256-GCM encryption, and atomic backup writes off the main actor.
    public func saveAsync(entries: [ApiEntry]? = nil, rotateBackup: Bool = true) async throws {
        let updateData = entries != nil
        let snapshot = entries ?? withStateLock { _data.entries }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    try self.writeLocked(entries: snapshot, updateData: updateData, rotateBackup: rotateBackup)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("bak")
    }

    /// Copies the already-encrypted vault file to `destination` with owner-only `0o600` permissions
    /// after validating bounds and header. Never decrypts secrets and refuses to overwrite live files.
    public static func exportEncryptedBackup(from source: URL, to destination: URL) throws {
        try validateExportDestination(source: source, destination: destination)
        let (_, data) = try readHeaderWithBytes(source)
        try writeExportedBytes(data, to: destination)
    }

    /// Reads the validated encrypted vault bytes on `writeQueue` (serialized against active saves)
    /// and writes them atomically with `0o600` permissions off the main actor.
    public func exportEncryptedBackupAsync(to destination: URL) async throws {
        try Vault.validateExportDestination(source: fileURL, destination: destination)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                do {
                    guard self.isOpen else { throw VaultError.locked }
                    let (_, bytes) = try Vault.readHeaderWithBytes(self.fileURL)
                    continuation.resume(returning: bytes)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try await Task.detached(priority: .userInitiated) {
            try Vault.writeExportedBytes(data, to: destination)
        }.value
    }

    private static func validateExportDestination(source: URL, destination: URL) throws {
        let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedBackup = backupURL(for: source).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedDest = destination.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDest == resolvedSource || resolvedDest == resolvedBackup {
            throw VaultError.invalidDestination("不能覆盖正在使用的密钥库或自动备份文件")
        }
    }

    private static func writeExportedBytes(_ data: Data, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try writePrivate(data, to: destination)
    }

    /// Merges entries from an imported backup into `existing`, skipping entries whose ID or
    /// non-empty trimmed API key already exists.
    public static func mergeEntries(existing: [ApiEntry], incoming: [ApiEntry]) -> BackupMergeResult {
        var merged = existing
        var seenIds = Set<String>()
        var seenKeys = Set<String>()
        for entry in existing {
            if !entry.id.isEmpty { seenIds.insert(entry.id) }
            let trimmedKey = entry.key.trimmed
            if !trimmedKey.isEmpty { seenKeys.insert(trimmedKey) }
        }
        var added = 0
        var skipped = 0
        for entry in incoming {
            let trimmedKey = entry.key.trimmed
            let duplicate = (!entry.id.isEmpty && seenIds.contains(entry.id))
                || (!trimmedKey.isEmpty && seenKeys.contains(trimmedKey))
            if duplicate {
                skipped += 1
                continue
            }
            merged.append(entry)
            if !entry.id.isEmpty { seenIds.insert(entry.id) }
            if !trimmedKey.isEmpty { seenKeys.insert(trimmedKey) }
            added += 1
        }
        return BackupMergeResult(merged: merged, addedCount: added, skippedCount: skipped)
    }

    /// Validates `backupURL` (size, header, and AES-256-GCM decryption with `password`) before
    /// modifying disk state. Archives any existing `targetURL` to `vault.json.corrupt.<yyyyMMdd-HHmmss>`,
    /// atomically installs the verified backup with `0o600` permissions, and returns the unlocked Vault.
    public static func restoreFromFile(at backupURL: URL, to targetURL: URL, password: String, timestamp: Date = Date()) throws -> Vault {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupURL.path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let (header, rawBytes) = try readHeaderWithBytes(backupURL)
        guard let salt = Data(base64Encoded: header.kdf.salt) else {
            throw VaultError.corrupt("文件头参数无效")
        }
        let opened = try decrypt(targetURL, header: header, key: deriveKey(password, salt: salt, iterations: header.kdf.iterations))
        do {
            try fm.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if fm.fileExists(atPath: targetURL.path) {
                let corruptURL = nextCorruptArchiveURL(for: targetURL, timestamp: timestamp)
                try fm.copyItem(at: targetURL, to: corruptURL)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: corruptURL.path)
            }
            try writePrivate(rawBytes, to: targetURL)
            return opened
        } catch {
            opened.close()
            throw error
        }
    }

    /// Verifies `backupURL` off the main actor, then serializes through `writeQueue` to rotate
    /// the current `vault.json` into `vault.json.bak`, install the verified backup with `0o600`
    /// permissions, and swap in-memory vault state.
    public func replaceFromFileAsync(at backupURL: URL, password: String) async throws -> BackupReplaceResult {
        let targetURL = fileURL
        let (rawBytes, verified): (Data, Vault) = try await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: backupURL.path) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let (header, bytes) = try Vault.readHeaderWithBytes(backupURL)
            guard let salt = Data(base64Encoded: header.kdf.salt) else {
                throw VaultError.corrupt("文件头参数无效")
            }
            let opened = try Vault.decrypt(targetURL, header: header, key: Vault.deriveKey(password, salt: salt, iterations: header.kdf.iterations))
            return (bytes, opened)
        }.value

        return try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                defer { verified.close() }
                do {
                    guard self.isOpen else { throw VaultError.locked }
                    try Vault.writeKeepingBackup(rawBytes, to: self.fileURL, creating: false, rekeying: false, rotateBackup: true)
                    let verifiedSnapshot = verified.withStateLock { () -> (Data, Data, Int, VaultData) in
                        let snap = (verified.key, verified.salt, verified.iterations, verified._data)
                        verified.key = Data()
                        verified._data = VaultData()
                        return snap
                    }
                    let result: BackupReplaceResult = try self.withStateLock {
                        guard !self.key.isEmpty else { throw VaultError.locked }
                        let keyChanged = self.key != verifiedSnapshot.0
                            || self.salt != verifiedSnapshot.1
                            || self.iterations != verifiedSnapshot.2
                        self.key.resetBytes(in: 0..<self.key.count)
                        self.key = verifiedSnapshot.0
                        self.salt = verifiedSnapshot.1
                        self.iterations = verifiedSnapshot.2
                        self._data = verifiedSnapshot.3
                        return BackupReplaceResult(entryCount: verifiedSnapshot.3.entries.count, keyChanged: keyChanged)
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func hasValidBackup(for url: URL) -> Bool {
        let backup = backupURL(for: url)
        guard FileManager.default.fileExists(atPath: backup.path) else { return false }
        return (try? readHeader(backup)) != nil
    }

    /// Verifies that `vault.json.bak` decrypts with `password`, archives the damaged primary file
    /// to `vault.json.corrupt.<yyyyMMdd-HHmmss>`, and atomically promotes the backup into place.
    /// Throws `VaultError.wrongPassword` without touching any file if the password does not match.
    public static func restoreFromBackup(at url: URL, password: String, timestamp: Date = Date()) throws -> Vault {
        let fm = FileManager.default
        let backup = backupURL(for: url)
        guard fm.fileExists(atPath: backup.path) else {
            throw VaultError.corrupt("未找到可用的自动备份")
        }
        let header = try readHeader(backup)
        guard let salt = Data(base64Encoded: header.kdf.salt) else {
            throw VaultError.corrupt("文件头参数无效")
        }
        let opened = try decrypt(url, header: header, key: deriveKey(password, salt: salt, iterations: header.kdf.iterations))
        do {
            if fm.fileExists(atPath: url.path) {
                let corruptURL = nextCorruptArchiveURL(for: url, timestamp: timestamp)
                try fm.copyItem(at: url, to: corruptURL)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: corruptURL.path)
                _ = try fm.replaceItemAt(url, withItemAt: backup)
            } else {
                try fm.moveItem(at: backup, to: url)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return opened
        } catch {
            opened.close()
            throw error
        }
    }

    /// Maps vault open/recovery errors to plain-language user messages without raw internal tokens.
    public static func describeOpenError(_ error: Error) -> String {
        if let vaultError = error as? VaultError {
            switch vaultError {
            case .wrongPassword:
                return "主密码不对，再试一次。"
            case .corrupt(let why):
                if why.contains("16 MiB") || why.contains("为空") {
                    return "密钥库文件为空或超过 16 MiB 大小限制。"
                }
                if why.contains("不认识") || why.contains("格式") {
                    return "无法识别密钥库文件格式，文件可能已被修改或版本不兼容。"
                }
                return "密钥库文件可能已损坏，无法读取。"
            case .invalidDestination(let why):
                return why
            case .alreadyExists:
                return "密钥库文件已经存在。"
            case .locked:
                return "密钥库已锁定。"
            }
        }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileReadNoPermission, .fileWriteNoPermission:
                return "没有权限读取密钥库文件，请检查文件访问权限。"
            case .fileReadNoSuchFile, .fileNoSuchFile:
                return "找不到密钥库文件 vault.json。"
            default:
                break
            }
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EACCES, .EPERM:
                return "没有权限读取密钥库文件，请检查文件访问权限。"
            case .ENOENT:
                return "找不到密钥库文件 vault.json。"
            default:
                break
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError {
                return "没有权限读取密钥库文件，请检查文件访问权限。"
            }
            if nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
                return "找不到密钥库文件 vault.json。"
            }
        } else if nsError.domain == NSPOSIXErrorDomain {
            if nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
                return "没有权限读取密钥库文件，请检查文件访问权限。"
            }
            if nsError.code == Int(ENOENT) {
                return "找不到密钥库文件 vault.json。"
            }
        }
        if error is DecodingError {
            return "密钥库文件可能已损坏，无法读取。"
        }
        return "无法读取密钥库文件，请检查文件是否损坏或被占用。"
    }

    /// Maps backup export errors to plain-language Chinese guidance without raw OS error strings.
    public static func describeExportError(_ error: Error) -> String {
        if let vaultError = error as? VaultError {
            switch vaultError {
            case .invalidDestination(let why):
                return why
            case .locked:
                return "密钥库已锁定，请先解锁后再导出。"
            case .corrupt(let why):
                if why.contains("16 MiB") || why.contains("为空") {
                    return "当前密钥库文件为空或超过 16 MiB 大小限制，无法导出。"
                }
                if why.contains("不认识") || why.contains("格式") {
                    return "当前密钥库文件格式异常，无法导出。"
                }
                return "当前密钥库文件异常，无法导出。"
            case .wrongPassword:
                return "主密码错误，无法导出。"
            case .alreadyExists:
                return "目标位置已存在同名文件，请换一个名称或位置。"
            }
        }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileWriteNoPermission, .fileReadNoPermission:
                return "没有权限写入目标位置，请换一个文件夹或检查权限。"
            case .fileWriteOutOfSpace:
                return "目标磁盘空间不足，请清理空间或换一个位置后重试。"
            case .fileWriteVolumeReadOnly:
                return "目标磁盘为只读，请换一个可写位置。"
            case .fileNoSuchFile, .fileReadNoSuchFile, .fileWriteInvalidFileName:
                return "目标路径无效或源文件不存在，请重新选择保存位置。"
            default:
                break
            }
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EACCES, .EPERM:
                return "没有权限写入目标位置，请换一个文件夹或检查权限。"
            case .ENOSPC, .EDQUOT:
                return "目标磁盘空间不足，请清理空间或换一个位置后重试。"
            case .EROFS:
                return "目标磁盘为只读，请换一个可写位置。"
            case .ENOENT, .ENOTDIR, .EISDIR, .ENAMETOOLONG:
                return "目标路径无效，请重新选择保存位置。"
            default:
                break
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileWriteNoPermissionError || nsError.code == NSFileReadNoPermissionError {
                return "没有权限写入目标位置，请换一个文件夹或检查权限。"
            }
            if nsError.code == NSFileWriteOutOfSpaceError {
                return "目标磁盘空间不足，请清理空间或换一个位置后重试。"
            }
            if nsError.code == NSFileWriteVolumeReadOnlyError {
                return "目标磁盘为只读，请换一个可写位置。"
            }
            if nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileWriteInvalidFileNameError {
                return "目标路径无效或源文件不存在，请重新选择保存位置。"
            }
        } else if nsError.domain == NSPOSIXErrorDomain {
            if nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
                return "没有权限写入目标位置，请换一个文件夹或检查权限。"
            }
            if nsError.code == Int(ENOSPC) || nsError.code == Int(EDQUOT) {
                return "目标磁盘空间不足，请清理空间或换一个位置后重试。"
            }
            if nsError.code == Int(EROFS) {
                return "目标磁盘为只读，请换一个可写位置。"
            }
            if nsError.code == Int(ENOENT) || nsError.code == Int(ENOTDIR) || nsError.code == Int(EISDIR) || nsError.code == Int(ENAMETOOLONG) {
                return "目标路径无效，请重新选择保存位置。"
            }
        }
        return "导出失败，请检查目标路径权限与磁盘空间。"
    }

    private static func nextCorruptArchiveURL(for url: URL, timestamp: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: timestamp)
        let dir = url.deletingLastPathComponent()
        let baseName = "\(url.lastPathComponent).corrupt.\(stamp)"
        let baseURL = dir.appendingPathComponent(baseName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: baseURL.path) { return baseURL }
        var index = 1
        while true {
            let candidate = dir.appendingPathComponent("\(baseName)-\(index)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    private func writeLocked(entries: [ApiEntry], creating: Bool = false, rekeying: Bool = false, updateData: Bool = false, rotateBackup: Bool = true) throws {
        let snapshot: (key: Data, salt: Data, iterations: Int) = withStateLock { (key, salt, iterations) }
        guard !snapshot.key.isEmpty else { throw VaultError.locked }
        let encoded = try Vault.encrypt(entries: entries, key: snapshot.key, salt: snapshot.salt, iterations: snapshot.iterations)
        try Vault.writeKeepingBackup(encoded, to: fileURL, creating: creating, rekeying: rekeying, rotateBackup: rotateBackup)
        if updateData {
            withStateLock {
                if !self.key.isEmpty { self._data = VaultData(entries: entries) }
            }
        }
    }

    private static func encrypt(entries: [ApiEntry], key: Data, salt: Data, iterations: Int) throws -> Data {
        var plaintext = try Vault.jsonEncoder().encode(VaultData(entries: entries))
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        guard plaintext.count <= Vault.maxFileSize else { throw VaultError.corrupt("密钥库超过 16 MiB") }
        let nonce = Vault.randomBytes(Vault.nonceSize)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key),
                                      nonce: AES.GCM.Nonce(data: nonce),
                                      authenticating: Vault.aad(iterations: iterations, salt: salt))
        let header = Header(kdf: Kdf(iterations: iterations, salt: salt.base64EncodedString()),
                            nonce: nonce.base64EncodedString(),
                            data: (sealed.ciphertext + sealed.tag).base64EncodedString())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let encoded = try encoder.encode(header)
        guard encoded.count <= Vault.maxFileSize else { throw VaultError.corrupt("密钥库超过 16 MiB") }
        return encoded
    }

    public struct PendingKey: Sendable {
        let key: Data, salt: Data, iterations: Int
    }

    /// The slow half of a password change (PBKDF2); fine to run off the main thread.
    public static func prepareKey(_ newPassword: String) -> PendingKey {
        let salt = randomBytes(saltSize)
        return PendingKey(key: deriveKey(newPassword, salt: salt, iterations: defaultIterations), salt: salt, iterations: defaultIterations)
    }

    /// Snapshot the derivation inputs on the owning thread so a lock can close the vault safely.
    public func prepareChange(current: String, new: String) -> Task<PendingKey?, Never> {
        let snapshot: (key: Data, salt: Data, iterations: Int) = withStateLock { (key, salt, iterations) }
        return Task.detached {
            guard !snapshot.key.isEmpty else { return nil }
            var candidate = Vault.deriveKey(current, salt: snapshot.salt, iterations: snapshot.iterations)
            defer { candidate.resetBytes(in: 0..<candidate.count) }
            guard candidate == snapshot.key else { return nil }
            return Vault.prepareKey(new)
        }
    }

    /// Re-encrypts the vault under a key from prepareKey.
    public func rekey(_ next: PendingKey) throws {
        try writeQueue.sync {
            try rekeyLocked(next)
        }
    }

    public func rekeyAsync(_ next: PendingKey) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    try self.rekeyLocked(next)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func rekeyLocked(_ next: PendingKey) throws {
        let (open, entriesSnapshot): (Bool, [ApiEntry]) = withStateLock { (!key.isEmpty, _data.entries) }
        guard open else { throw VaultError.locked }
        var newKeyCopy = next.key
        defer { newKeyCopy.resetBytes(in: 0..<newKeyCopy.count) }
        let encoded = try Vault.encrypt(entries: entriesSnapshot, key: newKeyCopy, salt: next.salt, iterations: next.iterations)
        try Vault.writeKeepingBackup(encoded, to: fileURL, creating: false, rekeying: true)
        withStateLock {
            self.key.resetBytes(in: 0..<self.key.count)
            self.key = next.key
            self.salt = next.salt
            self.iterations = next.iterations
        }
    }

    public func close() {
        writeQueue.sync {
            closeLocked()
        }
    }

    public func closeAsync() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async {
                self.closeLocked()
                continuation.resume()
            }
        }
    }

    private func closeLocked() {
        withStateLock {
            key.resetBytes(in: 0..<key.count)
            key = Data()
            _data = VaultData()
        }
    }

    // MARK: - format

    struct Header: Codable {
        var format = Vault.formatName
        var version = 1
        var kdf: Kdf
        var cipher = Vault.cipherName
        var nonce: String
        var data: String
    }

    struct Kdf: Codable {
        var name = Vault.kdfName
        var iterations: Int
        var salt: String
    }

    private static func readBounded(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var bytes = Data()
        while bytes.count <= maxFileSize,
              let chunk = try file.read(upToCount: maxFileSize + 1 - bytes.count), !chunk.isEmpty {
            bytes.append(chunk)
        }
        guard !bytes.isEmpty, bytes.count <= maxFileSize else {
            throw VaultError.corrupt("文件为空或超过 16 MiB")
        }
        return bytes
    }

    static func readHeader(_ url: URL) throws -> Header {
        try readHeaderWithBytes(url).header
    }

    static func readHeaderWithBytes(_ url: URL) throws -> (header: Header, bytes: Data) {
        let bytes = try readBounded(url)
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: bytes) }
        catch { throw VaultError.corrupt("文件头解析失败") }
        guard header.format == formatName, header.version == 1, header.kdf.name == kdfName, header.cipher == cipherName
        else { throw VaultError.corrupt("不认识的密钥库格式") }
        guard validIterations.contains(header.kdf.iterations),
              Data(base64Encoded: header.kdf.salt)?.count == saltSize,
              Data(base64Encoded: header.nonce)?.count == nonceSize,
              (Data(base64Encoded: header.data)?.count ?? 0) >= tagSize
        else { throw VaultError.corrupt("参数异常") }
        return (header, bytes)
    }

    static func decrypt(_ url: URL, header: Header, key: Data) throws -> Vault {
        guard key.count == keySize,
              let salt = Data(base64Encoded: header.kdf.salt),
              let nonce = Data(base64Encoded: header.nonce),
              let blob = Data(base64Encoded: header.data),
              blob.count >= tagSize
        else { throw VaultError.corrupt("文件内容已损坏") }
        var plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: blob.prefix(blob.count - tagSize),
                                            tag: blob.suffix(tagSize))
            plaintext = try AES.GCM.open(box, using: SymmetricKey(data: key),
                                         authenticating: aad(iterations: header.kdf.iterations, salt: salt))
        } catch CryptoKitError.authenticationFailure {
            throw VaultError.wrongPassword
        }
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        let data: VaultData
        do { data = try jsonDecoder().decode(VaultData.self, from: plaintext) }
        catch { throw VaultError.corrupt("条目解析失败") }
        return Vault(fileURL: url, key: key, salt: salt, iterations: header.kdf.iterations, data: data)
    }

    static func aad(iterations: Int, salt: Data) -> Data {
        Data("\(formatName)|1|\(kdfName)|\(iterations)|\(salt.base64EncodedString())|\(cipherName)".utf8)
    }

    static func deriveKey(_ password: String, salt: Data, iterations: Int) -> Data {
        let bytes = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: keySize)
        let status = salt.withUnsafeBytes { (saltBuffer: UnsafeRawBufferPointer) -> Int32 in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes, bytes.count,
                                 saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                 &out, out.count)
        }
        precondition(status == Int32(kCCSuccess), "PBKDF2 failed: \(status)")
        return Data(out)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "no randomness")
        return Data(bytes)
    }

    /// Writes atomically (temp file + rename) with 0o600 permissions, optionally keeping the previous version as vault.json.bak.
    static func writeKeepingBackup(_ content: Data, to url: URL, creating: Bool, rekeying: Bool, rotateBackup: Bool = true) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if creating {
            try writePrivate(content, to: url, creating: true)
            return
        }
        let backup = backupURL(for: url)
        if rekeying {
            // A successful password change must not leave a copy readable with the old password.
            try writePrivate(content, to: backup)
        } else if rotateBackup {
            try writePrivate(try readBounded(url), to: backup)
        }
        try writePrivate(content, to: url)
    }

    private static func writePrivate(_ data: Data, to url: URL, creating: Bool = false) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".keybox-\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
        guard fd >= 0 else {
            let err = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); Darwin.unlink(temp.path) }
        try file.write(contentsOf: data)
        try file.synchronize()
        if creating {
            guard Darwin.link(temp.path, url.path) == 0 else {
                let err = errno
                if err == EEXIST { throw VaultError.alreadyExists }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }
        } else {
            guard Darwin.rename(temp.path, url.path) == 0 else {
                let err = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }
        }
    }

    // Dates are written like .NET does (ISO 8601 with the local UTC offset) and read with up to 7
    // fractional digits, which is what the Windows version writes.
    public static func jsonEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(ISODate.format(date))
        }
        return encoder
    }

    public static func jsonDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let text = try c.decode(String.self)
            guard let date = ISODate.parse(text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad date " + text)
            }
            return date
        }
        return decoder
    }
}

public enum ISODate {
    private static let formatter = OSAllocatedUnfairLock<ISO8601DateFormatter>(uncheckedState: {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .autoupdatingCurrent
        return f
    }())

    private static let parser = OSAllocatedUnfairLock<ISO8601DateFormatter>(uncheckedState: {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }())

    public static func format(_ date: Date) -> String {
        formatter.withLockUnchecked { $0.string(from: date) }
    }

    /// Accepts "2026-10-29T16:08:48.7538952-04:00", "...Z", or no fraction at all.
    public static func parse(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: "."), let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) else {
            return parser.withLockUnchecked { $0.date(from: text) }
        }
        let wholeText = String(text[..<dot]) + String(text[zone...])
        guard let whole = parser.withLockUnchecked({ $0.date(from: wholeText) }) else { return nil }
        let digits = text[text.index(after: dot)..<zone]
        guard let fraction = Double("0." + digits) else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}

// The app hands a freshly opened Vault from a background task (PBKDF2) back to the main actor;
// after that it is only used there.
extension Vault: @unchecked Sendable {}

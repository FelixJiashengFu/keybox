import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import os

public enum VaultError: Error, Equatable, LocalizedError {
    case wrongPassword
    case corrupt(String)
    case alreadyExists
    case locked

    public var errorDescription: String? {
        switch self {
        case .wrongPassword: return "主密码错误"
        case .corrupt(let why): return "密钥库文件有问题：" + why
        case .alreadyExists: return "密钥库已经存在"
        case .locked: return "密钥库已锁定"
        }
    }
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

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    public var isOpen: Bool { withStateLock { !key.isEmpty } }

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
        guard let salt = Data(base64Encoded: header.kdf.salt) else { throw VaultError.corrupt("salt") }
        return try decrypt(url, header: header, key: deriveKey(password, salt: salt, iterations: header.kdf.iterations))
    }

    /// Opens with an already-derived key (Touch ID unlock). Throws wrongPassword if it no longer fits.
    public static func open(at url: URL, key: Data) throws -> Vault {
        try decrypt(url, header: try readHeader(url), key: key)
    }

    public func exportKey() -> Data { withStateLock { key } }

    public func save() throws {
        let snapshot = withStateLock { _data.entries }
        try writeQueue.sync {
            try writeLocked(entries: snapshot, updateData: false)
        }
    }

    /// Captures a value-type snapshot of entries on the calling thread, then serializes JSON encoding,
    /// AES-256-GCM encryption, and atomic backup writes off the main actor.
    public func saveAsync(entries: [ApiEntry]? = nil) async throws {
        let updateData = entries != nil
        let snapshot = entries ?? withStateLock { _data.entries }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    try self.writeLocked(entries: snapshot, updateData: updateData)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func writeLocked(entries: [ApiEntry], creating: Bool = false, rekeying: Bool = false, updateData: Bool = false) throws {
        let snapshot: (key: Data, salt: Data, iterations: Int) = withStateLock { (key, salt, iterations) }
        guard !snapshot.key.isEmpty else { throw VaultError.locked }
        let encoded = try Vault.encrypt(entries: entries, key: snapshot.key, salt: snapshot.salt, iterations: snapshot.iterations)
        try Vault.writeKeepingBackup(encoded, to: fileURL, creating: creating, rekeying: rekeying)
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
        let bytes = try readBounded(url)
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: bytes) }
        catch { throw VaultError.corrupt("文件头解析失败") }
        guard header.format == formatName, header.version == 1, header.kdf.name == kdfName, header.cipher == cipherName
        else { throw VaultError.corrupt("不认识的密钥库格式") }
        guard validIterations.contains(header.kdf.iterations),
              Data(base64Encoded: header.kdf.salt)?.count == saltSize,
              Data(base64Encoded: header.nonce)?.count == nonceSize
        else { throw VaultError.corrupt("参数异常") }
        return header
    }

    static func decrypt(_ url: URL, header: Header, key: Data) throws -> Vault {
        guard key.count == keySize,
              let salt = Data(base64Encoded: header.kdf.salt),
              let nonce = Data(base64Encoded: header.nonce),
              let blob = Data(base64Encoded: header.data),
              blob.count >= tagSize
        else { throw VaultError.corrupt("base64") }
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

    /// Writes atomically (temp file + rename) with 0o600 permissions, keeping the previous version as vault.json.bak.
    static func writeKeepingBackup(_ content: Data, to url: URL, creating: Bool, rekeying: Bool) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if creating {
            try writePrivate(content, to: url, creating: true)
            return
        }
        let backup = url.appendingPathExtension("bak")
        if rekeying {
            // A successful password change must not leave a copy readable with the old password.
            try writePrivate(content, to: backup)
        } else {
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

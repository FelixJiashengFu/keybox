import CommonCrypto
import CryptoKit
import Foundation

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
public struct VaultData: Codable {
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
    public var data: VaultData
    private var key: Data
    private var salt: Data
    private var iterations: Int

    private init(fileURL: URL, key: Data, salt: Data, iterations: Int, data: VaultData) {
        self.fileURL = fileURL
        self.key = key
        self.salt = salt
        self.iterations = iterations
        self.data = data
    }

    public var isOpen: Bool { !key.isEmpty }
    public var saltData: Data { salt }

    public static func exists(at url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    public static func create(at url: URL, password: String, iterations: Int = defaultIterations) throws -> Vault {
        if exists(at: url) { throw VaultError.alreadyExists }
        guard validIterations.contains(iterations) else { throw VaultError.corrupt("参数异常") }
        let salt = randomBytes(saltSize)
        let vault = Vault(fileURL: url, key: deriveKey(password, salt: salt, iterations: iterations),
                          salt: salt, iterations: iterations, data: VaultData())
        try vault.write(creating: true)
        return vault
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

    public func exportKey() -> Data { key }

    public func save(rotateBackup: Bool = true) throws {
        try write(rotateBackup: rotateBackup)
    }

    public static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("bak")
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
                _ = try fm.replaceItemAt(url, withItemAt: backup)
            } else {
                try fm.moveItem(at: backup, to: url)
            }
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

    private func write(creating: Bool = false, rekeying: Bool = false, rotateBackup: Bool = true) throws {
        guard isOpen else { throw VaultError.locked }
        var plaintext = try Vault.jsonEncoder().encode(data)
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
        try Vault.writeKeepingBackup(encoded, to: fileURL, creating: creating, rekeying: rekeying, rotateBackup: rotateBackup)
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
        Task.detached { [key, salt, iterations] in
            guard !key.isEmpty, Vault.deriveKey(current, salt: salt, iterations: iterations) == key else { return nil }
            return Vault.prepareKey(new)
        }
    }

    /// Re-encrypts the vault under a key from prepareKey.
    public func rekey(_ next: PendingKey) throws {
        guard isOpen else { throw VaultError.locked }
        let previous = (key, salt, iterations)
        key = next.key
        salt = next.salt
        iterations = next.iterations
        do { try write(rekeying: true) } catch {
            (key, salt, iterations) = previous
            throw error
        }
    }

    public func changePassword(_ newPassword: String) throws { try rekey(Vault.prepareKey(newPassword)) }

    public func checkPassword(_ password: String) -> Bool {
        isOpen && Vault.deriveKey(password, salt: salt, iterations: iterations) == key
    }

    public func close() {
        key.resetBytes(in: 0..<key.count)
        key = Data()
        data = VaultData()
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
              Data(base64Encoded: header.nonce)?.count == nonceSize,
              (Data(base64Encoded: header.data)?.count ?? 0) >= tagSize
        else { throw VaultError.corrupt("参数异常") }
        return header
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

    /// Writes atomically (temp file + rename), optionally keeping the previous version as vault.json.bak.
    static func writeKeepingBackup(_ content: Data, to url: URL, creating: Bool, rekeying: Bool, rotateBackup: Bool = true) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if creating {
            let temp = url.deletingLastPathComponent().appendingPathComponent(".keybox-\(UUID().uuidString).tmp")
            try content.write(to: temp, options: .withoutOverwriting)
            do { try fm.moveItem(at: temp, to: url) } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            return
        }
        let backup = backupURL(for: url)
        if rekeying {
            // A successful password change must not leave a copy readable with the old password.
            try content.write(to: backup, options: .atomic)
        } else if rotateBackup {
            try readBounded(url).write(to: backup, options: .atomic)
        }
        try content.write(to: url, options: .atomic)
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
    public static func format(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f.string(from: date)
    }

    /// Accepts "2026-10-29T16:08:48.7538952-04:00", "...Z", or no fraction at all.
    public static func parse(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let dot = text.firstIndex(of: "."), let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" })
        else { return f.date(from: text) }
        guard let whole = f.date(from: String(text[..<dot]) + String(text[zone...])) else { return nil }
        let digits = text[text.index(after: dot)..<zone]
        guard let fraction = Double("0." + digits) else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}

// The app hands a freshly opened Vault from a background task (PBKDF2) back to the main actor;
// after that it is only used there.
extension Vault: @unchecked Sendable {}

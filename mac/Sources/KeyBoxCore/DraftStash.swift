import CryptoKit
import Foundation

/// Serializable snapshot of an in-progress edit session.
public struct DraftSnapshot: Codable, Equatable {
    public var editingID: String?
    public var draft: ApiEntry
    public var baseline: ApiEntry

    public init(editingID: String?, draft: ApiEntry, baseline: ApiEntry) {
        self.editingID = editingID
        self.draft = draft
        self.baseline = baseline
    }
}

/// Holds an encrypted in-memory snapshot of an unsaved edit draft across an automatic lock.
/// Plaintext secrets are encrypted with AES-256-GCM under the vault's derived key before the
/// vault closes, so no plaintext secret or decryption key remains in memory while locked.
public final class DraftStash {
    private static let nonceSize = 12

    private var vaultPath: String?
    private var salt: Data?
    private var nonce: Data?
    private var ciphertext: Data?
    private var tag: Data?

    public init() {}

    public var hasDraft: Bool { ciphertext != nil }

    /// Encrypts and stashes the draft in memory using the currently open vault's key.
    public func stash(vault: Vault, editingID: String?, draft: ApiEntry, baseline: ApiEntry) {
        clear()
        guard vault.isOpen else { return }

        var key = vault.exportKey()
        defer { key.resetBytes(in: 0..<key.count) }
        guard !key.isEmpty else { return }

        let snapshot = DraftSnapshot(editingID: editingID, draft: draft, baseline: baseline)
        guard var plaintext = try? Vault.jsonEncoder().encode(snapshot) else { return }
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }

        let normalizedPath = Self.normalizePath(vault.fileURL)
        let vaultSalt = vault.saltData
        let iv = Vault.randomBytes(Self.nonceSize)
        guard let gcmNonce = try? AES.GCM.Nonce(data: iv),
              let sealed = try? AES.GCM.seal(plaintext,
                                             using: SymmetricKey(data: key),
                                             nonce: gcmNonce,
                                             authenticating: Self.aad(path: normalizedPath, salt: vaultSalt))
        else { return }

        vaultPath = normalizedPath
        salt = vaultSalt
        nonce = iv
        ciphertext = Data(sealed.ciphertext)
        tag = Data(sealed.tag)
    }

    /// Attempts to decrypt and consume the stashed draft using the newly unlocked vault.
    /// Always clears the stash immediately, whether restoration succeeds or fails (e.g. different vault).
    public func restore(using vault: Vault) -> DraftSnapshot? {
        let savedPath = vaultPath
        var savedSalt = salt
        var savedNonce = nonce
        var savedCipher = ciphertext
        var savedTag = tag

        vaultPath = nil
        salt = nil
        nonce = nil
        ciphertext = nil
        tag = nil

        defer {
            Self.zero(&savedSalt)
            Self.zero(&savedNonce)
            Self.zero(&savedCipher)
            Self.zero(&savedTag)
        }

        guard vault.isOpen,
              let savedPath,
              let saltBytes = savedSalt,
              let nonceBytes = savedNonce,
              let cipherBytes = savedCipher,
              let tagBytes = savedTag
        else { return nil }

        let normalizedPath = Self.normalizePath(vault.fileURL)
        guard savedPath == normalizedPath, saltBytes == vault.saltData else { return nil }

        var key = vault.exportKey()
        defer { key.resetBytes(in: 0..<key.count) }
        guard !key.isEmpty else { return nil }

        guard let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceBytes),
                                               ciphertext: cipherBytes,
                                               tag: tagBytes),
              var plaintext = try? AES.GCM.open(box,
                                                using: SymmetricKey(data: key),
                                                authenticating: Self.aad(path: savedPath, salt: saltBytes))
        else { return nil }
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }

        return try? Vault.jsonDecoder().decode(DraftSnapshot.self, from: plaintext)
    }

    /// Zeroes and discards any stashed encrypted draft immediately.
    public func clear() {
        vaultPath = nil
        Self.zero(&salt)
        Self.zero(&nonce)
        Self.zero(&ciphertext)
        Self.zero(&tag)
    }

    /// Exposes a copy of the raw ciphertext bytes for unit testing.
    var ciphertextCopyForTests: Data? { ciphertext }

    private static func normalizePath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func aad(path: String, salt: Data) -> Data {
        Data("keybox-draft-stash|1|\(path)|\(salt.base64EncodedString())".utf8)
    }

    private static func zero(_ data: inout Data?) {
        if var bytes = data {
            bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex)
        }
        data = nil
    }
}

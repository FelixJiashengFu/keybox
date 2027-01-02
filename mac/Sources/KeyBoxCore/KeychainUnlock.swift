import Foundation
import Security

public struct KeychainError: Error, LocalizedError {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var errorDescription: String? {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "钥匙串错误 \(status)"
    }
}

/// Optional "unlock without the master password": the vault key, kept as a generic password in the
/// user's login keychain. The app asks for Touch ID or the Mac login password (LocalAuthentication)
/// before it reads it.
public enum KeychainUnlock {
    static let service = "密钥匣 KeyBox"

    struct Stored: Codable {
        let key: String
    }

    static func baseQuery(_ paths: DataPaths) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: paths.dir.path]
    }

    public static func store(_ vault: Vault, paths: DataPaths) throws {
        remove(paths)
        let payload = try JSONEncoder().encode(Stored(key: vault.exportKey().base64EncodedString()))
        var query = baseQuery(paths)
        query[kSecAttrLabel as String] = "密钥匣 KeyBox 解锁钥匙"
        query[kSecValueData as String] = payload
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Maps keychain storage errors to plain-language Chinese guidance without raw Security framework text.
    public static func describeStoreError(_ error: Error) -> String {
        if let keychainError = error as? KeychainError {
            switch keychainError.status {
            case errSecUserCanceled:
                return "已取消钥匙串授权，未开启免密解锁。"
            case errSecAuthFailed, errSecInteractionNotAllowed, errSecNoAccessForItem:
                return "无法访问登录钥匙串，请在系统提示时允许访问，或先解锁钥匙串后重试。"
            case errSecNotAvailable, errSecNoSuchKeychain, errSecInvalidKeychain:
                return "当前无法使用登录钥匙串，请检查「钥匙串访问」设置后重试。"
            case errSecReadOnly, errSecWrPerm:
                return "登录钥匙串当前不可写，请检查钥匙串权限后重试。"
            case errSecDuplicateItem:
                return "钥匙串中已存在旧的解锁记录，请重试或在「钥匙串访问」中清理旧条目。"
            default:
                return "存进钥匙串失败，请检查登录钥匙串状态和访问权限后重试。"
            }
        }
        return "存进钥匙串失败，请检查登录钥匙串状态和访问权限后重试。"
    }

    public static func remove(_ paths: DataPaths) {
        SecItemDelete(baseQuery(paths) as CFDictionary)
    }

    /// The opened vault, or nil when there is no stored key or it is stale (it is then removed).
    public static func open(_ paths: DataPaths) -> Vault? {
        var query = baseQuery(paths)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let key = Data(base64Encoded: stored.key)
        else { return nil }
        do {
            return try Vault.open(at: paths.vault, key: key)
        } catch VaultError.wrongPassword {
            remove(paths)
            return nil
        } catch {
            return nil
        }
    }
}

#if canImport(Security)
import Foundation
import Security

/// The tokens in the Keychain, in an access group the app and the keyboard share.
public struct KeychainTokenStore: TokenStore {
    public struct KeychainError: Error {
        public let status: OSStatus
    }

    private let service: String
    private let account = "tokens"
    private let accessGroup: String?

    public init(service: String = "app.getmirza.keyboard.session", accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup?.isEmpty == false ? accessGroup : nil
    }

    private func query(group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Runs `work` with the shared group; a build that does not have the group (no team,
    /// as on the simulator) uses the app's own keychain instead.
    private func withGroup(_ work: ([String: Any]) -> OSStatus) -> OSStatus {
        let status = work(query(group: accessGroup))
        if status == errSecMissingEntitlement, accessGroup != nil { return work(query(group: nil)) }
        return status
    }

    public func load() throws -> Tokens? {
        var item: CFTypeRef?
        let status = withGroup { base in
            var query = base
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            return SecItemCopyMatching(query as CFDictionary, &item)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    public func save(_ tokens: Tokens) throws {
        let data = try JSONEncoder().encode(tokens)
        let status = withGroup { base in
            SecItemDelete(base as CFDictionary)
            var query = base
            query[kSecValueData as String] = data
            // The app renews the token while it runs behind another app, after the first unlock.
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func clear() throws {
        let status = withGroup { SecItemDelete($0 as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
#endif

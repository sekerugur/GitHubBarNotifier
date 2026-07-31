import Foundation
import Security

enum KeychainError: Error, LocalizedError {
    case encoding
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .encoding: return "Failed to encode token as UTF-8."
        case .status(let s): return "Keychain error (OSStatus \(s))."
        }
    }
}

final class KeychainService {
    private let service = "com.ugurseker.github-bar-notifier"
    private let account = "github-pat"

    func savePAT(_ token: String) throws {
        guard let data = token.data(using: .utf8) else { throw KeychainError.encoding }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Prefer add-then-update over delete-then-add: SecItemDelete on an item
        // whose ACL was recorded by a different cdhash (i.e. any prior build
        // of this ad-hoc-signed app) prompts the user. Add is silent.
        var attrs = query
        attrs[kSecValueData as String] = data
        let addStatus = SecItemAdd(attrs as CFDictionary, nil)
        if addStatus == errSecSuccess { return }

        if addStatus == errSecDuplicateItem {
            let update: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            guard updateStatus == errSecSuccess else { throw KeychainError.status(updateStatus) }
            return
        }

        throw KeychainError.status(addStatus)
    }

    func loadPAT() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deletePAT() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }
}

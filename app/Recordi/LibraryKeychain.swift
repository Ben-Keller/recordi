import Foundation
import Security
import RecordiCore

enum LibraryKeychain {
    private static let service = "local.recordi.library.openai"
    private static let account = "openai-api-key"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    /// Call only after the user opens AI settings, or after they have opted into saved-key use.
    static func read() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw error(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw RecordiError("The saved OpenAI API key could not be read. Save it again in Library Settings.")
        }
        return value
    }

    static func save(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 20, value.count <= 4096, !value.contains(where: { $0.isWhitespace }) else {
            throw RecordiError("Enter an OpenAI API key without spaces.")
        }
        let data = Data(value.utf8)
        let changes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "Recordi — OpenAI summaries"
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw error(status) }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }

    private static func error(_ status: OSStatus) -> RecordiError {
        if status == errSecUserCanceled || status == errSecAuthFailed {
            return RecordiError("Keychain access was not allowed. Open Library Settings to try again.")
        }
        if status == errSecInteractionNotAllowed {
            return RecordiError("Unlock your login Keychain, then open Library Settings to try again.")
        }
        return RecordiError("Recordi could not access its saved API key in Keychain (error \(status)).")
    }
}

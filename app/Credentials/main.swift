import Foundation
import Security

// Keep this executable stable between ordinary app updates: local/self-signed
// macOS Keychain partitions trust its code hash, independently of the outer app.
struct Request: Decodable { let action: String; let key: String?; let interactive: Bool; let testID: String? }
struct Reply: Encodable { let status: Int32; let key: String? }
func perform() throws -> Reply {
    try CredentialIdentity.validateParent()
    var data = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 1024), !chunk.isEmpty {
        data.append(chunk)
        guard data.count <= 8192 else { return Reply(status: errSecParam, key: nil) }
    }
    let request = try JSONDecoder().decode(Request.self, from: data)
    var service = "local.recordi.credentials.openai.v1"
    if let testID = request.testID {
        guard UUID(uuidString: testID) != nil else { return Reply(status: errSecParam, key: nil) }
        service += ".test." + testID
    }
    var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service, kSecAttrAccount as String: "openai-api-key",
        kSecAttrSynchronizable as String: false,
        kSecUseAuthenticationUI as String: request.interactive ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail]
    switch request.action {
    case "read":
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return Reply(status: status, key: (item as? Data).flatMap { String(data: $0, encoding: .utf8) })
    case "save":
        guard let key = request.key, (20...4096).contains(key.count), !key.contains(where: { $0.isWhitespace }) else { return Reply(status: errSecParam, key: nil) }
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = request.testID == nil ? "Recordi — saved OpenAI key" : "Recordi credential test"
            // The default ACL trusts only this signed helper. Never allow all apps.
            status = SecItemAdd(query as CFDictionary, nil)
        }
        return Reply(status: status, key: nil)
    case "delete":
        return Reply(status: SecItemDelete(query as CFDictionary), key: nil)
    default: return Reply(status: errSecParam, key: nil)
    }
}
do {
    let reply = try perform()
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(reply))
} catch {
    // Never echo requests, credentials or Security framework objects to logs.
    try? FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(Reply(status: errSecAuthFailed, key: nil)))
    exit(1)
}

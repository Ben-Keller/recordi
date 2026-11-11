import Foundation
import Security
import RecordiCore

enum LibraryKeychain {
    private static let lock = NSLock()
    private static var cached: String?
    private static var legacyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.recordi.library.openai",
         kSecAttrAccount as String: "openai-api-key", kSecAttrSynchronizable as String: false]
    }
    private struct Request: Encodable { let action: String; let key: String?; let interactive: Bool; let testID: String? }
    private struct Reply: Decodable { let status: Int32; let key: String? }
    /// Background summaries must never display authentication UI.
    static func read() throws -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let reply = try helper("read")
        if reply.status == errSecSuccess { cached = try valid(reply.key); return cached }
        guard reply.status == errSecItemNotFound else { throw error(reply.status) }
        // Migrate transparently only if this build already has access. Otherwise
        // Settings offers an explicit, asynchronous one-time authorization.
        guard let legacy = try readLegacy(interactive: false) else { return nil }
        try saveHelper(legacy, interactive: false)
        cached = legacy
        return legacy
    }
    static func authorizeSavedKey() throws {
        lock.lock(); defer { lock.unlock() }
        let reply = try helper("read", interactive: true)
        if reply.status == errSecSuccess { cached = try valid(reply.key); return }
        guard reply.status == errSecItemNotFound else { throw error(reply.status) }
        guard let legacy = try readLegacy(interactive: true) else { throw RecordiError("Paste your OpenAI API key in Settings, then save it.") }
        try saveHelper(legacy, interactive: true)
        cached = legacy
        // Keep the old item as a rollback copy; future reads only use the helper.
    }
    static func save(_ key: String) throws {
        let value = try valid(key.trimmingCharacters(in: .whitespacesAndNewlines))
        lock.lock(); defer { lock.unlock() }
        try saveHelper(value, interactive: true); cached = value
    }
    static func delete() throws {
        lock.lock(); defer { lock.unlock() }
        let reply = try helper("delete", interactive: true)
        guard reply.status == errSecSuccess || reply.status == errSecItemNotFound else { throw error(reply.status) }
        var query = legacyQuery; query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIAllow
        let status = SecItemDelete(query as CFDictionary)
        cached = nil
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }
    private static func valid(_ value: String?) throws -> String {
        guard let value, (20...4096).contains(value.count), !value.contains(where: { $0.isWhitespace }) else { throw RecordiError("Enter a valid OpenAI API key without spaces.") }
        return value
    }
    private static func readLegacy(interactive: Bool) throws -> String? {
        var query = legacyQuery
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = interactive ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw error(status) }
        return try valid((item as? Data).flatMap { String(data: $0, encoding: .utf8) })
    }
    private static func saveHelper(_ value: String, interactive: Bool) throws {
        let result = try helper("save", key: value, interactive: interactive)
        guard result.status == errSecSuccess else { throw error(result.status) }
        let check = try helper("read")
        guard check.status == errSecSuccess, check.key == value else { throw RecordiError("The saved key could not be verified. Your previous key has been kept.") }
    }
    private static func helper(_ action: String, key: String? = nil, interactive: Bool = false, testID: String? = nil) throws -> Reply {
        guard let executable = Bundle.main.executableURL else { throw RecordiError("Cannot locate Recordi.") }
        let url = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/recordi-credentials")
        try CredentialIdentity.validateHelper(url)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = url
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        defer { try? input.fileHandleForWriting.close(); try? output.fileHandleForReading.close() }
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(Request(action: action, key: key, interactive: interactive, testID: testID)))
        try input.fileHandleForWriting.close()
        guard done.wait(timeout: .now() + (interactive ? 120 : 10)) == .success else {
            process.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw RecordiError("Saved-key access timed out. Open Settings → Authorize Saved Key to try again.")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0, data.count <= 8192,
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw RecordiError("Recordi’s saved-key component could not complete the request.") }
        return reply
    }
    struct AuthorizationRequired: LocalizedError {
        var errorDescription: String? { "Your API key is saved, but macOS needs one-time approval. Open Settings → Authorize Saved Key. Background summaries will not ask for your password." }
    }
    private static func error(_ status: OSStatus) -> Error {
        if [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains(status) {
            return AuthorizationRequired()
        }
        return RecordiError("Recordi could not access its saved API key (Keychain error \(status)).")
    }
    /// Uses only a disposable fixture, never the user's OpenAI item or its value.
    static func smoke(action: String, id: String) throws {
        guard UUID(uuidString: id) != nil else { throw RecordiError("Invalid credential test ID.") }
        let value = "recordi-offline-credential-fixture-" + id
        if action == "save" {
            let result = try helper("save", key: value, testID: id)
            guard result.status == errSecSuccess else { throw error(result.status) }
        } else if action != "read" { throw RecordiError("Invalid credential test action.") }
        for _ in 0..<3 {
            let result = try helper("read", testID: id)
            guard result.status == errSecSuccess, result.key == value else { throw error(result.status) }
        }
        if action == "read" {
            let result = try helper("delete", testID: id)
            guard result.status == errSecSuccess else { throw error(result.status) }
        }
    }
}

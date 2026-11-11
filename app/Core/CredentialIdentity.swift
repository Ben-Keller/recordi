import Foundation
import Security
import CryptoKit

/// Both sides of the private credential pipe must be signed by Recordi's certificate.
public enum CredentialIdentity {
    public static func requirement(identifier: String) throws -> SecRequirement {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certs = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else { throw failure() }
        let fingerprint = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        var requirement: SecRequirement?
        let text = "identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { throw failure() }
        return requirement
    }
    public static func validateHelper(_ url: URL) throws {
        var code: SecStaticCode?
        let requirement = try requirement(identifier: "local.recordi.credentials")
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else { throw failure() }
    }
    public static func validateParent() throws {
        let parent = getppid()
        guard parent > 1 else { throw failure() }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: parent] as CFDictionary
        let requirement = try requirement(identifier: "local.recordi.app")
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess, getppid() == parent else { throw failure() }
    }
    private static func failure() -> NSError {
        NSError(domain: "RecordiCredentials", code: 1, userInfo: [NSLocalizedDescriptionKey: "The Recordi credential component could not verify the app’s signature."])
    }
}

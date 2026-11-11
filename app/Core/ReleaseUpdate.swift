import Foundation

public struct ReleaseUpdate: Decodable {
    public let version: String
    public let build: Int
    public let sha256: String
    public static let releasesURL = URL(string: "https://github.com/Ben-Keller/recordi/releases/latest")!
    public static let manifestURL = URL(string: "https://github.com/Ben-Keller/recordi/releases/latest/download/Recordi-update.json")!
    public var downloadURL: URL {
        URL(string: "https://github.com/Ben-Keller/recordi/releases/download/v\(version)/Recordi-Apple-Silicon.zip")!
    }
    public func isNewer(than installedBuild: Int) -> Bool { build > installedBuild }
    public static func parse(_ data: Data) throws -> ReleaseUpdate {
        let release = try JSONDecoder().decode(ReleaseUpdate.self, from: data)
        guard release.build > 0,
              release.version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              release.sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw RecordiError("The update information is incomplete. Open GitHub Releases to download the latest installer.")
        }
        return release
    }
    public static func latest() async throws -> ReleaseUpdate {
        var request = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 16_384 else {
            throw RecordiError("Could not read the latest release. Open GitHub Releases to download the installer, or try again later.")
        }
        return try parse(data)
    }
}

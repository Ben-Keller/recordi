import Foundation
import RecordiCore

extension CoreTests {
    func testReleaseUpdates() throws {
        let hash = String(repeating: "a", count: 64)
        let json = "{\"version\":\"0.4.1\",\"build\":34,\"sha256\":\"\(hash)\"}"
        let release = try ReleaseUpdate.parse(Data(json.utf8))
        checkTrue(release.isNewer(than: 25))
        checkTrue(release.isNewer(than: 33)) // Same public version, newer build.
        checkFalse(release.isNewer(than: 34))
        checkFalse(release.isNewer(than: 35)) // Never suggest a downgrade.
        checkEqual(release.downloadURL.absoluteString, "https://github.com/Ben-Keller/recordi/releases/download/v0.4.1/Recordi-Apple-Silicon.zip")
        checkThrows(try ReleaseUpdate.parse(Data(json.replacingOccurrences(of: "0.4.1", with: "../other").utf8)))
        checkThrows(try ReleaseUpdate.parse(Data(json.replacingOccurrences(of: "34", with: "0").utf8)))
        checkThrows(try ReleaseUpdate.parse(Data("{}".utf8)))
        checkThrows(try ReleaseUpdate.parse(Data(json.replacingOccurrences(of: hash, with: "invalid").utf8)))
    }
}

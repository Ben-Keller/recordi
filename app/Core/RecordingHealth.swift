import Foundation
import CoreAudio

/// Verifies bytes are arriving and can be decoded, independently of the session's running flag.
public struct RecordingHealth {
    private var began: Date?
    private var lastGrowth: Date?
    private var lastReadable: Date?
    private var path: String?
    private var size: Int64?
    public init() {}
    public mutating func reset() { self = RecordingHealth() }
    public mutating func observe(path: String?, size: Int64?, readable: Bool, now: Date = Date()) -> String? {
        if began == nil { began = now }
        if let path, let size, size > 0 {
            if self.path != path || self.size.map({ size > $0 }) == true {
                lastGrowth = now
            }
            self.path = path; self.size = size
            if readable { lastReadable = now }
        }
        guard now.timeIntervalSince(began!) >= 30 else { return nil }
        if now.timeIntervalSince(lastGrowth ?? began!) >= 30 {
            return "No recording file is growing. Check Audio Hijack’s Recorder block and save folder."
        }
        if now.timeIntervalSince(lastReadable ?? began!) >= 30 {
            return "Audio is being saved, but Recordi cannot read it. Check Audio Hijack’s Recorder block."
        }
        return nil
    }
}

public enum RecordingChecks {
    public static func checkStorage(_ paths: Paths) throws {
        let attributes = try fm.attributesOfFileSystem(forPath: paths.audio.path)
        if let available = attributes[.systemFreeSize] as? NSNumber, available.int64Value < 500 * 1024 * 1024 {
            throw RecordiError("Less than 500 MB of disk space remains. Free some space before recording.")
        }
        let probe = paths.audio.appendingPathComponent(".recordi-write-check-" + UUID().uuidString)
        defer { try? fm.removeItem(at: probe) }
        try Data("Recordi".utf8).write(to: probe, options: .atomic)
    }
    /// Read-only audit of the saved session. Never rewrite live Audio Hijack preferences.
    public static func sessionWarning(_ paths: Paths) -> String? {
        let url = paths.home.appendingPathComponent("Library/Application Support/Audio Hijack 4/Sessions.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let sessions = plist["modelItems"] as? [[String: Any]],
              let session = sessions.first(where: { $0["sessionName"] as? String == "Meeting Recorder" }),
              let graph = session["sessionData"] as? [String: Any],
              let blocks = graph["geBlocks"] as? [[String: Any]] else { return nil }
        let enabled = blocks.filter { $0["geBlockEnabled"] as? Bool == true }
        let recorders = enabled.filter { $0["geObjectInfo"] as? String == "AudioRecorderBlock" }
        guard recorders.count == 1 else { return "Meeting Recorder should have exactly one enabled Recorder block." }
        let recorderID = recorders[0]["geNodeUuid"] as? String
        func reachesRecorder(_ block: [String: Any], visited: Set<String> = []) -> Bool {
            guard let id = block["geNodeUuid"] as? String, !visited.contains(id) else { return false }
            if id == recorderID { return true }
            let outputs = block["geBlockOutputUUIDs"] as? [String] ?? []
            return enabled.filter { outputs.contains($0["geNodeUuid"] as? String ?? "") }
                .contains { reachesRecorder($0, visited: visited.union([id])) }
        }
        for (type, label) in [("AudioDeviceInputBlock", "Microphone"), ("SystemAudioBlock", "System audio")] {
            if !enabled.contains(where: { $0["geObjectInfo"] as? String == type && reachesRecorder($0) }) {
                return "\(label) has no enabled route to the Recorder block. Check Meeting Recorder’s connections."
            }
        }
        if let props = recorders[0]["geNodeProperties"] as? [String: Any], let folder = props["folderPathWithTilde"] as? String {
            let expanded = folder.hasPrefix("~/") ? paths.home.appendingPathComponent(String(folder.dropFirst(2))) : URL(fileURLWithPath: folder)
            if expanded.standardizedFileURL.resolvingSymlinksInPath() != paths.audio.standardizedFileURL.resolvingSymlinksInPath() {
                return "Audio Hijack’s save folder differs from Recordi’s recordings folder. Check the Recorder block."
            }
        }
        guard let devices = availableDeviceUIDs() else { return nil }
        for block in enabled {
            guard let props = block["geNodeProperties"] as? [String: Any], let device = props["deviceArchive"] as? [String: Any],
                  // Only audit explicit Bluetooth selections; default-device archives vary by version.
                  device["isVirtual"] as? Bool == false,
                  device["transportType"] as? UInt32 == kAudioDeviceTransportTypeBluetooth,
                  let uid = device["deviceUID"] as? String, !devices.contains(uid) else { continue }
            let name = device["deviceName"] as? String ?? "Bluetooth audio device"
            return "\(name) is unavailable. Check the selected input/output in Audio Hijack."
        }
        return nil
    }
    private static func availableDeviceUIDs() -> Set<String>? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard !devices.isEmpty else { return nil }
        let status = devices.withUnsafeMutableBytes { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, $0.baseAddress!) }
        guard status == noErr else { return nil }
        var result = Set<String>()
        for device in devices {
            var uid: Unmanaged<CFString>?
            var length = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var key = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(device, &key, 0, nil, &length, &uid) == noErr, let uid { result.insert(uid.takeRetainedValue() as String) }
        }
        return result
    }
}

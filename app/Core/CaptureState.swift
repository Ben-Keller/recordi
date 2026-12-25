public enum CaptureAction { case start, stop, status }

public struct SessionReply: Codable {
    public var id: String
    public var running: Bool?
    public var runTime: Double?
    public var error: String?
    public init(id: String, running: Bool? = nil, runTime: Double? = nil, error: String? = nil) {
        self.id = id; self.running = running; self.runTime = runTime; self.error = error
    }
}
public struct CaptureState {
    public private(set) var running: Bool?
    public private(set) var busy = false
    public private(set) var error: String?
    public init() {}
    public mutating func begin(_ action: CaptureAction) -> Bool {
        guard !busy else { return false }
        if action != .status {
            guard let running, (action == .start && !running) || (action == .stop && running) else { return false }
        }
        busy = true; return true
    }
    /// Capture has stopped, but finalization still owns the recording controls.
    public mutating func beginFinishing() { running = false; busy = true; error = nil }
    public mutating func accept(_ reply: SessionReply) { busy = false; error = reply.error; running = reply.error == nil ? reply.running : nil }
    public mutating func fail(_ message: String) { busy = false; running = nil; error = message }
}

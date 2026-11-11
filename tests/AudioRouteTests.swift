import AVFoundation
import RecordiCore

extension CoreTests {
    func testAudioRouteSettling() throws {
        func route(_ id: UInt32, _ rate: Double, _ channels: UInt32) -> AudioDeviceRoute {
            AudioDeviceRoute(device: id, sampleRate: rate, formats: [AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!])
        }
        let mic = route(1, 16000, 1), music = route(2, 44100, 2), call = route(2, 16000, 1)
        checkFalse(music == call) // Same Bluetooth ID, new call-mode rate and channels.
        checkFalse(call == route(3, 16000, 1))
        checkFalse(route(2, 48000, 2) == route(2, 48000, 1))
        checkTrue(mic == route(1, 16000, 1))
        var gate = AudioRouteSettler()
        checkFalse(gate.observe([mic, music], at: 0))
        checkFalse(gate.observe([mic, music], at: 0.3))
        checkFalse(gate.observe([mic, call], at: 0.5))
        checkFalse(gate.observe([mic, call], at: 0.7))
        checkTrue(gate.observe([mic, call], at: 0.95))
        var stable = AudioRouteSettler()
        checkFalse(stable.observe([mic, call], at: 1))
        checkTrue(stable.observe([mic, call], at: 1.7))
        var churn = AudioRouteSettler()
        for i in 0..<30 { checkFalse(churn.observe([mic, i % 2 == 0 ? music : call], at: Double(i)*0.1)) }
    }
}

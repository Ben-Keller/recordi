import Foundation

public struct WhisperOutput: Decodable {
    public struct Segment: Decodable {
        public struct Offsets: Decodable { public let from: Int; public let to: Int }
        public let offsets: Offsets
        public let text: String
    }
    public let transcription: [Segment]
    // Conservative quality warning, not deduplication: repetition can replace real speech.
    public func repetitionWarning() -> String? {
        var words: [String] = []
        var times: [(Int, Int)] = []
        for segment in transcription {
            let tokens = segment.text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            words.append(contentsOf: tokens)
            times.append(contentsOf: tokens.map { _ in (segment.offsets.from, segment.offsets.to) })
        }
        for start in words.indices {
            for length in 1...16 {
                let repeats = length == 1 ? 20 : (length < 4 ? 12 : 8)
                let end = start + length * repeats
                guard end <= words.count else { continue }
                // Short phrases spread across a long discussion are not a repetition loop.
                guard times[end - 1].1 - times[start].0 <= 120_000 else { continue }
                if (start + length..<end).allSatisfy({ words[$0] == words[start + ($0 - start) % length] }) {
                    func stamp(_ ms: Int) -> String { String(format: "%02d:%02d", ms / 60_000, (ms / 1000) % 60) }
                    return "Possible repetition loop at \(stamp(times[start].0))–\(stamp(times[end - 1].1)). Transcript needs review; audio is unchanged."
                }
            }
        }
        return nil
    }
    public func validate() throws {
        var last = -1
        for s in transcription {
            guard s.offsets.from >= last, s.offsets.to >= s.offsets.from else { throw RecordiError("Invalid transcript timestamps.") }
            last = s.offsets.from
        }
    }
}

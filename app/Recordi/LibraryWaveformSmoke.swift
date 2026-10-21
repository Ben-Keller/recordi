import AppKit
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryWaveformControlSmoke() throws {
        func require(_ value: Bool, _ message: String) throws {
            if !value { throw RecordiError(message) }
        }
        let waveform = LibraryWaveformSlider(frame: NSRect(x: 0, y: 0, width: 300, height: 48))
        waveform.maxValue = 120
        waveform.isEnabled = true
        waveform.peaks = [0, 0.2, 0.6, 1, 0.4, 0, 0, 0.2]
        var changes: [Double] = []
        waveform.onSeek = { changes.append($0) }

        waveform.seek(atX: waveform.waveformBounds.midX)
        try require(abs(waveform.doubleValue - 60) < 0.001 && changes.last == 60,
                    "Clicking the waveform midpoint did not seek to the recording midpoint.")
        waveform.seek(atX: -500)
        try require(waveform.doubleValue == 0, "Waveform seeking before the start was not clamped.")
        waveform.seek(atX: 500)
        try require(waveform.doubleValue == 120, "Waveform seeking after the end was not clamped.")
        try require(waveform.accessibilityPerformDecrement() && waveform.doubleValue == 115,
                    "VoiceOver could not move backward through the waveform.")
        try require(waveform.accessibilityPerformIncrement() && waveform.doubleValue == 120,
                    "VoiceOver could not move forward through the waveform.")
        waveform.setAccessibilityValue(NSNumber(value: 40))
        try require(changes.last == 40, "A VoiceOver waveform value change did not reach playback.")
        try require(waveform.accessibilityRole() == .slider && waveform.isAccessibilityElement(),
                    "The waveform is not exposed as a native accessible slider.")
        try require(waveform.accessibilityChildren()?.isEmpty == true &&
                    (waveform.accessibilityValue() as? Double) == 40,
                    "The waveform exposes a duplicate slider cell or an incorrect accessible value.")
        guard let left = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "\u{F702}",
                                         charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123) else {
            throw RecordiError("Could not create waveform keyboard fixture.")
        }
        waveform.keyDown(with: left)
        try require(waveform.doubleValue == 35 && changes.last == 35,
                    "Left-arrow waveform navigation did not seek five seconds.")
        waveform.isEnabled = false
        let previousCount = changes.count
        waveform.seek(atX: 0)
        waveform.keyDown(with: left)
        try require(!waveform.accessibilityPerformIncrement() && changes.count == previousCount,
                    "A disabled waveform still changed playback.")

        let silence = LibraryWaveformSlider.displayPeaks(Array(repeating: 0, count: 32), count: 10)
        try require(silence.count == 10 && silence.allSatisfy { $0 == 0 },
                    "The waveform invents activity for silent audio.")
        let pooled = LibraryWaveformSlider.displayPeaks([0, 0, 0, 1, 0, 0, 0, 0], count: 2)
        try require(pooled == [1, 0], "Narrow waveform rendering lost a brief sound.")
        let quiet = LibraryWaveformSlider.displayPeaks([0.00001], count: 1)
        try require(quiet[0] < 0.02, "Near-silence was amplified into a full-height waveform.")

        // Draw through the real AppKit path; this catches a missing/blank control
        // independently of the library's light and dark window snapshots.
        waveform.isEnabled = true
        waveform.waveformColor = .red
        waveform.doubleValue = 60
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 48,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw RecordiError("Could not create the waveform drawing fixture.")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(waveform.bounds)
        waveform.draw(waveform.bounds)
        NSGraphicsContext.restoreGraphicsState()
        var coloredPixels = 0
        for y in 0..<48 {
            for x in 0..<300 {
                if let color = bitmap.colorAt(x: x, y: y),
                   color.redComponent > 0.8, color.alphaComponent > 0.1 { coloredPixels += 1 }
            }
        }
        try require(coloredPixels > 1000, "The audio waveform did not render its bars.")
    }
}

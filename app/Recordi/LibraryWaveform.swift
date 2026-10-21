import AppKit
import SwiftUI

/// A native slider keeps keyboard and VoiceOver navigation available while the
/// recording's actual samples replace the usual slider track.
struct LibraryWaveform: NSViewRepresentable {
    let peaks: [Float]
    @Binding var current: Double
    let duration: Double
    let color: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> LibraryWaveformSlider {
        LibraryWaveformSlider(frame: .zero)
    }

    func updateNSView(_ view: LibraryWaveformSlider, context: Context) {
        view.peaks = peaks
        view.waveformColor = NSColor(color)
        view.minValue = 0
        view.maxValue = duration.isFinite ? max(duration, 0) : 0
        view.doubleValue = current.isFinite ? min(max(current, 0), view.maxValue) : 0
        view.isEnabled = isEnabled && view.maxValue > 0
        view.onSeek = { current = $0 }
        view.updateAccessibilityTime()
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }

    static func dismantleNSView(_ view: LibraryWaveformSlider, coordinator: ()) {
        view.onSeek = nil
        view.discardCursorRects()
    }
}

final class LibraryWaveformSlider: NSSlider {
    var peaks: [Float] = []
    var waveformColor: NSColor = .controlAccentColor
    var onSeek: ((Double) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        minValue = 0
        maxValue = 0
        isContinuous = true
        focusRingType = .exterior
        // NSSlider normally exposes its cell to accessibility. Our custom
        // drawing and seeking belong to this view, so expose one slider here
        // and hide the stock cell to keep VoiceOver actions on the same path.
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityChildren([])
        setAccessibilityLabel("Recording waveform")
        setAccessibilityHelp("Seek through the recording. Left and right arrows move five seconds.")
        toolTip = "Click or drag to seek · ← / → 5 seconds"
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 48) }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 5, yRadius: 5).fill()
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        needsDisplay = true
        return accepted
    }

    /// Keep a little room for the playhead at either edge.
    var waveformBounds: NSRect { bounds.insetBy(dx: 3, dy: 5) }

    /// Max pooling preserves short sounds when the control is narrower than its
    /// source sample array, including opposed stereo channels already pooled by
    /// the decoder. The floor avoids magnifying near-silence into full-height bars.
    static func displayPeaks(_ peaks: [Float], count: Int) -> [CGFloat] {
        guard count > 0, !peaks.isEmpty else { return [] }
        let maximum = max(peaks.filter(\.isFinite).max() ?? 0, 0.05)
        return (0..<count).map { index in
            let start = min(index * peaks.count / count, peaks.count - 1)
            let end = min(max((index + 1) * peaks.count / count, start + 1), peaks.count)
            var peak: Float = 0
            for sample in peaks[start..<end] where sample.isFinite {
                peak = max(peak, max(sample, 0))
            }
            return CGFloat(sqrt(min(peak / maximum, 1)))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = waveformBounds
        guard rect.width > 0, rect.height > 0 else { return }
        let alpha: CGFloat = isEnabled ? 1 : 0.45
        let count = max(1, Int(rect.width / 4))
        let samples = Self.displayPeaks(peaks, count: count)
        let path = NSBezierPath()
        let pitch = rect.width / CGFloat(max(count, 1))
        for (index, amplitude) in samples.enumerated() {
            let height = max(1.5, amplitude * rect.height)
            let bar = NSRect(x: rect.minX + CGFloat(index) * pitch,
                             y: rect.midY - height / 2,
                             width: max(1, pitch - 1.6), height: height)
            path.appendRoundedRect(bar, xRadius: 1.1, yRadius: 1.1)
        }
        waveformColor.withAlphaComponent(0.30 * alpha).setFill()
        path.fill()

        let progress = maxValue > 0 ? min(max(doubleValue / maxValue, 0), 1) : 0
        let playheadX = rect.minX + rect.width * progress
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: rect.width * progress, height: rect.height)).addClip()
        waveformColor.withAlphaComponent(alpha).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        if isEnabled {
            waveformColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: playheadX - 0.75, y: rect.minY - 2,
                                            width: 1.5, height: rect.height + 4),
                         xRadius: 0.75, yRadius: 0.75).fill()
        }
    }

    func seek(atX x: CGFloat) {
        guard waveformBounds.width > 0 else { return }
        setPosition(Double((x - waveformBounds.minX) / waveformBounds.width) * maxValue)
    }

    func setPosition(_ value: Double) {
        guard isEnabled, value.isFinite else { return }
        doubleValue = min(max(value, minValue), maxValue)
        updateAccessibilityTime()
        needsDisplay = true
        onSeek?(doubleValue)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        seek(atX: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseDragged(with event: NSEvent) {
        seek(atX: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseUp(with event: NSEvent) {
        seek(atX: convert(event.locationInWindow, from: nil).x)
    }
    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        let step = event.modifierFlags.contains(.option) ? 30.0 : 5.0
        switch event.keyCode {
        case 123, 125: setPosition(doubleValue - step)
        case 124, 126: setPosition(doubleValue + step)
        case 115: setPosition(minValue)
        case 119: setPosition(maxValue)
        default: super.keyDown(with: event)
        }
    }
    override func resetCursorRects() {
        // NSSlider's default track cursor is replaced only inside this control.
        if isEnabled { addCursorRect(visibleRect, cursor: .pointingHand) }
    }
    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        setPosition(doubleValue + 5)
        return true
    }
    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        setPosition(doubleValue - 5)
        return true
    }
    override func accessibilityValue() -> Any? { doubleValue }
    override func accessibilityMinValue() -> Any? { minValue }
    override func accessibilityMaxValue() -> Any? { maxValue }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        if let number = accessibilityValue as? NSNumber { setPosition(number.doubleValue) }
    }
    func updateAccessibilityTime() {
        func time(_ value: Double) -> String {
            let seconds = Int(max(0, value))
            if seconds >= 3600 {
                return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
            }
            return String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
        setAccessibilityValueDescription("\(time(doubleValue)) of \(time(maxValue))")
    }
}

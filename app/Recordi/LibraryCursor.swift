import AppKit
import SwiftUI

extension View {
    /// Apply before `.disabled(...)` so the cursor receives the control's enabled state.
    func libraryCursor(_ cursor: NSCursor = .pointingHand) -> some View {
        background(LibraryCursorRegion(cursor: cursor))
    }
}

private struct LibraryCursorRegion: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let cursor: NSCursor

    func makeNSView(context: Context) -> LibraryCursorView {
        LibraryCursorView(frame: .zero)
    }
    func updateNSView(_ view: LibraryCursorView, context: Context) {
        view.cursor = isEnabled ? cursor : nil
    }
    static func dismantleNSView(_ view: LibraryCursorView, coordinator: ()) {
        view.cursor = nil
        view.discardCursorRects()
    }
}

/// Native cursor rectangles follow clipping, scrolling and window ownership. There is
/// no process-wide cursor stack to leave unbalanced when a SwiftUI view disappears.
final class LibraryCursorView: NSView {
    var cursor: NSCursor? {
        didSet {
            if oldValue !== cursor { window?.invalidateCursorRects(for: self) }
        }
    }
    private(set) var registeredCursorRect = NSRect.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // This background supplies cursor metadata only; the actual SwiftUI control or
    // text view must continue receiving clicks, drags, scrolling and text selection.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        registeredCursorRect = .zero
        let rect = bounds.intersection(visibleRect)
        guard let cursor, window != nil, !isHiddenOrHasHiddenAncestor, !rect.isEmpty else { return }
        addCursorRect(rect, cursor: cursor)
        registeredCursorRect = rect
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registeredCursorRect = .zero
        window?.invalidateCursorRects(for: self)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit calls this as clipping changes. Invalidating only when needed avoids
        // repeatedly rebuilding unchanged cursor rectangles during SwiftUI layout.
        let rect = cursor == nil || isHiddenOrHasHiddenAncestor ? .zero : bounds.intersection(visibleRect)
        if rect != registeredCursorRect { window?.invalidateCursorRects(for: self) }
    }
}

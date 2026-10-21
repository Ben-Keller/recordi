import AppKit
import SwiftUI
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryCursorSmoke(window: NSWindow) async throws {
        func require(_ value: Bool, _ message: String) throws {
            if !value { throw RecordiError(message) }
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func regions(_ window: NSWindow) -> [LibraryCursorView] {
            window.contentView.map { descendants($0).compactMap { $0 as? LibraryCursorView } } ?? []
        }
        func settle(_ window: NSWindow) async throws {
            try await Task.sleep(nanoseconds: 60_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
            window.resetCursorRects()
        }

        // Exercise the actual library hierarchy, not just an unattached cursor helper.
        try await settle(window)
        let libraryRegions = regions(window).filter {
            $0.cursor != nil && !$0.bounds.intersection($0.visibleRect).isEmpty && !$0.isHiddenOrHasHiddenAncestor
        }
        try require(!libraryRegions.isEmpty, "The library has no visible interactive cursor regions.")
        for region in libraryRegions {
            try require(!region.registeredCursorRect.isEmpty, "A visible library control did not register its cursor.")
            try require(region.registeredCursorRect == region.bounds.intersection(region.visibleRect),
                        "A library cursor extends outside its visible control.")
            try require(region.hitTest(NSPoint(x: region.bounds.midX, y: region.bounds.midY)) == nil,
                        "A cursor background intercepts control input.")
        }

        // SwiftUI must propagate .disabled to the background without covering native fields.
        let state = LibraryCursorFixtureState()
        let fixture = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 240),
                               styleMask: [.titled], backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        fixture.contentView = NSHostingView(rootView: LibraryCursorFixture(state: state))
        fixture.orderFront(nil)
        defer { fixture.orderOut(nil); fixture.close() }
        try await settle(fixture)
        let originalRegions = regions(fixture)
        try require(originalRegions.count == 3, "The cursor fixture did not create all button regions.")
        try require(originalRegions.filter { $0.cursor != nil }.count == 2,
                    "A disabled SwiftUI button advertises an interactive cursor.")
        try require(originalRegions.filter { $0.cursor == nil }.allSatisfy { $0.registeredCursorRect.isEmpty },
                    "A disabled button retained a registered cursor.")
        guard let content = fixture.contentView,
              let field = descendants(content).compactMap({ $0 as? NSTextField }).first(where: \.isEditable) else {
            throw RecordiError("The native text-field cursor fixture is missing.")
        }
        let fieldCenter = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: content)
        try require(!originalRegions.contains {
            $0.convert($0.registeredCursorRect, to: content).contains(fieldCenter) && !$0.registeredCursorRect.isEmpty
        }, "A button cursor covers the editable text field.")
        try require(!(content.hitTest(fieldCenter) is LibraryCursorView),
                    "A cursor background intercepts native text-field input.")

        state.enabled = false
        try await settle(fixture)
        try require(regions(fixture).filter { $0.cursor != nil }.count == 1,
                    "Disabling an existing button did not remove its interactive cursor.")
        state.showOptional = false
        try await settle(fixture)
        let remaining = regions(fixture)
        try require(remaining.count == 2 && remaining.allSatisfy { $0.registeredCursorRect.isEmpty },
                    "Removing a hovered-style control left cursor regions behind.")
        let removed = originalRegions.filter { old in !remaining.contains { $0 === old } }
        try require(removed.count == 1 && removed.allSatisfy { $0.window == nil && $0.registeredCursorRect.isEmpty },
                    "A removed cursor view retained window registration.")

        // A native scroll container exercises real clipping and AppKit reset lifecycle.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        let document = LibraryCursorFixtureDocument(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        let clipped = LibraryCursorView(frame: NSRect(x: 12, y: 30, width: 120, height: 100))
        clipped.cursor = .pointingHand
        document.addSubview(clipped)
        scroll.documentView = document
        fixture.setContentSize(NSSize(width: 240, height: 80))
        fixture.contentView = scroll
        scroll.contentView.scroll(to: .zero)
        try await settle(fixture)
        try require(!clipped.registeredCursorRect.isEmpty && clipped.registeredCursorRect.height < clipped.bounds.height,
                    "A partly clipped control registered its offscreen cursor area.")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(fixture)
        try require(clipped.registeredCursorRect.isEmpty, "An offscreen control retained its cursor region.")
        clipped.removeFromSuperview()
        try require(clipped.window == nil && clipped.registeredCursorRect.isEmpty,
                    "Detached cursor registration was not cleared.")
    }
}

private final class LibraryCursorFixtureState: ObservableObject {
    @Published var enabled = true
    @Published var showOptional = true
    @Published var text = ""
}

private struct LibraryCursorFixture: View {
    @ObservedObject var state: LibraryCursorFixtureState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("Enabled") {}.frame(width: 160, height: 28).libraryCursor().disabled(!state.enabled)
            Button("Disabled") {}.frame(width: 160, height: 28).libraryCursor().disabled(true)
            TextField("Editable text", text: $state.text).textFieldStyle(.roundedBorder).frame(width: 190)
            if state.showOptional {
                Button("Removable") {}.frame(width: 160, height: 28).libraryCursor()
            }
        }.padding(16).frame(width: 240, height: 240, alignment: .topLeading)
    }
}

private final class LibraryCursorFixtureDocument: NSView {
    override var isFlipped: Bool { true }
}

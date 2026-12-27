import AppKit

/// The search island and the Click Text overlay.
///
/// Non-activating: it takes the keyboard while the app you were in stays the
/// active one. Opening it does not depend on macOS agreeing to activate
/// OpenCast, and closing it has no focus to hand back.
final class IslandPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 200),
            // Must be set here: AppKit ignores `.nonactivatingPanel` added after init.
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        // Hair of alpha — fully clear backing can drop SwiftUI fills on Tahoe.
        backgroundColor = NSColor.black.withAlphaComponent(OverlayPanelPolicy.backingAlpha)
        hasShadow = true
        level = NSWindow.Level(rawValue: 25)
        sharingType = OverlayPanelPolicy.excludeFromScreenCapture ? .none : .readOnly
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        acceptsMouseMovedEvents = true
    }

    /// The match overlay must not take the key window from the search island.
    var refusesKey = false

    override var canBecomeKey: Bool { !refusesKey }
    override var canBecomeMain: Bool { false }
}

extension NSPanel {
    /// Bring a non-activating panel up with the keyboard, leaving the front app active.
    func presentWithoutActivating() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        orderFrontRegardless()
        makeKey()
    }
}

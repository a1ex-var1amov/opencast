import AppKit

/// On macOS 27.2.1, an app whose first window on screen is a borderless, non-activating panel
/// (our launcher) can end up with no other window shown: AppKit reports Settings as visible
/// and the window server leaves it out. Ordering an ordinary window in first avoids that, so
/// launch shows this empty, fully transparent one until the launcher is up.
enum FirstWindow {
    private static var window: NSWindow?

    /// Main thread, before any other window is ordered in.
    static func show() {
        let first = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        first.isReleasedWhenClosed = false
        first.alphaValue = 0
        first.ignoresMouseEvents = true
        first.isExcludedFromWindowsMenu = true
        first.setAccessibilityElement(false)
        first.orderFrontRegardless()
        window = first
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            window?.close()
            window = nil
        }
    }
}

import AppKit

/// A launch that opens the launcher and a small window, prints whether the small window
/// reached the screen, and quits. ./probe-launch.command starts it many times with
/// OPENCAST_WINDOW_TRIAL=omit:<parts>, leaving parts of the launch out, to find the one that
/// makes macOS 27.2.1 keep OpenCast's windows off screen in some launches.
@MainActor
enum LaunchTrial {
    nonisolated static let mode = ProcessInfo.processInfo.environment["OPENCAST_WINDOW_TRIAL"]
    nonisolated private static let left: Set<String> = {
        guard let mode, mode.hasPrefix("omit:") else { return [] }
        return Set(mode.dropFirst("omit:".count).split(separator: ",").map(String.init))
    }()

    /// Always false in a normal launch.
    nonisolated static func omits(_ part: String) -> Bool { left.contains(part) }

    static func start() {
        // Never leave a half-started copy behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            say("gave-up")
            exit(1)
        }
        IslandPanel.plainEditor = !omits("fixtext")
        Model.shared.install()
        if omits("content") { NSApp.windows.filter { $0 is IslandPanel }.forEach { $0.contentView = NSView() } }
        if !omits("menubar") { OpenCastStatusBar.shared.install() }
        if !omits("clipboard") { ClipboardHistory.shared.install() }
        // Off the main thread, as at a normal launch: hotkeys register back on it.
        DispatchQueue.global(qos: .userInitiated).async {
            opencast_start(opencastCallback)
            DispatchQueue.main.async { launched() }
        }
    }

    private static func launched() {
        if !omits("settings") { Model.shared.refreshSettings() }
        Model.shared.ready = true
        if !omits("launcher") { Model.shared.show() }
        if !omits("search") { Model.shared.search() }
        if !omits("icons") { Model.shared.prefetchAppIcons() }
        // Late enough for the clipboard history, which starts a second after launch.
        after(2.8) {
            let small = NSWindow(
                contentRect: NSRect(x: 200, y: 200, width: 320, height: 120),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            small.isReleasedWhenClosed = false
            small.title = "OpenCast window check"
            small.orderFrontRegardless()
            after(0.4) {
                say(WindowTrial.onScreen(small) ? "shown" : "hidden")
                NSApp.terminate(nil)
            }
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    nonisolated private static func say(_ result: String) {
        print("\(result) \(ProcessInfo.processInfo.processIdentifier)")
        fflush(stdout)
    }
}

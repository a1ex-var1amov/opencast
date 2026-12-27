import AppKit

/// The same windows as `WindowTrial` opens inside OpenCast, from a program that is not OpenCast.
/// With `panel-first`, a launcher panel comes up before them, as in OpenCast.
@main
enum WindowTrialProgram {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panelFirst = CommandLine.arguments.contains("panel-first")
        let panel = IslandPanel()
        DispatchQueue.main.async {
            if panelFirst {
                panel.setFrame(NSRect(x: 520, y: 400, width: 400, height: 120), display: true)
                panel.presentWithoutActivating()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if panelFirst { print("  \(WindowTrial.onScreen(panel) ? "shown    " : "NOT shown") launcher panel, opened first") }
                WindowTrial.run(report: { print("  \($0)") }, done: { exit(0) })
            }
        }
        app.run()
    }
}

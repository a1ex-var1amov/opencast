import AppKit

/// The same windows as `WindowTrial` opens inside OpenCast, from a program that is not OpenCast.
@main
enum WindowTrialProgram {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.main.async {
            WindowTrial.run(report: { print("  \($0)") }, done: { exit(0) })
        }
        app.run()
    }
}

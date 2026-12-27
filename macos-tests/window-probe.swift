import CoreGraphics
import Foundation

/// Prints the windows the window server holds for one process id, on screen or not.
/// Titles need Screen Recording, so windows are told apart by size and layer.
@main
enum WindowProbe {
    static func main() {
        guard CommandLine.arguments.count > 1, let pid = Int(CommandLine.arguments[1]) else {
            print("usage: window-probe <pid>")
            exit(2)
        }
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in list where window[kCGWindowOwnerPID as String] as? Int == pid {
            let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
            func side(_ key: String) -> Int { Int(bounds[key] as? Double ?? 0) }
            let shown = window[kCGWindowIsOnscreen as String] as? Bool ?? false
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 0
            print("  \(shown ? "on screen " : "off screen") \(side("Width"))x\(side("Height")) at \(side("X")),\(side("Y")) layer \(layer) alpha \(alpha)")
        }
    }
}

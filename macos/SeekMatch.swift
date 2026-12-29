import Foundation

/// Which labels a Click Text query matches, best first.
/// Kept AppKit-free so `./test-swift.command` can cover it.
enum SeekMatch {
    /// Indexes into `labels`. Return clicks the first one, so the label you typed out comes
    /// before a longer one that starts with it, and that before one with it in the middle
    /// (a web address). Equal matches keep the scan's order.
    static func order(_ labels: [String], query: String) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return labels.enumerated()
            .compactMap { i, label in rank(label.lowercased(), needle).map { (rank: $0, index: i) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.index)
    }

    /// 0 the whole label, 1 its start, 2 the start of a word, 3 inside a word. Nil: no match.
    private static func rank(_ label: String, _ needle: String) -> Int? {
        if label == needle { return 0 }
        if label.hasPrefix(needle) { return 1 }
        var from = label.startIndex
        var found = false
        while let hit = label.range(of: needle, range: from..<label.endIndex) {
            found = true
            if hit.lowerBound == label.startIndex { return 1 }
            let before = label[label.index(before: hit.lowerBound)]
            // The part after "/" or "#" in an address is not a word you read on a control.
            if before.isWhitespace || "([\"'“‘".contains(before) { return 2 }
            from = label.index(after: hit.lowerBound)
        }
        return found ? 3 : nil
    }
}

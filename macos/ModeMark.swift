import Foundation

/// The leading mark in the search field. The field itself does not change.
struct ModeMark: Equatable {
    var word: String
    /// An SF Symbol name. Nil when the list's icon is a picture or an emoji.
    var symbol: String?
}

enum ModeMarks {
    static func mark(clicking: Bool, listId: String?, listTitle: String?, listIcon: String?) -> ModeMark {
        if clicking { return ModeMark(word: "Click", symbol: "viewfinder") }
        let id = listId?.split(separator: ":").last.map(String.init) ?? listId
        switch id {
        case nil: return ModeMark(word: "Apps", symbol: "square.grid.2x2")
        case "arrange-window": return ModeMark(word: "Arrange", symbol: "rectangle.split.2x1")
        case "windows": return ModeMark(word: "Windows", symbol: "macwindow")
        default:
            let word = (listTitle?.isEmpty == false ? listTitle : nil) ?? "List"
            return ModeMark(word: word, symbol: symbolName(listIcon))
        }
    }

    /// An SF Symbol name is ascii letters, digits and dots. A path, `fileicon:` or an emoji is not.
    static func symbolName(_ icon: String?) -> String? {
        guard let icon, !icon.isEmpty else { return nil }
        let ok = icon.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }
        return ok ? icon : nil
    }
}

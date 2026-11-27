import Foundation

enum KeyboardLayout {
    static let letters: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    ]

    static let numbers: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"]
    ]
}

// Special key payloads
enum SpecialKey: String {
    case backspace = "\u{00}BS"
    case enter     = "\u{00}EN"
    case delete    = "\u{00}DL"
    case tab       = "\t"
    case space     = " "
}

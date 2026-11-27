import Foundation
import Combine

class RomajiConverter: ObservableObject {

    
    @Published private(set) var buffer = ""

    // Feed one romaji character. Returns any completed hiragana.
    func input(_ char: String) -> String {
        let c = char.lowercased()

        // Double consonant → っ, keep second consonant in buffer
        if buffer.count == 1, let first = buffer.first,
           !isVowel(c), c != "n", c == String(first) {
            buffer = c
            return "っ"
        }

        buffer += c
        return drain()
    }

    // Remove last character from buffer (backspace in Japanese mode)
    func popBuffer() {
        if !buffer.isEmpty { buffer.removeLast() }
    }

    // Force-flush remaining buffer (called on space/enter/mode switch)
    func flushAll() -> String {
        if buffer == "n" || buffer == "nn" {
            buffer = ""
            return "ん"
        }
        let s = buffer
        buffer = ""
        return s
    }

    // Drain as much of the buffer as possible into hiragana
    private func drain() -> String {
        var out = ""
        while !buffer.isEmpty {
            // nn → ん
            if buffer.hasPrefix("nn") {
                out += "ん"
                buffer = String(buffer.dropFirst(2))
                continue
            }
            // n + consonant (not n, not y) → ん
            if buffer.hasPrefix("n"), buffer.count >= 2 {
                let next = String(buffer.dropFirst().prefix(1))
                if !isVowel(next), next != "n", next != "y" {
                    out += "ん"
                    buffer = String(buffer.dropFirst())
                    continue
                }
            }
            // Longest-match table lookup
            if let (pattern, hiragana) = longestMatch(buffer) {
                out += hiragana
                buffer = String(buffer.dropFirst(pattern.count))
                continue
            }
            // Wait if buffer is a valid prefix of some pattern
            if isPrefixOfAny(buffer) { break }
            // Pass through unknown character
            out += String(buffer.prefix(1))
            buffer = String(buffer.dropFirst())
        }
        return out
    }

    private func isVowel(_ s: String) -> Bool { "aeiou".contains(s) }

    private func longestMatch(_ s: String) -> (String, String)? {
        Self.sorted.first { s.hasPrefix($0.0) }
    }

    private func isPrefixOfAny(_ s: String) -> Bool {
        Self.sorted.contains { $0.0.hasPrefix(s) }
    }

    private static let table: [(String, String)] = [
        // 4-char
        ("ltsu", "っ"), ("xtsu", "っ"), ("tchi", "っち"),
        // 3-char combos
        ("sha", "しゃ"), ("shi", "し"), ("shu", "しゅ"), ("she", "しぇ"), ("sho", "しょ"),
        ("chi", "ち"), ("tsu", "つ"),
        ("cha", "ちゃ"), ("chu", "ちゅ"), ("che", "ちぇ"), ("cho", "ちょ"),
        ("kya", "きゃ"), ("kyi", "きぃ"), ("kyu", "きゅ"), ("kye", "きぇ"), ("kyo", "きょ"),
        ("nya", "にゃ"), ("nyi", "にぃ"), ("nyu", "にゅ"), ("nye", "にぇ"), ("nyo", "にょ"),
        ("hya", "ひゃ"), ("hyi", "ひぃ"), ("hyu", "ひゅ"), ("hye", "ひぇ"), ("hyo", "ひょ"),
        ("mya", "みゃ"), ("myi", "みぃ"), ("myu", "みゅ"), ("mye", "みぇ"), ("myo", "みょ"),
        ("rya", "りゃ"), ("ryi", "りぃ"), ("ryu", "りゅ"), ("rye", "りぇ"), ("ryo", "りょ"),
        ("gya", "ぎゃ"), ("gyi", "ぎぃ"), ("gyu", "ぎゅ"), ("gye", "ぎぇ"), ("gyo", "ぎょ"),
        ("bya", "びゃ"), ("byi", "びぃ"), ("byu", "びゅ"), ("bye", "びぇ"), ("byo", "びょ"),
        ("pya", "ぴゃ"), ("pyi", "ぴぃ"), ("pyu", "ぴゅ"), ("pye", "ぴぇ"), ("pyo", "ぴょ"),
        ("zya", "じゃ"), ("zyi", "じぃ"), ("zyu", "じゅ"), ("zye", "じぇ"), ("zyo", "じょ"),
        ("dya", "ぢゃ"), ("dyi", "ぢぃ"), ("dyu", "ぢゅ"), ("dye", "ぢぇ"), ("dyo", "ぢょ"),
        ("ja",  "じゃ"), ("ji",  "じ"),   ("ju",  "じゅ"), ("je",  "じぇ"), ("jo",  "じょ"),
        ("xya", "ゃ"),   ("xyu", "ゅ"),   ("xyo", "ょ"),
        ("lya", "ゃ"),   ("lyu", "ゅ"),   ("lyo", "ょ"),
        ("ltu", "っ"),   ("xtu", "っ"),
        // 2-char combos
        ("fu",  "ふ"),
        ("ka",  "か"), ("ki",  "き"), ("ku",  "く"), ("ke",  "け"), ("ko",  "こ"),
        ("sa",  "さ"), ("si",  "し"), ("su",  "す"), ("se",  "せ"), ("so",  "そ"),
        ("ta",  "た"), ("ti",  "ち"), ("tu",  "つ"), ("te",  "て"), ("to",  "と"),
        ("na",  "な"), ("ni",  "に"), ("nu",  "ぬ"), ("ne",  "ね"), ("no",  "の"),
        ("ha",  "は"), ("hi",  "ひ"), ("hu",  "ふ"), ("he",  "へ"), ("ho",  "ほ"),
        ("ma",  "ま"), ("mi",  "み"), ("mu",  "む"), ("me",  "め"), ("mo",  "も"),
        ("ya",  "や"), ("yu",  "ゆ"), ("yo",  "よ"),
        ("ra",  "ら"), ("ri",  "り"), ("ru",  "る"), ("re",  "れ"), ("ro",  "ろ"),
        ("wa",  "わ"), ("wi",  "ゐ"), ("we",  "ゑ"), ("wo",  "を"),
        ("ga",  "が"), ("gi",  "ぎ"), ("gu",  "ぐ"), ("ge",  "げ"), ("go",  "ご"),
        ("za",  "ざ"), ("zi",  "じ"), ("zu",  "ず"), ("ze",  "ぜ"), ("zo",  "ぞ"),
        ("da",  "だ"), ("di",  "ぢ"), ("du",  "づ"), ("de",  "で"), ("do",  "ど"),
        ("ba",  "ば"), ("bi",  "び"), ("bu",  "ぶ"), ("be",  "べ"), ("bo",  "ぼ"),
        ("pa",  "ぱ"), ("pi",  "ぴ"), ("pu",  "ぷ"), ("pe",  "ぺ"), ("po",  "ぽ"),
        ("xa",  "ぁ"), ("xi",  "ぃ"), ("xu",  "ぅ"), ("xe",  "ぇ"), ("xo",  "ぉ"),
        ("la",  "ぁ"), ("li",  "ぃ"), ("lu",  "ぅ"), ("le",  "ぇ"), ("lo",  "ぉ"),
        // Vowels
        ("a",   "あ"), ("i",   "い"), ("u",   "う"), ("e",   "え"), ("o",   "お"),
    ]

    private static let sorted = table.sorted { $0.0.count > $1.0.count }
}

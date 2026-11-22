import Foundation

/// The offline model writes numbers as words ("صد و بیست و سه"). This turns runs of number
/// words into Persian digits. A lone small number ("سه کتاب") stays a word, since that is how
/// people usually write it; anything of ten or more, or built from several words, becomes digits.
public enum PersianItn {
    private static let units: [String: Int] = [
        "صفر": 0, "یک": 1, "دو": 2, "سه": 3, "چهار": 4, "پنج": 5, "شش": 6, "شیش": 6,
        "هفت": 7, "هشت": 8, "نه": 9,
    ]
    private static let teens: [String: Int] = [
        "ده": 10, "یازده": 11, "دوازده": 12, "سیزده": 13, "چهارده": 14, "پانزده": 15, "پونزده": 15,
        "شانزده": 16, "شونزده": 16, "هفده": 17, "هجده": 18, "نوزده": 19,
    ]
    private static let tens: [String: Int] = [
        "بیست": 20, "سی": 30, "چهل": 40, "پنجاه": 50, "شصت": 60, "هفتاد": 70, "هشتاد": 80, "نود": 90,
    ]
    private static let hundreds: [String: Int] = [
        "صد": 100, "دویست": 200, "سیصد": 300, "سی‌صد": 300, "چهارصد": 400, "پانصد": 500,
        "ششصد": 600, "شیشصد": 600, "هفتصد": 700, "هشتصد": 800, "نهصد": 900,
    ]
    private static let scales: [String: Int] = ["هزار": 1_000, "میلیون": 1_000_000, "میلیارد": 1_000_000_000]

    private static func small(_ word: String) -> Int? {
        units[word] ?? teens[word] ?? tens[word] ?? hundreds[word]
    }

    private static func isNumberWord(_ word: String) -> Bool {
        small(word) != nil || scales[word] != nil
    }

    public static func convert(_ text: String) -> String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        var i = 0
        while i < parts.count {
            guard isNumberWord(parts[i]) else {
                out.append(parts[i])
                i += 1
                continue
            }
            // A run: number words, optionally joined by "و" when another number word follows.
            var j = i
            var words: [String] = []
            while j < parts.count {
                if isNumberWord(parts[j]) {
                    words.append(parts[j])
                    j += 1
                } else if parts[j] == "و", j + 1 < parts.count, isNumberWord(parts[j + 1]), !words.isEmpty {
                    j += 1
                } else {
                    break
                }
            }
            out.append(render(words))
            i = j
        }
        return out.joined(separator: " ")
    }

    private static func render(_ words: [String]) -> String {
        var total = 0
        var current = 0
        for word in words {
            if let scale = scales[word] {
                total += max(current, 1) * scale
                current = 0
            } else {
                current += small(word) ?? 0
            }
        }
        let value = total + current
        // "سه", "پنج": a single small number reads better as a word.
        if words.count == 1, value < 10, scales[words[0]] == nil { return words[0] }
        return PersianText.persianDigits(String(value))
    }
}

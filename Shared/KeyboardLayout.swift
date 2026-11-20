import Foundation

enum KeyboardLanguage: String {
    case persian, english
}

enum KeyboardPage: Equatable {
    case letters, numbers, symbols
}

enum Key: Equatable {
    case character(String)
    case shift
    case delete
    case space
    case enter
    /// The system's "next keyboard" key.
    case globe
    /// The Persian half-space (zero-width non-joiner), as in «می‌شود».
    case halfSpace
    case page(KeyboardPage)
    case language(KeyboardLanguage)
}

/// The keys of the keyboard, row by row, from the left of the screen to the right.
enum KeyboardLayout {
    static let halfSpace = "\u{200C}"

    private static func characters(_ text: String) -> [Key] {
        text.split(separator: " ").map { .character(String($0)) }
    }

    static func rows(language: KeyboardLanguage, page: KeyboardPage, shifted: Bool, showsGlobe: Bool) -> [[Key]] {
        let persian = language == .persian
        var rows: [[Key]]
        switch page {
        case .letters:
            if persian {
                rows = [
                    characters("ض ص ث ق ف غ ع ه خ ح ج چ"),
                    characters("ش س ی ب ل ا ت ن م ک گ"),
                    characters("ظ ط ژ ز ر ذ د پ و آ") + [.delete],
                ]
            } else {
                let letters = ["q w e r t y u i o p", "a s d f g h j k l", "z x c v b n m"]
                    .map { characters(shifted ? $0.uppercased() : $0) }
                rows = [letters[0], letters[1], [.shift] + letters[2] + [.delete]]
            }
        case .numbers:
            rows = persian
                ? [characters("۱ ۲ ۳ ۴ ۵ ۶ ۷ ۸ ۹ ۰"), characters("- / : ؛ ( ) ﷼ & @ \"")]
                : [characters("1 2 3 4 5 6 7 8 9 0"), characters("- / : ; ( ) $ & @ \"")]
            rows.append([.page(.symbols)] + characters(persian ? ". ، ؟ ! '" : ". , ? ! '") + [.delete])
        case .symbols:
            rows = [
                characters("[ ] { } # % ^ * + ="),
                characters(persian ? "_ \\ | ~ « » ء ئ أ ؤ" : "_ \\ | ~ < > € £ ¥ •"),
                [.page(.numbers)] + characters(persian ? ". ، ؟ ! ٪" : ". , ? ! '") + [.delete],
            ]
        }

        var bottom: [Key] = [.page(page == .letters ? .numbers : .letters)]
        if showsGlobe { bottom.append(.globe) }
        bottom.append(.language(persian ? .english : .persian))
        bottom.append(.space)
        if persian, page == .letters { bottom.append(.halfSpace) }
        bottom.append(.enter)
        rows.append(bottom)
        return rows
    }
}

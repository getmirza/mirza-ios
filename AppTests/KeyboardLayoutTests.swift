import XCTest
@testable import MirzaKeyboard

final class KeyboardLayoutTests: XCTestCase {
    private func rows(_ language: KeyboardLanguage, _ page: KeyboardPage = .letters, shifted: Bool = false, globe: Bool = true) -> [[Key]] {
        KeyboardLayout.rows(language: language, page: page, shifted: shifted, showsGlobe: globe)
    }

    private func characters(_ rows: [[Key]]) -> [String] {
        rows.flatMap { $0 }.compactMap { key in
            if case .character(let text) = key { return text }
            return nil
        }
    }

    func testThePersianPageHasEveryPersianLetter() {
        let keys = Set(characters(rows(.persian)))
        let alphabet = "ا ب پ ت ث ج چ ح خ د ذ ر ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن و ه ی آ".split(separator: " ").map(String.init)
        XCTAssertEqual(alphabet.count, 33)
        for letter in alphabet { XCTAssertTrue(keys.contains(letter), letter) }
        // Persian «ی» and «ک», not the Arabic look-alikes.
        XCTAssertFalse(keys.contains("\u{064A}"))
        XCTAssertFalse(keys.contains("\u{0643}"))
        XCTAssertEqual(keys.count, characters(rows(.persian)).count, "a letter is there twice")
    }

    func testTheEnglishPageHasEveryLetterAndShiftMakesCapitals() {
        XCTAssertEqual(characters(rows(.english)).joined(), "qwertyuiopasdfghjklzxcvbnm")
        XCTAssertEqual(characters(rows(.english, shifted: true)).joined(), "QWERTYUIOPASDFGHJKLZXCVBNM")
        XCTAssertTrue(rows(.english)[2].contains(.shift))
        XCTAssertFalse(rows(.persian).flatMap { $0 }.contains(.shift))
    }

    func testEveryPageCanTypeDeleteAndLeave() {
        for language in [KeyboardLanguage.persian, .english] {
            for page in [KeyboardPage.letters, .numbers, .symbols] {
                let all = rows(language, page)
                XCTAssertEqual(all.count, 4)
                let keys = all.flatMap { $0 }
                XCTAssertTrue(keys.contains(.delete))
                XCTAssertTrue(all[3].contains(.space))
                XCTAssertTrue(all[3].contains(.enter))
                XCTAssertTrue(all[3].contains(.globe))
                // The way to the other pages and the other language.
                XCTAssertEqual(all[3].first, .page(page == .letters ? .numbers : .letters))
                XCTAssertTrue(all[3].contains(.language(language == .persian ? .english : .persian)))
            }
        }
    }

    func testTheGlobeKeyIsThereOnlyWhenThePhoneNeedsIt() {
        XCTAssertFalse(rows(.persian, globe: false).flatMap { $0 }.contains(.globe))
        XCTAssertTrue(rows(.persian, globe: true).flatMap { $0 }.contains(.globe))
    }

    func testDigitsFollowTheLanguage() {
        XCTAssertEqual(characters([rows(.persian, .numbers)[0]]).joined(), "۱۲۳۴۵۶۷۸۹۰")
        XCTAssertEqual(characters([rows(.english, .numbers)[0]]).joined(), "1234567890")
        XCTAssertTrue(rows(.persian, .numbers)[2].contains(.page(.symbols)))
        XCTAssertTrue(rows(.persian, .symbols)[2].contains(.page(.numbers)))
    }

    func testTheHalfSpaceIsOnThePersianLettersOnly() {
        XCTAssertTrue(rows(.persian)[3].contains(.halfSpace))
        XCTAssertFalse(rows(.english)[3].contains(.halfSpace))
        XCTAssertFalse(rows(.persian, .numbers)[3].contains(.halfSpace))
        XCTAssertEqual(KeyboardLayout.halfSpace.unicodeScalars.map(\.value), [0x200C])
    }
}

import XCTest
@testable import MirzaCore

final class PersianTests: XCTestCase {
    // MARK: numbers written as words

    func testRunsOfNumberWordsBecomeDigits() {
        XCTAssertEqual(PersianItn.convert("صد و بیست و سه"), "۱۲۳")
        XCTAssertEqual(PersianItn.convert("سال هزار و چهارصد و پنج بود"), "سال ۱۴۰۵ بود")
        XCTAssertEqual(PersianItn.convert("دو میلیون و پانصد هزار تومان"), "۲۵۰۰۰۰۰ تومان")
        XCTAssertEqual(PersianItn.convert("بیست و یک نفر"), "۲۱ نفر")
        XCTAssertEqual(PersianItn.convert("هزار"), "۱۰۰۰")
        XCTAssertEqual(PersianItn.convert("ده"), "۱۰")
    }

    func testALoneSmallNumberStaysAWord() {
        XCTAssertEqual(PersianItn.convert("سه کتاب"), "سه کتاب")
        XCTAssertEqual(PersianItn.convert("من و تو"), "من و تو")
        // "و" joins only two number words.
        XCTAssertEqual(PersianItn.convert("پنج و کتاب"), "پنج و کتاب")
        XCTAssertEqual(PersianItn.convert("دو سه"), "۵")
    }

    func testTextWithoutNumbersIsUntouched() {
        XCTAssertEqual(PersianItn.convert("سلام  دنیا"), "سلام  دنیا")
        XCTAssertEqual(PersianItn.convert(""), "")
        XCTAssertEqual(PersianItn.convert("  "), "  ")
    }

    // MARK: hours left

    func testHoursLeft() {
        XCTAssertEqual(PersianText.hoursLeft(seconds: 15120), "۴ ساعت و ۱۲ دقیقه")
        XCTAssertEqual(PersianText.hoursLeft(seconds: 7200), "۲ ساعت")
        XCTAssertEqual(PersianText.hoursLeft(seconds: 3540), "۵۹ دقیقه")
        XCTAssertEqual(PersianText.hoursLeft(seconds: 59), "۰ دقیقه")
        XCTAssertEqual(PersianText.hoursLeft(seconds: -5), "۰ دقیقه")
    }

    func testTheSubscriptionLine() throws {
        XCTAssertEqual(
            DictationSubscription(active: false, secondsLeft: 0).describe(),
            "اشتراک فعالی ندارید. دیکتهٔ آنلاین با سکه کار می‌کند."
        )
        XCTAssertEqual(
            DictationSubscription(active: true, secondsLeft: 15120).describe(),
            "۴ ساعت و ۱۲ دقیقه دیکتهٔ آنلاین باقی مانده."
        )
        let tehran = try XCTUnwrap(TimeZone(identifier: "Asia/Tehran"))
        // 20 December 2026 is 29 Azar 1405.
        XCTAssertEqual(
            DictationSubscription(active: true, secondsLeft: 7200, expiresAt: "2026-12-20T10:00:00+00:00", activeSessions: 2, maxSessions: 2)
                .describe(timeZone: tehran),
            "۲ ساعت دیکتهٔ آنلاین باقی مانده، تا ۲۹ آذر ۱۴۰۵. اکنون ۲ دیکتهٔ هم‌زمان در حال اجراست."
        )
        // A time the app cannot read is left out, not shown raw.
        XCTAssertEqual(
            DictationSubscription(active: true, secondsLeft: 7200, expiresAt: "soon").describe(),
            "۲ ساعت دیکتهٔ آنلاین باقی مانده."
        )
    }

    func testReadsTheServersTimeShapes() throws {
        let tehran = try XCTUnwrap(TimeZone(identifier: "Asia/Tehran"))
        for iso in ["2026-12-20T10:00:00Z", "2026-12-20T10:00:00.123456+00:00", "2026-12-20T10:00:00", "2026-12-20T10:00:00.123456"] {
            XCTAssertEqual(PersianText.fullDate(iso: iso, timeZone: tehran), "۲۹ آذر ۱۴۰۵", iso)
        }
        XCTAssertNil(PersianText.fullDate(iso: ""))
    }

    // MARK: where a dictation is paid from (the Android keyboard's rules)

    func testTheSessionLimitIsAlwaysSaid() {
        let limit = SessionBilling(billing: "coin", reason: "session_limit")
        XCTAssertEqual(
            PaidFrom.notice(limit, lastPaidFrom: nil),
            "دو دیکتهٔ هم‌زمان از اشتراک شما در حال اجراست. این دیکته از سکه‌ها کم می‌شود."
        )
        XCTAssertNotNil(PaidFrom.notice(limit, lastPaidFrom: "coin"))
    }

    func testPaidFromIsSaidOnceAndWhenItChanges() {
        let coins = SessionBilling(billing: "coin", reason: "no_seconds")
        let hours = SessionBilling(billing: "subscription", secondsLeft: 3540)
        XCTAssertEqual(
            PaidFrom.notice(coins, lastPaidFrom: nil),
            "بستهٔ دیکتهٔ فعالی ندارید؛ دیکتهٔ آنلاین از سکه‌های شما کم می‌شود."
        )
        XCTAssertNil(PaidFrom.notice(coins, lastPaidFrom: "coin"))
        XCTAssertEqual(PaidFrom.notice(hours, lastPaidFrom: "coin"), "این دیکته از بستهٔ دیکتهٔ شما کم می‌شود؛ ۵۹ دقیقه مانده.")
        XCTAssertNil(PaidFrom.notice(hours, lastPaidFrom: "subscription"))
        XCTAssertNotNil(PaidFrom.notice(coins, lastPaidFrom: "subscription"))
        // Under a minute left: no time is named.
        XCTAssertEqual(
            PaidFrom.notice(SessionBilling(billing: "subscription", secondsLeft: 30), lastPaidFrom: nil),
            "این دیکته از بستهٔ دیکتهٔ شما کم می‌شود."
        )
    }

    func testOtherCoinSessionsSayNothing() {
        XCTAssertNil(PaidFrom.notice(SessionBilling(billing: "coin", reason: "unavailable"), lastPaidFrom: nil))
        XCTAssertNil(PaidFrom.notice(SessionBilling(billing: "coin"), lastPaidFrom: nil))
    }

    func testPaidFromRemembersOnlyWhatTheUserLearned() {
        var paid = PaidFrom()
        paid.seen(SessionBilling(billing: "coin", reason: "unavailable"))
        XCTAssertNil(paid.last)
        paid.seen(SessionBilling(billing: "subscription", secondsLeft: 100))
        XCTAssertEqual(paid.last, "subscription")
        paid.seen(SessionBilling(billing: "coin", reason: "session_limit"))
        XCTAssertEqual(paid.last, "subscription")
        paid.seen(SessionBilling(billing: "coin", reason: "no_seconds"))
        XCTAssertEqual(paid.last, "coin")
    }

    // MARK: the text that goes into the field

    func testTheRecognisersMarksAreRemoved() {
        XCTAssertEqual(PersianText.cleanTranscript(" سلام <noise> دنیا [laughter] "), "سلام  دنیا")
        XCTAssertEqual(PersianText.cleanTranscript("سلام دنیا end."), "سلام دنیا")
        XCTAssertEqual(PersianText.cleanTranscript("the end of it"), "the end of it")
    }

    func testASpaceIsAddedOnlyWhenNeeded() {
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: "سلام"), " دنیا")
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: "سلام "), "دنیا")
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: "سلام\n"), "دنیا")
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: ""), "دنیا")
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: nil), "دنیا")
        XCTAssertEqual(PersianText.textToInsert(" دنیا ", before: "سلام."), " دنیا")
        XCTAssertEqual(PersianText.textToInsert("، دنیا", before: "سلام"), "، دنیا")
        XCTAssertEqual(PersianText.textToInsert("دنیا", before: "(«"), "دنیا")
        XCTAssertEqual(PersianText.textToInsert("ها", before: "کتاب\u{200C}"), "ها")
        XCTAssertEqual(PersianText.textToInsert("  ", before: "سلام"), "")
    }

    func testCleanupModesAreTheServersNames() {
        XCTAssertEqual(CleanupMode.allCases.map(\.rawValue), ["off", "speed", "accuracy"])
        XCTAssertEqual(CleanupMode.allCases.map(\.titleFa), ["خاموش", "سریع", "دقیق"])
    }
}

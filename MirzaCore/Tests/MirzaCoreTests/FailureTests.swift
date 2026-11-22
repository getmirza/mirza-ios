import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MirzaCore

final class FailureTests: XCTestCase {
    private func serverFailure(_ raw: String) -> Failure {
        guard case .error(let error) = ServerMessage.parse(raw) else {
            XCTFail("not an error: \(raw)")
            return .unknown
        }
        return .from(serverError: error)
    }

    func testBillingRefusalsMapToTheirOwnSentences() {
        let quota = serverFailure(#"{"type":"error","error_code":"insufficient_quota","detail":"Insufficient funds"}"#)
        XCTAssertEqual(quota, .noCredit)
        XCTAssertEqual(quota.dictationMessage, "دیکته انجام نشد. اعتبار حساب میرزا تمام شده است.")

        let exhausted = serverFailure(#"{"type":"error","error_code":"subscription_exhausted","retryable":false,"detail":"The subscription has no seconds left and there are no coins."}"#)
        XCTAssertEqual(exhausted, .subscriptionExhausted)
        XCTAssertTrue(exhausted.whyFa.contains("اشتراک"))
        XCTAssertTrue(quota.needsUserAction && exhausted.needsUserAction)
    }

    func testASessionClosedOnTheServerAsksToStartAgain() {
        let over = serverFailure(#"{"type":"error","error_code":"session_over","retryable":true,"detail":"The session ended on the server; start a new one."}"#)
        XCTAssertEqual(over, .sessionOver)
        XCTAssertFalse(over.needsUserAction)
        XCTAssertTrue(over.whyFa.contains("دوباره"))
    }

    func testNoSentenceSendsTheUserToBuy() {
        // App Store rule: the app does not point to a purchase outside the store.
        for failure in Failure.allCases {
            XCTAssertFalse(failure.whyFa.contains("بخر"), "\(failure)")
            XCTAssertFalse(failure.whyFa.contains("تمدید"), "\(failure)")
        }
    }

    func testProviderAndInternalErrorsAreTheServerBeingDown() {
        XCTAssertEqual(serverFailure(#"{"type":"error","code":"provider_error","provider":"soniox","reason":"error_503","retryable":true,"detail":"Realtime session failed"}"#), .serverDown)
        XCTAssertEqual(serverFailure(#"{"type":"error","code":"internal_error","retryable":true,"detail":"Realtime session failed"}"#), .serverDown)
        XCTAssertEqual(serverFailure(#"{"type":"error","detail":"Invalid JSON config"}"#), .unknown)
    }

    func testCloseCodes() {
        XCTAssertEqual(Failure.from(closeCode: 4401), .signedOut)
        XCTAssertEqual(Failure.from(closeCode: 4402), .noCredit)
        XCTAssertEqual(Failure.from(closeCode: 4403), .notAllowed)
        XCTAssertNil(Failure.from(closeCode: 1000))
        XCTAssertNil(Failure.from(closeCode: 1006))
        // 4403 also tells the user to sign out and in again.
        XCTAssertTrue(Failure.notAllowed.whyFa.contains("دوباره وارد شوید"))
    }

    func testAuthExpiryAsksToSignInAgain() {
        XCTAssertEqual(Failure.from(httpStatus: 401), .signedOut)
        XCTAssertEqual(
            Failure.signedOut.dictationMessage,
            "دیکته انجام نشد. از حساب میرزا بیرون آمده‌اید؛ دوباره وارد شوید."
        )
    }

    func testHTTPStatuses() {
        XCTAssertEqual(Failure.from(httpStatus: 402), .noCredit)
        XCTAssertEqual(Failure.from(httpStatus: 403), .notAllowed)
        XCTAssertEqual(Failure.from(httpStatus: 429), .tooMany)
        XCTAssertEqual(Failure.from(httpStatus: 504), .slow)
        XCTAssertEqual(Failure.from(httpStatus: 502), .serverDown)
        XCTAssertEqual(Failure.from(httpStatus: 418), .unknown)
    }

    func testNoNetworkAndBrokenConnections() {
        XCTAssertEqual(Failure.from(urlErrorCode: .cannotFindHost), .noInternet)
        XCTAssertEqual(Failure.from(urlErrorCode: .notConnectedToInternet), .noInternet)
        XCTAssertEqual(
            Failure.noInternet.dictationMessage,
            "دیکته انجام نشد. اینترنت وصل نیست؛ وقتی وصل شد دوباره امتحان کنید."
        )
        XCTAssertEqual(Failure.from(urlErrorCode: .networkConnectionLost), .cut)
        XCTAssertEqual(Failure.from(urlErrorCode: .timedOut), .slow)
        XCTAssertEqual(Failure.from(socketError: .transport(.noInternet, detail: ""), opened: false), .noInternet)
        XCTAssertEqual(Failure.from(socketError: .http(status: 401), opened: false), .signedOut)
        // Once the session runs, any break is "cut midway".
        XCTAssertEqual(Failure.from(socketError: .transport(.noInternet, detail: ""), opened: true), .cut)
        XCTAssertEqual(Failure.from(socketError: .http(status: 401), opened: true), .cut)
    }

    func testNoSentenceShowsANumberOrLatinLetters() {
        for failure in Failure.allCases {
            let text = failure.dictationMessage + failure.signInMessage
            XCTAssertNil(text.unicodeScalars.first { $0.isASCII && $0.properties.isAlphabetic || ("0"..."9").contains($0) }, "\(failure): \(text)")
        }
    }

    func testCodesAreStableNames() {
        XCTAssertEqual(Failure.noCredit.code, "insufficient_quota")
        XCTAssertEqual(Failure.cut.code, "connection_cut")
    }
}

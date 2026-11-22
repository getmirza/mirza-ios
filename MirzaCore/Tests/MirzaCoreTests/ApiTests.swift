import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MirzaCore

final class ApiTests: XCTestCase {
    private func api(_ answers: [MockURLProtocol.Answer], token: Result<String, TokenError> = .success("access-1")) -> MirzaApi {
        MirzaApi(http: MockURLProtocol.http(answers), apiBase: "https://api.example/api/ai/v1/", token: { token })
    }

    func testReadsTheSubscription() async throws {
        let api = api([.response(200, #"{"active":true,"seconds_left":15120,"expires_at":"2026-12-20T10:00:00+00:00","active_sessions":1,"max_sessions":2}"#)])
        let subscription = try await api.subscription()
        XCTAssertEqual(subscription, DictationSubscription(
            active: true, secondsLeft: 15120, expiresAt: "2026-12-20T10:00:00+00:00", activeSessions: 1, maxSessions: 2
        ))
        let asked = MockURLProtocol.asked[0]
        XCTAssertEqual(asked.url, "https://api.example/api/ai/v1/dictation/subscription")
        XCTAssertEqual(asked.method, "GET")
        XCTAssertEqual(asked.headers["Authorization"], "Bearer access-1")
    }

    func testASubscriptionWithoutOptionalFields() async throws {
        let api = api([.response(200, #"{"active":false,"seconds_left":0,"expires_at":null,"active_sessions":0,"max_sessions":null}"#)])
        let subscription = try await api.subscription()
        XCTAssertEqual(subscription, DictationSubscription(active: false, secondsLeft: 0))
    }

    func testCleanupSendsTheTextTheModeAndTheTask() async throws {
        let api = api([.response(200, #"{"text":"سلام، دنیا.","uid":"p-1"}"#)])
        let cleaned = try await api.cleanup(text: "سلام دنیا", mode: .accuracy, transcribeTaskUid: "0193-abc")
        XCTAssertEqual(cleaned, "سلام، دنیا.")
        let asked = MockURLProtocol.asked[0]
        XCTAssertEqual(asked.url, "https://api.example/api/ai/v1/dictation/cleanup")
        XCTAssertEqual(asked.method, "POST")
        XCTAssertEqual(asked.headers["Content-Type"], "application/json")
        XCTAssertEqual(json(asked.body), ["text": "سلام دنیا", "mode": "accuracy", "transcribe_task_uid": "0193-abc"])
    }

    func testCleanupWithoutATaskSendsNoTaskField() async throws {
        let api = api([.response(200, #"{"text":"متن"}"#)])
        _ = try await api.cleanup(text: "متن", mode: .speed, transcribeTaskUid: nil)
        XCTAssertEqual(json(MockURLProtocol.asked[0].body), ["text": "متن", "mode": "speed"])
    }

    func testFailuresAreNamedForTheUser() async {
        func failure(_ answers: [MockURLProtocol.Answer], token: Result<String, TokenError> = .success("a")) async -> ApiError? {
            do {
                _ = try await api(answers, token: token).cleanup(text: "متن", mode: .speed, transcribeTaskUid: nil)
                return nil
            } catch {
                return error as? ApiError
            }
        }
        var error = await failure([.response(401, #"{"detail":"Unauthorized"}"#)])
        XCTAssertEqual(error?.failure, .signedOut)
        XCTAssertEqual(error?.why, Failure.signedOut.whyFa)

        error = await failure([.response(402, #"{"message":{"fa":"اعتبار کافی نیست.","en":"No credit"}}"#)])
        XCTAssertEqual(error?.failure, .noCredit)
        XCTAssertEqual(error?.why, "اعتبار کافی نیست.")

        error = await failure([.response(503, "")])
        XCTAssertEqual(error?.failure, .serverDown)

        error = await failure([.failure(.timedOut)])
        XCTAssertEqual(error?.failure, .slow)

        error = await failure([.response(200, "{}")])
        XCTAssertEqual(error?.failure, .serverDown)

        // No sign-in: nothing is sent.
        error = await failure([], token: .failure(.signedOut))
        XCTAssertEqual(error?.failure, .signedOut)
        XCTAssertEqual(MockURLProtocol.asked.count, 0)
    }
}

import XCTest
@testable import MirzaCore

final class ProtocolTests: XCTestCase {
    func testConfigHasTheKeyboardFieldsPlusPurpose() {
        let raw = LiveProtocol.configJSON(languageHints: ["fa", "en"], attemptId: "a1b2")
        XCTAssertEqual(json(raw), json(#"""
        {"audio_format":"pcm_s16le","sample_rate":16000,"num_channels":1,"language_hints":["fa","en"],
         "enable_endpoint_detection":true,"attempt_id":"a1b2","purpose":"dictation"}
        """#))
    }

    func testConfigWithoutAttemptSendsNoAttemptFields() {
        let config = json(LiveProtocol.configJSON())
        XCTAssertNil(config["attempt_id"])
        XCTAssertNil(config["attempt_mode"])
        // Empty hints fall back to Persian and English, as on Android.
        XCTAssertEqual(config["language_hints"] as? [String], ["fa", "en"])
        XCTAssertEqual(config["purpose"] as? String, "dictation")
    }

    func testConfigCarriesTheChosenLanguages() {
        XCTAssertEqual(json(LiveProtocol.configJSON(languageHints: ["fa"]))["language_hints"] as? [String], ["fa"])
    }

    func testEndMessageIsTheEndControl() {
        XCTAssertEqual(json(LiveProtocol.endMessage), ["type": "end"])
    }

    func testURLSwapsTheSchemeAndAddsThePath() {
        XCTAssertEqual(
            LiveProtocol.realtimeURL(apiBase: "https://getmirza.ir/api/ai/v1"),
            "wss://getmirza.ir/api/ai/v1/transcribes/realtime"
        )
        XCTAssertEqual(
            LiveProtocol.realtimeURL(apiBase: "http://127.0.0.1:8000/api/ai/v1/"),
            "ws://127.0.0.1:8000/api/ai/v1/transcribes/realtime"
        )
    }

    // The message shapes below are the ones ai-toolkit's realtime.py sends.

    func testParsesFinalAndPartialWithTokens() {
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"final","text":"سلام ","tokens":[{"text":"سلام ","is_final":true,"start_ms":120,"end_ms":480}]}"#),
            .final("سلام ")
        )
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"partial","text":"دنیا","tokens":[{"text":"دنیا","is_final":false}]}"#),
            .partial("دنیا")
        )
    }

    func testParsesFinishedWithAndWithoutATask() {
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"finished","final_audio_proc_ms":5120,"total_audio_proc_ms":5200,"task_uid":"0193-abc","file_url":"https://media.example/x.ogg"}"#),
            .finished(taskUid: "0193-abc")
        )
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"finished","final_audio_proc_ms":null,"total_audio_proc_ms":null}"#),
            .finished(taskUid: nil)
        )
    }

    func testParsesTheBillingRefusals() {
        guard case .error(let quota) = ServerMessage.parse(#"{"type":"error","error_code":"insufficient_quota","detail":"Insufficient funds"}"#) else {
            return XCTFail("not an error")
        }
        XCTAssertEqual(quota.errorCode, "insufficient_quota")
        XCTAssertEqual(quota.detail, "Insufficient funds")

        guard case .error(let exhausted) = ServerMessage.parse(#"{"type":"error","error_code":"subscription_exhausted","retryable":false,"detail":"The subscription has no seconds left and there are no coins.","task_uid":"0193-abc"}"#) else {
            return XCTFail("not an error")
        }
        XCTAssertEqual(exhausted.errorCode, "subscription_exhausted")
        XCTAssertEqual(exhausted.retryable, false)
    }

    func testParsesTheTechnicalErrors() {
        guard case .error(let provider) = ServerMessage.parse(#"{"type":"error","code":"provider_error","provider":"soniox","reason":"error_503","retryable":true,"detail":"Realtime session failed","task_uid":"0193-abc"}"#) else {
            return XCTFail("not an error")
        }
        XCTAssertEqual(provider.code, "provider_error")
        XCTAssertNil(provider.errorCode)
        XCTAssertEqual(provider.retryable, true)

        guard case .error(let bare) = ServerMessage.parse(#"{"type":"error"}"#) else { return XCTFail("not an error") }
        XCTAssertEqual(bare.detail, "error")
    }

    func testParsesTheSessionBillingMessage() {
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"session","billing":"subscription","seconds_left":3540}"#),
            .session(SessionBilling(billing: "subscription", secondsLeft: 3540))
        )
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"session","billing":"coin","reason":"session_limit"}"#),
            .session(SessionBilling(billing: "coin", reason: "session_limit"))
        )
        XCTAssertEqual(
            ServerMessage.parse(#"{"type":"session","billing":"coin","reason":null,"seconds_left":null}"#),
            .session(SessionBilling(billing: "coin"))
        )
    }

    func testAnythingElseIsUnknown() {
        XCTAssertEqual(ServerMessage.parse("not json"), .unknown)
        XCTAssertEqual(ServerMessage.parse(#"{"type":"speaker"}"#), .unknown)
        XCTAssertEqual(ServerMessage.parse("[1,2]"), .unknown)
    }

    // MARK: the text of one dictation

    private func feed(_ lines: [String]) -> TranscriptAccumulator {
        var transcript = TranscriptAccumulator()
        for line in lines { transcript.apply(ServerMessage.parse(line)) }
        return transcript
    }

    func testFinalsAddUpAndPartialsReplaceEachOther() {
        let transcript = feed([
            #"{"type":"partial","text":"سلا","tokens":[{"text":"سلا","is_final":false}]}"#,
            #"{"type":"partial","text":"سلام دن","tokens":[]}"#,
            #"{"type":"final","text":"سلام ","tokens":[{"text":"سلام ","is_final":true}]}"#,
            #"{"type":"partial","text":"دنیا","tokens":[]}"#,
        ])
        XCTAssertEqual(transcript.finalText, "سلام ")
        XCTAssertEqual(transcript.liveText, "سلام دنیا")
    }

    func testAFinalClearsTheTail() {
        let transcript = feed([
            #"{"type":"partial","text":"سلام دنیا"}"#,
            #"{"type":"final","text":"سلام دنیا."}"#,
        ])
        XCTAssertEqual(transcript.liveText, "سلام دنیا.")
    }

    func testOneServerFrameCanCarryAFinalThenAPartial() {
        let transcript = feed([
            #"{"type":"final","text":"فردا ساعت ده "}"#,
            #"{"type":"partial","text":"با تیم"}"#,
            #"{"type":"final","text":"با تیم جلسه داریم."}"#,
            #"{"type":"finished","final_audio_proc_ms":4000,"total_audio_proc_ms":4000}"#,
        ])
        XCTAssertEqual(transcript.finalText, "فردا ساعت ده با تیم جلسه داریم.")
        XCTAssertEqual(transcript.liveText, transcript.finalText)
    }

    func testOtherMessagesChangeNothing() {
        let transcript = feed([
            #"{"type":"final","text":"متن"}"#,
            #"{"type":"session","billing":"coin","reason":"no_seconds"}"#,
            #"{"type":"error","detail":"Realtime session failed"}"#,
            "garbage",
        ])
        XCTAssertEqual(transcript.liveText, "متن")
    }
}

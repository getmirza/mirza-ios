import XCTest
@testable import MirzaCore

final class SessionTests: XCTestCase {
    private let config = LiveProtocol.configJSON(attemptId: "id-1")

    private func fastTiming() -> SessionTiming {
        var timing = SessionTiming()
        timing.connectTimeout = 0.2
        timing.finishGrace = 0.15
        timing.causeWait = 0.1
        return timing
    }

    /// A microphone that gives `chunks` and stops when `stop` says so.
    private func microphone(_ chunks: [Int] = [], stop: Bool = true) -> (AsyncStream<Data>, AsyncStream<Data>.Continuation) {
        let (stream, feed) = AsyncStream<Data>.makeStream()
        for size in chunks { feed.yield(Data(count: size)) }
        if stop { feed.finish() }
        return (stream, feed)
    }

    private func run(
        _ socket: FakeSocket,
        audio: AsyncStream<Data>,
        events: Events = Events(),
        timing: SessionTiming? = nil
    ) async -> SessionOutcome {
        await DictationSession.run(
            socket: socket,
            configJSON: config,
            audio: audio,
            timing: timing ?? fastTiming(),
            onEvent: { events.add($0) }
        )
    }

    func testTheWaitForTheLastWordsGrowsWithTheRecording() {
        XCTAssertEqual(DictationSession.finishWait(grace: 1.5, audioBytes: 0), 1.5)
        // 10 s of audio: the grace plus 5 s.
        XCTAssertEqual(DictationSession.finishWait(grace: 1.5, audioBytes: 10 * LiveProtocol.bytesPerSecond), 6.5)
        // Never more than 30 s.
        XCTAssertEqual(DictationSession.finishWait(grace: 1.5, audioBytes: 600 * LiveProtocol.bytesPerSecond), 30)
    }

    func testADictationFromConfigToFinished() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            switch sent {
            case .binary:
                socket.push(text: #"{"type":"partial","text":"سلام دن"}"#)
            case .text(let text) where text == LiveProtocol.endMessage:
                socket.push(text: #"{"type":"final","text":"سلام دنیا. "}"#)
                socket.push(text: #"{"type":"finished","task_uid":"0193-abc"}"#)
            default:
                socket.push(text: #"{"type":"session","billing":"subscription","seconds_left":3540}"#)
            }
        }
        let events = Events()
        // Five blocks of 1000 bytes: one frame once 100 ms (3200 bytes) are there, the rest at the end.
        let (audio, _) = microphone([1000, 1000, 1000, 1000, 1000])
        let outcome = await run(socket, audio: audio, events: events)

        XCTAssertEqual(outcome.end, .finished)
        XCTAssertEqual(outcome.text, "سلام دنیا.")
        XCTAssertEqual(outcome.taskUid, "0193-abc")
        XCTAssertEqual(outcome.audioBytes, 5000)
        XCTAssertEqual(outcome.billing, "subscription")
        XCTAssertTrue(outcome.opened)
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(socket.sent, [.text(config), .binary(4000), .binary(1000), .text(LiveProtocol.endMessage)])
        XCTAssertTrue(socket.isClosed)
        XCTAssertEqual(events.all.first, .opened)
        XCTAssertTrue(events.all.contains(.live("سلام دن")))
        XCTAssertTrue(events.all.contains(.billing(SessionBilling(billing: "subscription", secondsLeft: 3540))))
        XCTAssertEqual(events.all.last, .live("سلام دنیا. "))
    }

    func testTheLogLineHasSizesAndNamesButNeverTheText() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if sent == .text(LiveProtocol.endMessage) {
                socket.push(text: #"{"type":"final","text":"رمز من فلان است"}"#)
                socket.push(text: #"{"type":"finished"}"#)
            }
        }
        let (audio, _) = microphone([32000])
        let outcome = await run(socket, audio: audio)
        XCTAssertEqual(outcome.logLine, "end=finished opened=true audio_ms=1000 text_chars=15")
        XCTAssertFalse(outcome.logLine.contains("رمز"))
    }

    func testNoCreditKeepsTheWordsAndSaysWhy() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            guard case .binary = sent else { return }
            socket.push(text: #"{"type":"final","text":"تا اینجا"}"#)
            socket.push(text: #"{"type":"error","error_code":"insufficient_quota","detail":"Insufficient funds"}"#)
            socket.push(.close(code: 4402))
        }
        let (audio, feed) = microphone([4000], stop: false)
        let outcome = await run(socket, audio: audio)
        feed.finish()
        XCTAssertEqual(outcome.end, .failed(.noCredit))
        XCTAssertEqual(outcome.text, "تا اینجا")
        XCTAssertTrue(outcome.detail?.contains("insufficient_quota") == true)
    }

    func testTheSubscriptionRunningOutAndASessionClosedOnTheServer() async {
        for (code, failure) in [("subscription_exhausted", Failure.subscriptionExhausted), ("session_over", .sessionOver)] {
            let socket = FakeSocket()
            socket.push(text: #"{"type":"final","text":"متن"}"#)
            socket.push(text: #"{"type":"error","error_code":"\#(code)","retryable":false,"detail":"x","task_uid":"t"}"#)
            socket.push(.close(code: 4402))
            let (audio, feed) = microphone(stop: false)
            let outcome = await run(socket, audio: audio)
            feed.finish()
            XCTAssertEqual(outcome.end, .failed(failure))
            XCTAssertEqual(outcome.text, "متن")
        }
    }

    func testCloseCodesEndTheDictationWithTheirReason() async {
        for (code, failure) in [(4401, Failure.signedOut), (4402, .noCredit), (4403, .notAllowed)] {
            let socket = FakeSocket()
            socket.push(.close(code: code))
            let (audio, feed) = microphone(stop: false)
            let outcome = await run(socket, audio: audio)
            feed.finish()
            XCTAssertEqual(outcome.end, .failed(failure), "\(code)")
            XCTAssertEqual(outcome.detail, "close code \(code)")
        }
    }

    func testARefusedHandshakeIsNotOpened() async {
        let refused = FakeSocket()
        refused.openError = .http(status: 401)
        let (audio, _) = microphone()
        var outcome = await run(refused, audio: audio)
        XCTAssertEqual(outcome.end, .failed(.signedOut))
        XCTAssertFalse(outcome.opened)
        XCTAssertEqual(refused.sent, [])
        XCTAssertTrue(refused.isClosed)

        let offline = FakeSocket()
        offline.openError = .transport(.noInternet, detail: "url error -1009")
        outcome = await run(offline, audio: microphone().0)
        XCTAssertEqual(outcome.end, .failed(.noInternet))
        XCTAssertEqual(outcome.detail, "url error -1009")
    }

    func testAConnectionThatDoesNotOpenInTimeIsSlow() async {
        let socket = FakeSocket()
        socket.openHangs = true
        let outcome = await run(socket, audio: microphone().0)
        XCTAssertEqual(outcome.end, .failed(.slow))
        XCTAssertFalse(outcome.opened)
        XCTAssertTrue(socket.isClosed)
    }

    func testWithoutFinishedTheTextSoFarIsUsed() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if case .binary = sent { socket.push(text: #"{"type":"partial","text":"نیمه‌کاره"}"#) }
        }
        let (audio, _) = microphone([4000])
        let outcome = await run(socket, audio: audio)
        XCTAssertEqual(outcome.end, .finishTimeout)
        XCTAssertEqual(outcome.text, "نیمه‌کاره")
    }

    func testAnOrdinaryCloseAfterEndIsAnEnding() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if sent == .text(LiveProtocol.endMessage) {
                socket.push(text: #"{"type":"final","text":"تمام"}"#)
                socket.push(.close(code: 1000))
            }
        }
        let (audio, _) = microphone([4000])
        let outcome = await run(socket, audio: audio)
        XCTAssertEqual(outcome.end, .closed)
        XCTAssertEqual(outcome.text, "تمام")
    }

    func testACloseWhileTheUserSpeaksIsACut() async {
        for frame in [SocketFrame.close(code: 1000), .close(code: nil), nil] {
            let socket = FakeSocket()
            socket.push(text: #"{"type":"final","text":"متن"}"#)
            socket.push(frame)
            let (audio, feed) = microphone(stop: false)
            let outcome = await run(socket, audio: audio)
            feed.finish()
            XCTAssertEqual(outcome.end, .failed(.cut))
            XCTAssertEqual(outcome.text, "متن")
        }
    }

    func testAReadErrorMidwayIsACut() async {
        let socket = FakeSocket()
        socket.fail(.transport(.noInternet, detail: "url error -1005"))
        let (audio, feed) = microphone(stop: false)
        let outcome = await run(socket, audio: audio)
        feed.finish()
        XCTAssertEqual(outcome.end, .failed(.cut))
        XCTAssertEqual(outcome.detail, "url error -1005")
    }

    func testAFailedSendLooksForTheServersReason() async {
        // The server said why before the send failed: that reason wins.
        let explained = FakeSocket()
        explained.failSendsFrom = 1
        explained.onSend = { _, socket in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
                socket.push(text: #"{"type":"error","error_code":"insufficient_quota","detail":"Insufficient funds"}"#)
            }
        }
        var (audio, feed) = microphone([4000], stop: false)
        var outcome = await run(explained, audio: audio)
        feed.finish()
        XCTAssertEqual(outcome.end, .failed(.noCredit))

        // A close code is a reason too, even an ordinary one is then the break itself.
        let closed = FakeSocket()
        closed.failSendsFrom = 1
        closed.push(.close(code: 4401))
        (audio, feed) = microphone([4000], stop: false)
        outcome = await run(closed, audio: audio)
        feed.finish()
        XCTAssertEqual(outcome.end, .failed(.signedOut))

        // No reason in time: the connection was cut.
        let silent = FakeSocket()
        silent.failSendsFrom = 1
        (audio, feed) = microphone([4000], stop: false)
        outcome = await run(silent, audio: audio)
        feed.finish()
        XCTAssertEqual(outcome.end, .failed(.cut))
        XCTAssertEqual(outcome.detail, "broken pipe")
    }

    func testAFailedConfigSendDoesNotSayOpened() async {
        let socket = FakeSocket()
        socket.failSendsFrom = 0
        let events = Events()
        let outcome = await run(socket, audio: microphone([4000]).0, events: events)
        XCTAssertEqual(outcome.end, .failed(.cut))
        XCTAssertEqual(events.all, [])
        // Audio is not counted or sent once the connection is broken.
        XCTAssertEqual(socket.sent, [])
    }

    func testCoinBillingAndUnknownMessagesDoNotEndTheDictation() async {
        let socket = FakeSocket()
        socket.push(text: #"{"type":"session","billing":"coin","reason":"no_seconds"}"#)
        socket.push(text: #"{"type":"speaker","id":1}"#)
        socket.push(.binary)
        socket.onSend = { sent, socket in
            if sent == .text(LiveProtocol.endMessage) { socket.push(text: #"{"type":"finished"}"#) }
        }
        let events = Events()
        let outcome = await run(socket, audio: microphone([100]).0, events: events)
        XCTAssertEqual(outcome.end, .finished)
        XCTAssertEqual(outcome.billing, "coin")
        XCTAssertNil(outcome.taskUid)
        XCTAssertEqual(outcome.text, "")
        XCTAssertTrue(events.all.contains(.billing(SessionBilling(billing: "coin", reason: "no_seconds"))))
        XCTAssertEqual(socket.sent, [.text(config), .binary(100), .text(LiveProtocol.endMessage)])
    }
}

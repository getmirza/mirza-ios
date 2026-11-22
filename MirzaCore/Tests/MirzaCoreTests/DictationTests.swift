import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MirzaCore

/// A whole dictation: new links after a break, and the recording sent as one file.
final class DictationTests: XCTestCase {
    private let config = LiveProtocol.configJSON(attemptId: "d-1")

    private func timing() -> SessionTiming {
        var timing = SessionTiming()
        timing.connectTimeout = 0.2
        timing.finishGrace = 0.15
        timing.causeWait = 0.05
        timing.reconnectDelay = 0
        return timing
    }

    private func microphone(_ chunks: [Int] = [], stop: Bool = false) -> (AsyncStream<Data>, AsyncStream<Data>.Continuation) {
        let (stream, feed) = AsyncStream<Data>.makeStream()
        for size in chunks { feed.yield(Data(count: size)) }
        if stop { feed.finish() }
        return (stream, feed)
    }

    private func wait(_ what: String, until condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// The Mirza service for the one-file send: upload, create, then the task's states.
    private func api(_ states: [String], everAfter: String? = nil) -> MirzaApi {
        func status(_ body: String) -> MockURLProtocol.Answer { .response(200, body) }
        let http = MockURLProtocol.http(
            [.response(200, #"{"uid":"m-1"}"#), .response(200, #"{"uid":"t-1"}"#)] + states.map(status),
            everAfter: everAfter.map(status)
        )
        return MirzaApi(http: http, apiBase: "https://api.example/api/ai/v1", mediaBase: "https://api.example/api/media/v1", token: { .success("access-1") })
    }

    private func wholeAudio(_ api: MirzaApi, longestWait: TimeInterval = 5) -> @Sendable (Data) async throws -> String {
        var batch = MirzaApi.BatchTiming()
        batch.pollEvery = 0.01
        batch.longestWait = longestWait
        return { [batch] pcm in
            try await api.transcribeWholeAudio(pcm: pcm, attemptId: "d-1", appVersion: "0.1.0", timing: batch)
        }
    }

    private func run(
        _ sockets: Sockets,
        audio: AsyncStream<Data>,
        events: Events = Events(),
        wholeAudio: (@Sendable (Data) async throws -> String)? = nil
    ) async -> DictationOutcome {
        await Dictation.run(
            makeSocket: { sockets.next() },
            configJSON: config,
            audio: audio,
            timing: timing(),
            wholeAudio: wholeAudio,
            onEvent: { events.add($0) }
        )
    }

    /// A link that hears the start of the sentence and then breaks.
    private func breakingSocket() -> FakeSocket {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            guard case .binary = sent else { return }
            socket.push(text: #"{"type":"final","text":"سلام "}"#)
            socket.push(text: #"{"type":"partial","text":"دن"}"#)
            socket.fail(.transport(.cut, detail: "url error -1005"))
        }
        return socket
    }

    /// A link that works to the end.
    private func goodSocket(_ text: String = "سلام دنیا، خوبی؟") -> FakeSocket {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if sent == .text(LiveProtocol.endMessage) {
                socket.push(text: #"{"type":"final","text":"\#(text)"}"#)
                socket.push(text: #"{"type":"finished","task_uid":"task-2"}"#)
            }
        }
        return socket
    }

    func testAHealthyLinkNeedsNoRecovery() async {
        let sockets = Sockets([goodSocket()])
        let events = Events()
        let outcome = await run(sockets, audio: microphone([4000], stop: true).0, events: events)
        XCTAssertEqual(outcome.text, "سلام دنیا، خوبی؟")
        XCTAssertEqual(outcome.taskUid, "task-2")
        XCTAssertNil(outcome.failure)
        XCTAssertNil(outcome.notice)
        XCTAssertTrue(outcome.mayCleanUp)
        XCTAssertEqual(outcome.reconnects, 0)
        XCTAssertEqual(outcome.wholeAudio, .notUsed)
        XCTAssertEqual(outcome.audioBytes, 4000)
        XCTAssertEqual(sockets.count, 1)
        XCTAssertEqual(events.recovery, [])
        XCTAssertEqual(events.all.first, .opened)
        XCTAssertEqual(outcome.logLine, "ok=true audio_ms=125 text_chars=16 reconnects=0 whole_audio=not_used")
    }

    func testALinkThatDropsOnceIsReplacedAndGetsTheWholeRecording() async {
        let second = goodSocket()
        let sockets = Sockets([breakingSocket(), second])
        let events = Events()
        let (audio, feed) = microphone([4000])
        async let running = run(sockets, audio: audio, events: events)

        // The user is still speaking when the link breaks.
        await wait("a new link") { events.recovery == [.reconnecting(1)] && second.sent.contains(.binary(4000)) }
        // The words of the broken link stay on the screen until the new link has its own.
        XCTAssertEqual(events.all.last { if case .live = $0 { return true } else { return false } }, .live("سلام دن"))
        feed.yield(Data(count: 6000))
        feed.finish()
        let outcome = await running

        XCTAssertEqual(outcome.text, "سلام دنیا، خوبی؟")
        XCTAssertNil(outcome.failure)
        XCTAssertNil(outcome.notice)
        XCTAssertEqual(outcome.reconnects, 1)
        XCTAssertEqual(outcome.wholeAudio, .notUsed)
        XCTAssertEqual(outcome.taskUid, "task-2")
        XCTAssertEqual(outcome.audioBytes, 10000)
        XCTAssertEqual(sockets.count, 2)
        // The new link: the same config (the same attempt id, so one charge), the recording
        // so far again, what came after, and the end.
        XCTAssertEqual(second.sent, [.text(config), .binary(4000), .binary(6000), .text(LiveProtocol.endMessage)])
    }

    func testAfterFourBrokenLinksTheRecordingIsSentAsOneFile() async {
        // The first link and three new ones all fail; then the recording goes on without a link.
        let sockets = Sockets([breakingSocket()])
        let events = Events()
        let api = api([#"{"task_status":"processing"}"#, #"{"task_status":"completed","result":" سلام دنیا، خوبی؟ "}"#])
        let (audio, feed) = microphone([8000])
        async let running = run(sockets, audio: audio, events: events, wholeAudio: wholeAudio(api))

        await wait("recording without a link") { events.recovery.last == .recordingWithoutLink }
        XCTAssertEqual(events.recovery, [.reconnecting(1), .reconnecting(2), .reconnecting(3), .recordingWithoutLink])
        XCTAssertEqual(sockets.count, 4)
        // What is said after the last link is in the file too.
        feed.yield(Data(count: 24000))
        feed.finish()
        let outcome = await running

        XCTAssertEqual(outcome.text, "سلام دنیا، خوبی؟")
        XCTAssertEqual(outcome.wholeAudio, .succeeded)
        XCTAssertNil(outcome.failure)
        XCTAssertNil(outcome.notice)
        XCTAssertTrue(outcome.mayCleanUp)
        XCTAssertNil(outcome.taskUid)
        XCTAssertEqual(outcome.reconnects, 3)
        XCTAssertEqual(outcome.audioBytes, 32000)
        XCTAssertEqual(events.recovery.last, .sendingWholeAudio)

        let asked = MockURLProtocol.asked
        XCTAssertEqual(asked.map(\.url), [
            "https://api.example/api/media/v1/f/upload",
            "https://api.example/api/ai/v1/transcribes",
            "https://api.example/api/ai/v1/transcribes/t-1",
            "https://api.example/api/ai/v1/transcribes/t-1",
        ])
        XCTAssertEqual(asked.map(\.method), ["POST", "POST", "GET", "GET"])
        XCTAssertTrue(asked.allSatisfy { $0.headers["Authorization"] == "Bearer access-1" })
        // The upload: one multipart part named "file", a WAV of the whole recording.
        XCTAssertTrue(asked[0].headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=") == true)
        XCTAssertTrue(asked[0].body.contains(#"Content-Disposition: form-data; name="file"; filename="dictation.wav""#))
        XCTAssertTrue(asked[0].body.contains("Content-Type: audio/wav\r\n\r\nRIFF"))
        XCTAssertGreaterThan(asked[0].bodyBytes, 32000 + 44)
        XCTAssertLessThan(asked[0].bodyBytes, 32000 + 44 + 300)
        XCTAssertEqual(json(asked[1].body), [
            "file_url": "https://api.example/api/media/v1/f/m-1",
            "audio_duration_seconds": 1.0,
            "meta_data": ["source": "ios", "app_version": "0.1.0", "attempt_id": "d-1"],
        ])
    }

    func testAOneFileSendThatTimesOutKeepsTheWordsAlreadyHeard() async {
        let sockets = Sockets([breakingSocket()])
        let api = api([], everAfter: #"{"task_status":"processing"}"#)
        let (audio, feed) = microphone([8000])
        async let running = run(sockets, audio: audio, wholeAudio: wholeAudio(api, longestWait: 0.05))
        await wait("links used up") { sockets.count == 4 }
        feed.yield(Data(count: 24000))
        feed.finish()
        let outcome = await running

        // Nothing of the partial text is lost, and the user is told the end may be missing.
        XCTAssertEqual(outcome.text, "سلام دن")
        XCTAssertEqual(outcome.wholeAudio, .failed)
        XCTAssertEqual(outcome.failure, .slow)
        XCTAssertEqual(outcome.notice, "ارتباط کند بود؛ شاید آخر متن جا افتاده باشد.")
        XCTAssertFalse(outcome.mayCleanUp)
        XCTAssertEqual(outcome.logLine, "ok=false audio_ms=1000 text_chars=7 reconnects=3 whole_audio=failed failure=slow detail=transcribe task not done in time")
        XCTAssertGreaterThan(MockURLProtocol.asked.count, 3)
    }

    func testAOneFileSendThatTimesOutWithNoWordsSaysSo() async {
        // No link ever opened, so no words were heard.
        let sockets = Sockets([])
        let api = api([], everAfter: #"{"task_status":"processing"}"#)
        let outcome = await run(sockets, audio: microphone([32000], stop: true).0, wholeAudio: wholeAudio(api, longestWait: 0.05))
        XCTAssertEqual(outcome.text, "")
        XCTAssertEqual(outcome.wholeAudio, .failed)
        XCTAssertEqual(outcome.notice, "ارسال صدا نشد. رونویسی طول کشید؛ دوباره امتحان کنید.")
    }

    func testAFailedUploadIsNamedForTheUser() async {
        let sockets = Sockets([])
        let http = MockURLProtocol.http([.failure(.notConnectedToInternet)])
        let api = MirzaApi(http: http, apiBase: "https://api.example", mediaBase: "https://api.example/m", token: { .success("a") })
        let outcome = await run(sockets, audio: microphone([32000], stop: true).0, wholeAudio: wholeAudio(api))
        XCTAssertEqual(outcome.failure, .noInternet)
        XCTAssertEqual(outcome.notice, "ارسال صدا نشد. اینترنت وصل نیست؛ وقتی وصل شد دوباره امتحان کنید.")
    }

    func testALinkLostAfterTheUserStoppedGoesStraightToTheFile() async {
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if sent == .text(LiveProtocol.endMessage) { socket.fail(.transport(.cut, detail: "url error -1005")) }
        }
        let sockets = Sockets([socket])
        let events = Events()
        let outcome = await run(sockets, audio: microphone([32000], stop: true).0, events: events) { pcm in
            XCTAssertEqual(pcm.count, 32000)
            return "متن کامل"
        }
        XCTAssertEqual(outcome.text, "متن کامل")
        XCTAssertEqual(outcome.reconnects, 0)
        XCTAssertEqual(outcome.wholeAudio, .succeeded)
        XCTAssertEqual(sockets.count, 1)
        XCTAssertEqual(events.recovery, [.sendingWholeAudio])
    }

    func testWithoutFinishedTheRecordingIsSentWhole() async {
        // The server never says it has all the audio: the text so far may stop mid-sentence.
        let socket = FakeSocket()
        socket.onSend = { sent, socket in
            if case .binary = sent { socket.push(text: #"{"type":"partial","text":"نیمه"}"#) }
        }
        var outcome = await run(Sockets([socket]), audio: microphone([32000], stop: true).0) { _ in "متن کامل" }
        XCTAssertEqual(outcome.text, "متن کامل")
        XCTAssertEqual(outcome.wholeAudio, .succeeded)

        // Too short to hold words: what the link gave is used.
        let short = FakeSocket()
        short.onSend = socket.onSend
        outcome = await run(Sockets([short]), audio: microphone([4000], stop: true).0) { _ in "متن کامل" }
        XCTAssertEqual(outcome.text, "نیمه")
        XCTAssertEqual(outcome.wholeAudio, .notUsed)
        XCTAssertNil(outcome.notice)
    }

    func testARefusalIsNotTriedAgain() async {
        for (code, failure) in [(4401, Failure.signedOut), (4402, .noCredit), (4403, .notAllowed)] {
            let socket = FakeSocket()
            socket.push(text: #"{"type":"final","text":"متن"}"#)
            socket.push(.close(code: code))
            let sockets = Sockets([socket])
            let (audio, feed) = microphone([32000])
            let outcome = await run(sockets, audio: audio) { _ in
                XCTFail("a refused dictation is not sent as a file")
                return ""
            }
            feed.finish()
            XCTAssertEqual(outcome.failure, failure)
            XCTAssertEqual(outcome.text, "متن")
            XCTAssertEqual(sockets.count, 1)
            XCTAssertEqual(outcome.reconnects, 0)
            XCTAssertFalse(outcome.mayCleanUp)
        }
        XCTAssertTrue(Dictation.mayRetry(.cut) && Dictation.mayRetry(.noInternet) && Dictation.mayRetry(.slow) && Dictation.mayRetry(.serverDown))
        XCTAssertFalse(Dictation.mayRetry(.subscriptionExhausted) || Dictation.mayRetry(.sessionOver) || Dictation.mayRetry(.unknown))
    }

    func testWithoutASignInNothingIsTried() async {
        let made = Sockets([])
        let outcome = await Dictation.run(
            makeSocket: { _ = made.next(); return .failure(.signedOut) },
            configJSON: config,
            audio: microphone([32000], stop: true).0,
            timing: timing(),
            wholeAudio: { _ in "x" },
            onEvent: { _ in }
        )
        XCTAssertEqual(outcome.failure, .signedOut)
        XCTAssertEqual(outcome.notice, "دیکته انجام نشد. از حساب میرزا بیرون آمده‌اید؛ دوباره وارد شوید.")
        XCTAssertEqual(made.count, 1)
    }

    func testTheNoticeOfAnOutcome() {
        var outcome = DictationOutcome()
        XCTAssertEqual(outcome.notice, "صدایی شنیده نشد")
        outcome.text = "متن"
        XCTAssertNil(outcome.notice)
        // A cut with words: they are inserted and nothing is said; a refusal is always said.
        outcome.failure = .cut
        XCTAssertNil(outcome.notice)
        outcome.failure = .noCredit
        XCTAssertEqual(outcome.notice, "دیکته انجام نشد. اعتبار حساب میرزا تمام شده است.")
        outcome.text = ""
        outcome.failure = .cut
        XCTAssertEqual(outcome.notice, Failure.cut.dictationMessage)
    }

    func testTheKeptRecordingStopsAtTenMinutes() async {
        // Eleven minutes of audio and no link: the file holds the first ten.
        let (audio, feed) = microphone()
        for _ in 0..<11 { feed.yield(Data(count: 60 * LiveProtocol.bytesPerSecond)) }
        feed.finish()
        let sent = Events()
        let outcome = await run(Sockets([]), audio: audio) { pcm in
            sent.add(.live("\(pcm.count)"))
            return "متن"
        }
        XCTAssertEqual(sent.all, [.live("\(Dictation.keptLimitBytes)")])
        XCTAssertEqual(Dictation.keptLimitBytes, 600 * 32000)
        XCTAssertEqual(outcome.audioBytes, 660 * 32000)
        XCTAssertEqual(outcome.text, "متن")
    }

    // MARK: the one-file request on its own

    func testTheWAVHeader() {
        let file = wavFile(pcm: Data([1, 2, 3, 4]))
        XCTAssertEqual(file.count, 48)
        XCTAssertEqual(String(decoding: file[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(Array(file[4..<8]), [40, 0, 0, 0])
        XCTAssertEqual(String(decoding: file[8..<16], as: UTF8.self), "WAVEfmt ")
        // PCM, one channel, 16000 Hz, 32000 bytes a second, 2 bytes a frame, 16 bits.
        XCTAssertEqual(Array(file[16..<36]), [16, 0, 0, 0, 1, 0, 1, 0, 0x80, 0x3E, 0, 0, 0x00, 0x7D, 0, 0, 2, 0, 16, 0])
        XCTAssertEqual(String(decoding: file[36..<40], as: UTF8.self), "data")
        XCTAssertEqual(Array(file[40..<48]), [4, 0, 0, 0, 1, 2, 3, 4])
    }

    func testTheUploadAnswerMayCarryTheAddress() async throws {
        let http = MockURLProtocol.http([
            .response(200, #"{"url":"https://media.example/x.wav","uid":"m-1"}"#),
            .response(200, #"{"uid":"t-1"}"#),
            .response(200, #"{"task_status":"done","result":"متن"}"#),
        ])
        let api = MirzaApi(http: http, apiBase: "https://api.example", mediaBase: "https://api.example/m", token: { .success("a") })
        let text = try await api.transcribeWholeAudio(pcm: Data(count: 32000), attemptId: "d-1", appVersion: "0.1.0")
        XCTAssertEqual(text, "متن")
        XCTAssertEqual(json(MockURLProtocol.asked[1].body)["file_url"] as? String, "https://media.example/x.wav")
    }

    func testAFailedTaskIsAnError() async {
        for (answer, why) in [
            (#"{"task_status":"error","failure_detail":"provider timeout"}"#, Failure.unknown.whyFa),
            (#"{"task_status":"failed","failure_detail":"فایل صدا خوانده نشد."}"#, "فایل صدا خوانده نشد."),
        ] {
            let api = api([answer])
            do {
                _ = try await api.transcribeWholeAudio(pcm: Data(count: 32000), attemptId: "d-1", appVersion: "0.1.0")
                XCTFail("no error")
            } catch {
                XCTAssertEqual((error as? ApiError)?.why, why)
            }
        }
    }
}

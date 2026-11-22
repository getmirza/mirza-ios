import MirzaCore
import XCTest
@testable import MirzaKeyboard

/// The app's side of a dictation, from the keyboard's command file to the text the
/// keyboard inserts, with a fake microphone, a fake socket and a fake server.
@MainActor
final class SessionControllerTests: XCTestCase {
    private var directory: URL!
    private var store: SharedStore!
    private var defaults: UserDefaults!
    private var microphone: FakeMicrophone!
    private var server: FakeServer!
    private var texts: [String] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mirza-\(UUID().uuidString)")
        store = SharedStore(directory: directory)
        let name = "tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)
        defaults.removePersistentDomain(forName: name)
        microphone = FakeMicrophone()
        server = FakeServer()
        texts = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func controller(token: Result<String, TokenError> = .success("access-1")) -> SessionController {
        let defaults = defaults!
        let server = server!
        let controller = SessionController(dependencies: .init(
            microphone: microphone,
            store: store,
            settings: { AppSettings(defaults: defaults) },
            accessToken: { token },
            api: MirzaApi(http: server, apiBase: "https://api.example", token: { token }),
            makeSocket: { _, token in server.socket(token: token) }
        ))
        controller.onText = { [weak self] _, text in self?.texts.append(text) }
        return controller
    }

    private func keyboardSends(_ action: KeyboardCommand.Action, id: String, to controller: SessionController, at: Date = Date()) {
        store.write(command: KeyboardCommand(id: id, action: action, at: at))
        controller.readCommand()
    }

    private func wait(_ what: String, until condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// One dictation: start, some audio, stop, and the wait for its end.
    private func dictate(id: String, with controller: SessionController) async {
        keyboardSends(.start, id: id, to: controller)
        await wait("recording") { controller.phase == .recording }
        microphone.onAudio?(Data(count: 6400))
        keyboardSends(.stop, id: id, to: controller)
        await wait("finished") { controller.phase == .idle }
    }

    func testNothingRunsBeforeTheSessionIsOn() {
        let controller = controller()
        XCTAssertFalse(store.readState().isSessionAlive(now: Date()))
        keyboardSends(.start, id: "d-1", to: controller)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(microphone.running)
    }

    func testTheSessionNeedsTheMicrophone() async {
        microphone.allowed = false
        let controller = controller()
        let started = await controller.start()
        XCTAssertFalse(started)
        XCTAssertFalse(controller.active)
        XCTAssertNotNil(controller.message)
        XCTAssertFalse(store.readState().sessionActive)
    }

    func testADictationFromTheKeyboardsCommandToTheInsertedText() async {
        defaults.set("persian", forKey: AppSettings.languagesKey)
        let controller = controller()
        let started = await controller.start()
        XCTAssertTrue(started)
        XCTAssertTrue(microphone.running)
        XCTAssertTrue(store.readState().isSessionAlive(now: Date()))
        XCTAssertEqual(MicAction.decide(hasFullAccess: true, state: store.readState(), now: Date()), .start)

        keyboardSends(.start, id: "d-1", to: controller)
        // The keyboard sees at once that the app heard it.
        XCTAssertEqual(store.readState().dictationId, "d-1")
        XCTAssertEqual(store.readState().phase, .connecting)
        await wait("recording") { controller.phase == .recording }
        XCTAssertEqual(MicAction.decide(hasFullAccess: true, state: store.readState(), now: Date()), .stop)

        microphone.onAudio?(Data(count: 6400))
        await wait("the words so far") { self.store.readState().live == "سلام دن" }

        keyboardSends(.stop, id: "d-1", to: controller)
        await wait("finished") { controller.phase == .idle }

        // The server's cleanup (fast, the default) is what gets inserted.
        let state = store.readState()
        XCTAssertEqual(state.result?.id, "d-1")
        XCTAssertEqual(state.result?.text, "سلام، دنیا.")
        XCTAssertEqual(state.resultToInsert(lastInsertedId: nil, now: Date())?.text, "سلام، دنیا.")
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.live, "")
        XCTAssertTrue(state.isSessionAlive(now: Date()))
        XCTAssertEqual(texts, ["سلام، دنیا."])

        // What went to the server: the token, the config with the dictation's id, the audio, the end.
        XCTAssertEqual(server.tokens, ["access-1"])
        let config = try? JSONSerialization.jsonObject(with: Data(server.sentTexts[0].utf8)) as? [String: Any]
        XCTAssertEqual(config?["attempt_id"] as? String, "d-1")
        XCTAssertEqual(config?["purpose"] as? String, "dictation")
        XCTAssertEqual(config?["language_hints"] as? [String], ["fa"])
        XCTAssertEqual(server.audioBytes, 6400)
        XCTAssertEqual(server.sentTexts.last, LiveProtocol.endMessage)
        XCTAssertEqual(server.cleanups.count, 1)
        XCTAssertEqual(server.cleanups[0]["text"] as? String, "سلام دنیا.")
        XCTAssertEqual(server.cleanups[0]["mode"] as? String, "speed")
        XCTAssertEqual(server.cleanups[0]["transcribe_task_uid"] as? String, "task-1")
    }

    func testWithCleanupOffTheRawTextIsInserted() async {
        defaults.set("off", forKey: AppSettings.cleanupKey)
        let controller = controller()
        _ = await controller.start()
        await dictate(id: "d-1", with: controller)
        XCTAssertEqual(store.readState().result?.text, "سلام دنیا.")
        XCTAssertEqual(server.cleanups.count, 0)
        XCTAssertNil(store.readState().notice)
    }

    func testAFailedCleanupInsertsTheRawTextAndSaysSo() async {
        server.cleanupStatus = 503
        let controller = controller()
        _ = await controller.start()
        await dictate(id: "d-1", with: controller)
        XCTAssertEqual(store.readState().result?.text, "سلام دنیا.")
        XCTAssertEqual(
            store.readState().notice?.text,
            "بازنویسی نشد و متن خام درج شد. سرور میرزا الان جواب نمی‌دهد؛ چند دقیقهٔ دیگر دوباره امتحان کنید."
        )
        XCTAssertEqual(texts, ["سلام دنیا."])
    }

    func testWithoutASignInTheKeyboardIsToldToSignIn() async {
        let controller = controller(token: .failure(.signedOut))
        _ = await controller.start()
        keyboardSends(.start, id: "d-1", to: controller)
        await wait("finished") { controller.phase == .idle && self.store.readState().notice != nil }
        XCTAssertNil(store.readState().result)
        XCTAssertEqual(store.readState().notice?.text, "دیکته انجام نشد. از حساب میرزا بیرون آمده‌اید؛ دوباره وارد شوید.")
        XCTAssertEqual(server.tokens, [])
    }

    func testNoCreditKeepsTheWordsAndTellsTheUser() async {
        defaults.set("off", forKey: AppSettings.cleanupKey)
        server.refusal = #"{"type":"error","error_code":"insufficient_quota","detail":"Insufficient funds"}"#
        let controller = controller()
        _ = await controller.start()
        keyboardSends(.start, id: "d-1", to: controller)
        await wait("recording") { controller.phase == .recording }
        microphone.onAudio?(Data(count: 6400))
        await wait("finished") { controller.phase == .idle }
        XCTAssertEqual(store.readState().result?.text, "سلام دن")
        XCTAssertEqual(store.readState().notice?.text, "دیکته انجام نشد. اعتبار حساب میرزا تمام شده است.")
    }

    func testWhereTheDictationIsPaidFromIsSaidOnce() async {
        defaults.set("off", forKey: AppSettings.cleanupKey)
        server.billing = #"{"type":"session","billing":"subscription","seconds_left":3540}"#
        let controller = controller()
        _ = await controller.start()
        await dictate(id: "d-1", with: controller)
        XCTAssertEqual(store.readState().notice?.text, "این دیکته از بستهٔ دیکتهٔ شما کم می‌شود؛ ۵۹ دقیقه مانده.")
        await dictate(id: "d-2", with: controller)
        // The second dictation is paid the same way: nothing is said again.
        XCTAssertNil(store.readState().notice)
        XCTAssertNil(controller.message)
        XCTAssertEqual(store.readState().result?.id, "d-2")
    }

    func testWithNoLinkTheRecordingIsSentAsOneFileAndInserted() async {
        defaults.set("off", forKey: AppSettings.cleanupKey)
        server.offline = true
        let controller = controller()
        _ = await controller.start()
        keyboardSends(.start, id: "d-1", to: controller)
        // Four links fail; the recording goes on and the keyboard is told.
        await wait("recording without a link") { self.store.readState().notice != nil }
        XCTAssertEqual(store.readState().notice?.text, "ارتباط قطع شد؛ ضبط ادامه دارد.")
        XCTAssertEqual(store.readState().phase, .recording)
        XCTAssertEqual(server.tokens.count, 4)
        microphone.onAudio?(Data(count: 32000))
        keyboardSends(.stop, id: "d-1", to: controller)
        await wait("finished") { controller.phase == .idle }

        XCTAssertEqual(store.readState().result?.text, "متن از فایل")
        XCTAssertEqual(texts, ["متن از فایل"])
        XCTAssertEqual(server.uploads, [32000 + 44])
        XCTAssertEqual(server.transcribes.count, 1)
        XCTAssertEqual((server.transcribes[0]["meta_data"] as? [String: Any])?["attempt_id"] as? String, "d-1")
        XCTAssertEqual((server.transcribes[0]["meta_data"] as? [String: Any])?["source"] as? String, "ios")
        XCTAssertEqual(server.transcribes[0]["audio_duration_seconds"] as? Double, 1)
    }

    func testAnOldOrRepeatedCommandIsNotObeyed() async {
        let controller = controller()
        _ = await controller.start()
        keyboardSends(.start, id: "d-old", to: controller, at: Date().addingTimeInterval(-30))
        XCTAssertEqual(controller.phase, .idle)

        defaults.set("off", forKey: AppSettings.cleanupKey)
        await dictate(id: "d-1", with: controller)
        // The same stop read again (the heartbeat reads the file too) starts nothing.
        controller.readCommand()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(server.tokens.count, 1)
    }

    func testACommandFromBeforeTheAppWasOpenedIsForgotten() async {
        let controller = controller()
        store.write(command: KeyboardCommand(id: "d-1", action: .start, at: Date()))
        controller.forgetCommand()
        _ = await controller.start()
        controller.readCommand()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testTurningTheSessionOffStopsTheMicrophoneAndTellsTheKeyboard() async {
        let controller = controller()
        _ = await controller.start()
        controller.stop()
        XCTAssertFalse(microphone.running)
        XCTAssertFalse(controller.active)
        XCTAssertEqual(MicAction.decide(hasFullAccess: true, state: store.readState(), now: Date()), .openApp)
        keyboardSends(.start, id: "d-1", to: controller)
        XCTAssertEqual(controller.phase, .idle)
    }
}

final class FakeMicrophone: Microphone {
    var onAudio: ((Data) -> Void)?
    var allowed = true
    private(set) var running = false

    func requestPermission() async -> Bool { allowed }
    func start() throws { running = true }
    func stop() { running = false }
}

/// The Mirza service as the app sees it: the live socket and the cleanup request.
final class FakeServer: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var record = (tokens: [String](), texts: [String](), audio: 0, cleanups: [[String: Any]](), uploads: [Int](), transcribes: [[String: Any]]())

    /// No live link can be opened; the plain requests still work.
    var offline = false

    /// Sent as soon as the config arrives.
    var billing: String?
    /// Sent instead of going on, after the first audio.
    var refusal: String?
    var cleanupStatus = 200

    var tokens: [String] { locked { record.tokens } }
    var sentTexts: [String] { locked { record.texts } }
    var audioBytes: Int { locked { record.audio } }
    var cleanups: [[String: Any]] { locked { record.cleanups } }
    /// The sizes of the WAV files uploaded.
    var uploads: [Int] { locked { record.uploads } }
    var transcribes: [[String: Any]] { locked { record.transcribes } }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    func socket(token: String) -> LiveSocket {
        locked { record.tokens.append(token) }
        return Socket(server: self)
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let path = request.url?.path ?? ""
        let sent = request.httpBody ?? Data()
        let body = (try? JSONSerialization.jsonObject(with: sent)) as? [String: Any] ?? [:]
        func answer(_ json: String) -> HTTPResponse { HTTPResponse(status: 200, body: Data(json.utf8)) }
        if path.hasSuffix("/f/upload") {
            // The file is between the part's blank line and the closing boundary.
            let start = sent.range(of: Data("\r\n\r\n".utf8))?.upperBound ?? sent.startIndex
            let end = sent.range(of: Data("\r\n--".utf8), options: .backwards)?.lowerBound ?? sent.endIndex
            locked { record.uploads.append(end - start) }
            return answer(#"{"uid":"m-1"}"#)
        }
        if path.hasSuffix("/transcribes") {
            locked { record.transcribes.append(body) }
            return answer(#"{"uid":"t-1"}"#)
        }
        if path.hasSuffix("/transcribes/t-1") {
            return answer(#"{"task_status":"completed","result":"متن از فایل"}"#)
        }
        locked { record.cleanups.append(body) }
        return HTTPResponse(status: cleanupStatus, body: Data(#"{"text":"سلام، دنیا.","uid":"p-1"}"#.utf8))
    }

    private final class Socket: LiveSocket, @unchecked Sendable {
        private let server: FakeServer
        private let lock = NSLock()
        private var incoming: [SocketFrame?] = []
        private var waiting: CheckedContinuation<SocketFrame?, Never>?
        private var closed = false

        init(server: FakeServer) {
            self.server = server
        }

        private func push(_ raw: String) { deliver(.text(raw)) }

        private func deliver(_ frame: SocketFrame?) {
            lock.lock()
            if let waiting {
                self.waiting = nil
                lock.unlock()
                waiting.resume(returning: frame)
            } else {
                incoming.append(frame)
                lock.unlock()
            }
        }

        func open() async throws {
            if server.offline { throw SocketError.transport(.noInternet, detail: "offline") }
        }

        func send(text: String) async throws {
            server.locked { server.record.texts.append(text) }
            if text == LiveProtocol.endMessage {
                push(#"{"type":"final","text":"سلام دنیا. "}"#)
                push(#"{"type":"finished","task_uid":"task-1"}"#)
            } else if let billing = server.billing {
                push(billing)
            }
        }

        func send(binary: Data) async throws {
            server.locked { server.record.audio += binary.count }
            push(#"{"type":"partial","text":"سلام دن"}"#)
            if let refusal = server.refusal {
                push(refusal)
                deliver(.close(code: 4402))
            }
        }

        func receive() async throws -> SocketFrame? {
            await withCheckedContinuation { continuation in
                lock.lock()
                if !incoming.isEmpty {
                    let frame = incoming.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: frame)
                } else if closed {
                    lock.unlock()
                    continuation.resume(returning: nil)
                } else {
                    waiting = continuation
                    lock.unlock()
                }
            }
        }

        func close() {
            lock.lock()
            closed = true
            let waiting = self.waiting
            self.waiting = nil
            lock.unlock()
            waiting?.resume(returning: nil)
        }
    }
}

import XCTest
@testable import MirzaCore

final class SharedStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mirza-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func state(active: Bool = true, heartbeatAgo: TimeInterval = 1, phase: DictationPhase = .idle) -> SharedState {
        var state = SharedState()
        state.sessionActive = active
        state.heartbeat = now.addingTimeInterval(-heartbeatAgo)
        state.phase = phase
        return state
    }

    func testASessionIsAliveOnlyWithAFreshHeartbeat() {
        XCTAssertTrue(state().isSessionAlive(now: now))
        // The app was stopped without saying so: the file still says "active".
        XCTAssertFalse(state(heartbeatAgo: 7).isSessionAlive(now: now))
        XCTAssertFalse(state(active: false).isSessionAlive(now: now))
        XCTAssertFalse(SharedState().isSessionAlive(now: now))
    }

    func testWhatTheMicrophoneKeyDoes() {
        func action(_ state: SharedState, fullAccess: Bool = true) -> MicAction {
            MicAction.decide(hasFullAccess: fullAccess, state: state, now: now)
        }
        XCTAssertEqual(action(state(), fullAccess: false), .needFullAccess)
        XCTAssertEqual(action(SharedState()), .openApp)
        XCTAssertEqual(action(state(heartbeatAgo: 30, phase: .recording)), .openApp)
        XCTAssertEqual(action(state()), .start)
        XCTAssertEqual(action(state(phase: .connecting)), .stop)
        XCTAssertEqual(action(state(phase: .recording)), .stop)
        XCTAssertEqual(action(state(phase: .finishing)), .wait)
        XCTAssertEqual(action(state(phase: .cleaning)), .wait)
    }

    func testAResultIsInsertedOnceAndOnlyWhileNew() {
        var state = state()
        XCTAssertNil(state.resultToInsert(lastInsertedId: nil, now: now))
        state.result = DictationResult(id: "d-1", text: "سلام", at: now.addingTimeInterval(-2))
        XCTAssertEqual(state.resultToInsert(lastInsertedId: nil, now: now)?.text, "سلام")
        XCTAssertEqual(state.resultToInsert(lastInsertedId: "d-0", now: now)?.id, "d-1")
        XCTAssertNil(state.resultToInsert(lastInsertedId: "d-1", now: now))
        // The user has left that text field long ago.
        XCTAssertNil(state.resultToInsert(lastInsertedId: nil, now: now.addingTimeInterval(120)))
        state.result = DictationResult(id: "d-2", text: "", at: now)
        XCTAssertNil(state.resultToInsert(lastInsertedId: nil, now: now))
    }

    func testTheKeyboardLine() {
        XCTAssertEqual(SharedState().keyboardLine(now: now), "برای دیکته روی میکروفون بزنید")
        XCTAssertEqual(state().keyboardLine(now: now), "آمادهٔ دیکته؛ روی میکروفون بزنید")
        var recording = state(phase: .recording)
        XCTAssertEqual(recording.keyboardLine(now: now), "بگویید؛ می‌شنوم…")
        recording.live = "سلام دن"
        XCTAssertEqual(recording.keyboardLine(now: now), "سلام دن")
        XCTAssertEqual(state(phase: .cleaning).keyboardLine(now: now), "در حال مرتب کردن متن…")

        // A notice (where the dictation is paid from, why it failed) shows for a few seconds.
        var noticed = state(phase: .recording)
        noticed.notice = SharedNotice(text: "پیام", at: now.addingTimeInterval(-3))
        XCTAssertEqual(noticed.keyboardLine(now: now), "پیام")
        noticed.notice = SharedNotice(text: "پیام", at: now.addingTimeInterval(-10))
        XCTAssertEqual(noticed.keyboardLine(now: now), "بگویید؛ می‌شنوم…")
    }

    func testStateAndCommandsCrossTheSharedFolder() {
        let app = SharedStore(directory: directory)
        let keyboard = SharedStore(directory: directory)
        // Nothing written yet: no session, no command.
        XCTAssertEqual(keyboard.readState(), SharedState())
        XCTAssertNil(app.readCommand())
        XCTAssertNil(keyboard.lastInsertedId)

        var state = state(phase: .recording)
        state.dictationId = "d-1"
        state.live = "سلام"
        state.result = DictationResult(id: "d-0", text: "قبلی", at: now)
        state.notice = SharedNotice(text: "پیام", at: now)
        XCTAssertTrue(app.write(state: state))
        XCTAssertEqual(keyboard.readState(), state)

        let command = KeyboardCommand(id: "d-2", action: .start, at: now)
        XCTAssertTrue(keyboard.write(command: command))
        XCTAssertEqual(app.readCommand(), command)

        keyboard.lastInsertedId = "d-0"
        XCTAssertEqual(SharedStore(directory: directory).lastInsertedId, "d-0")
    }

    func testADamagedFileGivesNoSession() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: directory.appendingPathComponent("state.json"))
        try Data("{not json".utf8).write(to: directory.appendingPathComponent("command.json"))
        let store = SharedStore(directory: directory)
        XCTAssertEqual(store.readState(), SharedState())
        XCTAssertNil(store.readCommand())
    }

    func testAnOldCommandIsNotObeyed() {
        let command = KeyboardCommand(id: "d-1", action: .start, at: now)
        XCTAssertTrue(command.isFresh(now: now.addingTimeInterval(1)))
        XCTAssertFalse(command.isFresh(now: now.addingTimeInterval(20)))
    }

    func testRecentWritingsKeepTheLastTenNewestFirst() {
        var recent = RecentDictations()
        for index in 1...12 {
            recent.add(id: "d-\(index)", text: "متن \(index)", at: now.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(recent.items.count, 10)
        XCTAssertEqual(recent.items.first?.id, "d-12")
        XCTAssertEqual(recent.items.last?.id, "d-3")
        // Empty text is not kept; the same dictation is not kept twice.
        recent.add(id: "d-13", text: "", at: now)
        recent.add(id: "d-12", text: "متن تازه", at: now)
        XCTAssertEqual(recent.items.count, 10)
        XCTAssertEqual(recent.items.first?.text, "متن تازه")

        let file = directory.appendingPathComponent("recent.json")
        recent.save(to: file)
        XCTAssertEqual(RecentDictations.load(from: file), recent)
        XCTAssertEqual(RecentDictations.load(from: directory.appendingPathComponent("none.json")), RecentDictations())
    }
}

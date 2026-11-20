import AVFoundation
import Foundation
import MirzaCore

/// Hands microphone blocks from the audio thread to the dictation that is running.
final class AudioRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var feed: AsyncStream<Data>.Continuation?

    func push(_ data: Data) {
        lock.lock()
        let feed = self.feed
        lock.unlock()
        feed?.yield(data)
    }

    /// Starts a dictation: the blocks from now on are its audio.
    func begin() -> AsyncStream<Data> {
        let (stream, feed) = AsyncStream<Data>.makeStream()
        lock.lock()
        let old = self.feed
        self.feed = feed
        lock.unlock()
        old?.finish()
        return stream
    }

    /// The user stopped: no more audio for the running dictation.
    func end() {
        lock.lock()
        let feed = self.feed
        self.feed = nil
        lock.unlock()
        feed?.finish()
    }
}

/// The dictation session: while it is on, the app keeps the microphone ready behind the
/// other app, and the keyboard's microphone key starts and stops dictations here.
///
/// The keyboard writes a command in the shared folder and posts a signal; this class does
/// the dictation and writes what the keyboard shows (the words so far, then the text).
@MainActor
final class SessionController: ObservableObject {
    struct Dependencies {
        var microphone: Microphone
        var store: SharedStore?
        var settings: () -> AppSettings
        var accessToken: @Sendable () async -> Result<String, TokenError>
        var api: MirzaApi
        var makeSocket: @Sendable (URL, String) -> LiveSocket
    }

    /// A dictation is stopped after this long, so a forgotten one does not run on and on.
    static let longestDictation: TimeInterval = 10 * 60

    /// A dictation gave text (its id, the text): the app keeps it in the recent writings.
    var onText: (String, String) -> Void = { _, _ in }
    var onDictationEnd: () -> Void = {}

    @Published private(set) var active = false
    @Published private(set) var phase = DictationPhase.idle
    /// The last thing to tell the user (why a dictation failed, where it is paid from).
    @Published private(set) var message: String?

    private let dependencies: Dependencies
    private let router = AudioRouter()
    private var state = SharedState()
    private var timer: Timer?
    private var commandObserver: SignalObserver?
    private var audioObservers: [NSObjectProtocol] = []
    private var lastActivity = Date()
    private var handledCommand: String?
    private var paidFrom = PaidFrom()

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        dependencies.microphone.onAudio = { [router] data in router.push(data) }
        // A session of an earlier run of the app is gone.
        publish()
    }

    // MARK: the session

    /// Turns the session on. False when the microphone cannot be used.
    @discardableResult
    func start() async -> Bool {
        lastActivity = Date()
        if active { return true }
        guard await dependencies.microphone.requestPermission() else {
            message = "میرزا اجازهٔ میکروفون ندارد. در تنظیمات آیفون، میکروفون را برای میرزا روشن کنید."
            EventLog.event("session_refused", "reason=microphone_permission")
            return false
        }
        do {
            try dependencies.microphone.start()
        } catch {
            message = Failure.noMicrophone.whyFa
            EventLog.event("session_refused", "reason=microphone_start")
            return false
        }
        active = true
        message = nil
        state.sessionActive = true
        watchAudio()
        commandObserver = SignalObserver(name: SharedSignal.command) { [weak self] in
            MainActor.assumeIsolated { self?.readCommand() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: SharedState.heartbeatEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        publish()
        EventLog.event("session_start")
        return true
    }

    func stop(reason: String = "user") {
        guard active else { return }
        active = false
        timer?.invalidate()
        timer = nil
        commandObserver = nil
        audioObservers.forEach { NotificationCenter.default.removeObserver($0) }
        audioObservers = []
        // A running dictation ends with the words it has.
        endDictation()
        dependencies.microphone.stop()
        state.sessionActive = false
        publish()
        EventLog.event("session_end", "reason=\(reason)")
    }

    private func tick() {
        let quiet = Date().timeIntervalSince(lastActivity)
        if phase == .idle, quiet > dependencies.settings().idleTimeout {
            stop(reason: "idle")
            return
        }
        if phase == .connecting || phase == .recording, quiet > SessionController.longestDictation {
            EventLog.event("dictation_stopped", "id=\(state.dictationId ?? "-") reason=too_long")
            endDictation()
        }
        // In case a signal was missed.
        readCommand()
        publish()
    }

    /// Another app took the microphone, or the audio route changed under the engine:
    /// the session cannot go on, and the keyboard opens the app for the next one.
    private func watchAudio() {
        let center = NotificationCenter.default
        audioObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                if began { MainActor.assumeIsolated { self?.stop(reason: "interrupted") } }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop(reason: "audio_route") }
            },
        ]
    }

    /// The keyboard opened the app because no session was on: its start command is not
    /// obeyed later, the user presses the microphone key again.
    func forgetCommand() {
        handledCommand = dependencies.store?.readCommand().map(key)
    }

    // MARK: commands from the keyboard

    private func key(_ command: KeyboardCommand) -> String { "\(command.id)/\(command.action.rawValue)" }

    /// Obeys a new command of the keyboard. Called on the keyboard's signal, and on each
    /// heartbeat in case a signal was missed.
    func readCommand() {
        guard active, let command = dependencies.store?.readCommand(), key(command) != handledCommand else { return }
        handledCommand = key(command)
        guard command.isFresh(now: Date()) else { return }
        switch command.action {
        case .start: beginDictation(id: command.id)
        case .stop: endDictation()
        }
    }

    // MARK: one dictation

    private func beginDictation(id: String) {
        guard active, phase == .idle else { return }
        lastActivity = Date()
        let audio = router.begin()
        state.dictationId = id
        state.live = ""
        state.notice = nil
        message = nil
        setPhase(.connecting)
        EventLog.event("dictation_start", "id=\(id)")
        Task { await run(id: id, audio: audio) }
    }

    private func endDictation() {
        guard phase == .connecting || phase == .recording else { return }
        router.end()
        setPhase(.finishing)
    }

    private func run(id: String, audio: AsyncStream<Data>) async {
        let settings = dependencies.settings()
        let accessToken = dependencies.accessToken
        let makeSocket = dependencies.makeSocket
        let api = dependencies.api
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

        let (events, eventFeed) = AsyncStream<DictationEvent>.makeStream()
        let showing = Task { [weak self] in
            for await event in events { self?.show(event, id: id) }
        }
        // The live link, new links when it breaks, and the recording as one file when no
        // link holds (see `Dictation` in MirzaCore).
        let outcome = await Dictation.run(
            makeSocket: {
                guard let url = URL(string: LiveProtocol.realtimeURL(apiBase: MirzaConfig.apiBase)) else { return .failure(.unknown) }
                switch await accessToken() {
                case .success(let token): return .success(makeSocket(url, token))
                case .failure(let error): return .failure(error.failure)
                }
            },
            configJSON: LiveProtocol.configJSON(languageHints: settings.languages.hints, attemptId: id),
            audio: audio,
            wholeAudio: { pcm in try await api.transcribeWholeAudio(pcm: pcm, attemptId: id, appVersion: appVersion) },
            onEvent: { eventFeed.yield($0) }
        )
        eventFeed.finish()
        await showing.value
        router.end()
        EventLog.event("dictation_end", "id=\(id) \(outcome.logLine)")

        var text = outcome.text
        var notice = outcome.notice
        if outcome.mayCleanUp, settings.cleanup != .off {
            setPhase(.cleaning)
            do {
                let cleaned = PersianText.cleanTranscript(
                    try await api.cleanup(text: text, mode: settings.cleanup, transcribeTaskUid: outcome.taskUid)
                )
                if !cleaned.isEmpty { text = cleaned }
                EventLog.event("cleanup_end", "id=\(id) ok=true mode=\(settings.cleanup.rawValue)")
            } catch {
                // Never lose what the user said: the raw text is inserted.
                let error = error as? ApiError ?? ApiError(failure: .unknown)
                notice = "بازنویسی نشد و متن خام درج شد. \(error.why)"
                EventLog.event("cleanup_end", "id=\(id) ok=false failure=\(error.failure.code) detail=\(error.detail)")
            }
        }
        finish(id: id, text: text, notice: notice)
    }

    private func show(_ event: DictationEvent, id: String) {
        switch event {
        case .session(.opened):
            if phase == .connecting { setPhase(.recording) }
        case .session(.live(let text)):
            state.live = text
            publish()
        case .session(.billing(let billing)):
            if let text = PaidFrom.notice(billing, lastPaidFrom: paidFrom.last) { say(text) }
            paidFrom.seen(billing)
        case .reconnecting(let attempt):
            EventLog.event("dictation_reconnect", "id=\(id) attempt=\(attempt)")
        case .recordingWithoutLink:
            EventLog.event("dictation_without_link", "id=\(id)")
            if phase == .connecting { setPhase(.recording) }
            say("ارتباط قطع شد؛ ضبط ادامه دارد.")
        case .sendingWholeAudio:
            EventLog.event("dictation_whole_audio", "id=\(id)")
            state.live = "در حال ارسال صدا…"
            publish()
        }
    }

    private func say(_ text: String) {
        message = text
        state.notice = SharedNotice(text: text, at: Date())
        publish()
    }

    private func finish(id: String, text: String, notice: String?) {
        if !text.isEmpty {
            state.result = DictationResult(id: id, text: text, at: Date())
            onText(id, text)
        }
        state.live = ""
        if let notice { say(notice) }
        lastActivity = Date()
        setPhase(.idle)
        onDictationEnd()
    }

    // MARK: what the keyboard sees

    private func setPhase(_ phase: DictationPhase) {
        self.phase = phase
        state.phase = phase
        publish()
    }

    private func publish() {
        state.heartbeat = Date()
        dependencies.store?.write(state: state)
        SignalObserver.post(SharedSignal.state)
    }
}

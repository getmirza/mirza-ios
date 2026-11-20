import Foundation

/// A whole dictation, as the Android keyboard does it: the live link, up to three new links
/// when it breaks while the user speaks (the new link gets the whole recording again), and
/// when the link cannot be kept, the recording sent as one file once the user stops.

/// What the keyboard may hear about besides the words.
public enum DictationEvent: Equatable, Sendable {
    case session(SessionEvent)
    /// The link broke and a new one is being opened; the number is which try this is.
    case reconnecting(Int)
    /// No link any more: the recording goes on and is sent as one file at the end.
    case recordingWithoutLink
    /// The whole recording is being sent.
    case sendingWholeAudio
}

public struct DictationOutcome: Equatable, Sendable {
    public enum WholeAudio: String, Equatable, Sendable {
        case notUsed = "not_used", succeeded, failed
    }

    /// The text to insert, without the recogniser's marks. On a failure: the words recognised so far.
    public var text = ""
    /// The server's id of the live transcription, for the cleanup request.
    public var taskUid: String?
    public var failure: Failure?
    /// The server's own Persian sentence about a failed whole-recording request.
    public var failureWhy: String?
    public var wholeAudio = WholeAudio.notUsed
    public var reconnects = 0
    /// Bytes of audio taken from the microphone.
    public var audioBytes = 0
    public var billing: String?
    /// Technical detail of the last failure, for the log.
    public var detail: String?

    public init() {}

    /// What the user is told, or `nil` when the text says it all.
    public var notice: String? {
        if wholeAudio == .failed {
            // The live link had already shown some words: they are inserted rather than nothing.
            if !text.isEmpty { return "ارتباط کند بود؛ شاید آخر متن جا افتاده باشد." }
            return "ارسال صدا نشد. \(failureWhy ?? (failure ?? .unknown).whyFa)"
        }
        if let failure {
            // What was recognised is still inserted; the reason is said when there is no
            // text, or when the user has to do something about the account.
            return text.isEmpty || failure.needsUserAction ? failure.dictationMessage : nil
        }
        return text.isEmpty ? Failure.noSpeech.dictationMessage : nil
    }

    /// The text is whole, so it is worth tidying up.
    public var mayCleanUp: Bool { failure == nil && !text.isEmpty }

    /// The `dictation_end` log line: sizes and names, never the text.
    public var logLine: String {
        var fields = [
            "ok=\(failure == nil)",
            "audio_ms=\(audioBytes * 1000 / LiveProtocol.bytesPerSecond)",
            "text_chars=\(text.count)",
            "reconnects=\(reconnects)",
            "whole_audio=\(wholeAudio.rawValue)",
        ]
        if let failure { fields.append("failure=\(failure.code)") }
        if let billing { fields.append("billing=\(billing)") }
        if let detail { fields.append("detail=\(detail)") }
        return fields.joined(separator: " ")
    }
}

public enum Dictation {
    /// New links allowed in one dictation before the recording is sent as one file.
    public static let maxReconnects = 3
    /// A recording longer than this is not sent again over a new link (about two minutes).
    public static let replayLimitBytes = 4 * 1024 * 1024
    /// The longest recording kept for the one-file send: ten minutes, the longest dictation.
    public static let keptLimitBytes = 10 * 60 * LiveProtocol.bytesPerSecond
    /// Half a second of audio: less than that holds no words.
    public static let minSpeechBytes = LiveProtocol.bytesPerSecond / 2

    /// A break that a new link may get past. A refusal (sign-in, credit) is not one.
    static func mayRetry(_ failure: Failure) -> Bool {
        [.cut, .noInternet, .slow, .serverDown].contains(failure)
    }

    /// Runs one dictation to its end.
    ///
    /// - `makeSocket`: a new live socket (with a fresh token), or why there is none.
    /// - `audio`: the microphone; finishing the stream means the user stopped.
    /// - `wholeAudio`: turns a whole recording (PCM) into text; `nil` turns the fallback off.
    public static func run(
        makeSocket: @escaping @Sendable () async -> Result<LiveSocket, Failure>,
        configJSON: String,
        audio: AsyncStream<Data>,
        timing: SessionTiming = SessionTiming(),
        wholeAudio: (@Sendable (Data) async throws -> String)?,
        onEvent: @escaping @Sendable (DictationEvent) -> Void
    ) async -> DictationOutcome {
        let recorder = Recorder()
        let recording = Task {
            for await chunk in audio { recorder.push(chunk) }
            recorder.end()
        }
        var outcome = DictationOutcome()
        // The words of the last link that recognised any: never thrown away.
        var seen = ""
        var fallBack = false

        links: while true {
            fallBack = false
            outcome.failure = nil
            let link: SessionOutcome
            switch await makeSocket() {
            case .failure(let failure):
                link = SessionOutcome(text: "", end: .failed(failure), audioBytes: 0, opened: false, detail: "no socket")
            case .success(let socket):
                link = await DictationSession.run(
                    socket: socket,
                    configJSON: configJSON,
                    audio: recorder.newLink(),
                    timing: timing,
                    onEvent: { onEvent(.session($0)) }
                )
                recorder.detach()
            }
            if !link.text.isEmpty { seen = link.text }
            outcome.billing = link.billing ?? outcome.billing
            outcome.detail = link.detail
            let spoke = recorder.bytes >= minSpeechBytes

            switch link.end {
            case .finished:
                outcome.taskUid = link.taskUid
                break links
            case .closed:
                // Nothing more will come: with no words at all, the recording is sent whole.
                fallBack = link.text.isEmpty && spoke
                break links
            case .finishTimeout:
                // The server never said it had all the audio, so the text may stop mid-sentence.
                fallBack = spoke
                break links
            case .failed(let failure):
                outcome.failure = failure
                guard mayRetry(failure) else { break links }
                fallBack = true
                // After the user stopped there is nothing to keep a link for.
                guard !recorder.ended, outcome.reconnects < maxReconnects, recorder.bytes <= replayLimitBytes else { break links }
                outcome.reconnects += 1
                onEvent(.reconnecting(outcome.reconnects))
                try? await Task.sleep(nanoseconds: UInt64(max(timing.reconnectDelay, 0) * 1_000_000_000))
            }
        }

        if fallBack, let wholeAudio {
            if !recorder.ended { onEvent(.recordingWithoutLink) }
            await recording.value
            let pcm = recorder.recording
            if pcm.count >= minSpeechBytes {
                onEvent(.sendingWholeAudio)
                do {
                    seen = try await wholeAudio(pcm)
                    outcome.wholeAudio = .succeeded
                    outcome.failure = nil
                    outcome.detail = nil
                } catch {
                    let error = error as? ApiError ?? ApiError(failure: .unknown, detail: "whole audio")
                    outcome.wholeAudio = .failed
                    outcome.failure = error.failure
                    outcome.failureWhy = error.messageFa
                    outcome.detail = error.detail
                }
            }
        }
        recording.cancel()
        outcome.audioBytes = recorder.bytes
        outcome.text = PersianText.cleanTranscript(seen)
        return outcome
    }
}

/// Keeps the recording of one dictation and hands the microphone's audio to the link that is open.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = Data()
    private var total = 0
    private var finished = false
    private var feed: AsyncStream<Data>.Continuation?

    func push(_ chunk: Data) {
        lock.lock()
        total += chunk.count
        if kept.count < Dictation.keptLimitBytes { kept.append(chunk.prefix(Dictation.keptLimitBytes - kept.count)) }
        let feed = self.feed
        lock.unlock()
        feed?.yield(chunk)
    }

    func end() {
        lock.lock()
        finished = true
        let feed = self.feed
        self.feed = nil
        lock.unlock()
        feed?.finish()
    }

    /// The audio for a new link: everything recorded so far, then the microphone as it comes.
    func newLink() -> AsyncStream<Data> {
        let (stream, feed) = AsyncStream<Data>.makeStream()
        lock.lock()
        defer { lock.unlock() }
        // In half-second pieces, so no single message is too big for the server.
        var start = kept.startIndex
        while start < kept.endIndex {
            let end = min(start + LiveProtocol.bytesPerSecond / 2, kept.endIndex)
            feed.yield(Data(kept[start..<end]))
            start = end
        }
        if finished {
            feed.finish()
        } else {
            self.feed = feed
        }
        return stream
    }

    /// The link is over: its audio stream gets nothing more.
    func detach() {
        lock.lock()
        let feed = self.feed
        self.feed = nil
        lock.unlock()
        feed?.finish()
    }

    var bytes: Int { locked { total } }
    var ended: Bool { locked { finished } }
    var recording: Data { locked { kept } }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }
}

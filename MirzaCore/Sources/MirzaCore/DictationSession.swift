import Foundation

/// One dictation over the live socket: open, send the config, stream the microphone
/// audio, say "end" when the user stops, and collect the text until the server says
/// it is finished.

/// One thing read from the socket.
public enum SocketFrame: Equatable, Sendable {
    case text(String)
    case binary
    /// The server closed the socket; `code` is its close code when it gave one.
    case close(code: Int?)
}

public enum SocketError: Error, Equatable, Sendable {
    /// The server refused before the socket was set up (a bad token gives 401 or 403).
    case http(status: Int)
    case transport(Failure, detail: String)
}

/// The live socket, behind a protocol so the session logic is tested without a network.
/// Methods throw `SocketError`.
public protocol LiveSocket: AnyObject, Sendable {
    func open() async throws
    func send(text: String) async throws
    func send(binary: Data) async throws
    /// `nil` when the socket ended without a close.
    func receive() async throws -> SocketFrame?
    func close()
}

public struct SessionTiming: Equatable, Sendable {
    public var connectTimeout: TimeInterval = 15
    /// The shortest wait for `finished` after the user stops; see `DictationSession.finishWait`.
    public var finishGrace: TimeInterval = 1.5
    /// After a failed send, how long to look for the server's reason (an error message or a close code).
    public var causeWait: TimeInterval = 0.5
    /// The pause before a new link is opened after a break.
    public var reconnectDelay: TimeInterval = 0.5

    public init() {}
}

/// What the app shows while the dictation runs.
public enum SessionEvent: Equatable, Sendable {
    /// The socket is open and the config is sent.
    case opened
    /// The text so far (settled words and the tail). For the screen only.
    case live(String)
    /// How the server says this dictation is paid.
    case billing(SessionBilling)
}

public enum SessionEnd: Equatable, Sendable {
    /// The server turned all the audio into text.
    case finished
    /// The server did not say `finished` in time; the text so far is used.
    case finishTimeout
    /// The server closed the socket normally while the last words were awaited.
    case closed
    case failed(Failure)

    public var name: String {
        switch self {
        case .finished: return "finished"
        case .finishTimeout: return "finish_timeout"
        case .closed: return "closed"
        case .failed: return "failed"
        }
    }
}

public struct SessionOutcome: Equatable, Sendable {
    /// The dictated text, trimmed. It may hold text even when the session failed:
    /// what was recognised is never thrown away.
    public var text: String
    public var end: SessionEnd
    /// Bytes of audio taken from the microphone.
    public var audioBytes: Int
    /// Whether the socket was opened.
    public var opened: Bool
    /// How the server said the session is paid: `subscription`, `coin`, or nothing.
    public var billing: String?
    /// The server's id of this transcription, for the cleanup request.
    public var taskUid: String?
    /// Technical detail of a failure, for the log.
    public var detail: String?

    public init(text: String, end: SessionEnd, audioBytes: Int, opened: Bool, billing: String? = nil, taskUid: String? = nil, detail: String? = nil) {
        self.text = text
        self.end = end
        self.audioBytes = audioBytes
        self.opened = opened
        self.billing = billing
        self.taskUid = taskUid
        self.detail = detail
    }

    public var failure: Failure? {
        if case .failed(let failure) = end { return failure }
        return nil
    }

    /// The `dictation_end` log line: sizes and names, never the text.
    public var logLine: String {
        var fields = [
            "end=\(end.name)",
            "opened=\(opened)",
            "audio_ms=\(audioBytes * 1000 / LiveProtocol.bytesPerSecond)",
            "text_chars=\(text.count)",
        ]
        if let failure { fields.append("failure=\(failure.code)") }
        if let billing { fields.append("billing=\(billing)") }
        if let detail { fields.append("detail=\(detail)") }
        return fields.joined(separator: " ")
    }
}

public enum DictationSession {
    /// Audio is sent in blocks of at least 100 ms, as the Android keyboard does.
    public static let frameBytes = LiveProtocol.sampleRate / 10 * 2
    /// The longest wait for the last words after the user stops.
    public static let finishWaitCap: TimeInterval = 30

    /// How long to wait for `finished` after the user stops. Recognition can run seconds
    /// behind the microphone on a long dictation, so the wait grows with the recording:
    /// the grace plus half the recorded time, at most 30 s (the rule of the Android keyboard).
    public static func finishWait(grace: TimeInterval, audioBytes: Int) -> TimeInterval {
        let recorded = Double(audioBytes) / Double(LiveProtocol.bytesPerSecond)
        return min(grace + recorded / 2, max(grace, finishWaitCap))
    }

    private enum Input {
        case audio(Data)
        case audioEnded
        case frame(SocketFrame?)
        case socketFailed(String)
        case deadline
        case causeTimeout
    }

    /// Runs one dictation to its end.
    ///
    /// `audio` carries PCM s16le 16 kHz mono blocks from the microphone; audio that arrives
    /// while the socket is still opening waits in the stream and is sent first. Finishing
    /// the stream means the user stopped. `onEvent` is called in order, off the main thread.
    public static func run(
        socket: LiveSocket,
        configJSON: String,
        audio: AsyncStream<Data>,
        timing: SessionTiming = SessionTiming(),
        onEvent: @escaping @Sendable (SessionEvent) -> Void
    ) async -> SessionOutcome {
        var outcome = SessionOutcome(text: "", end: .failed(.unknown), audioBytes: 0, opened: false)
        do {
            try await withTimeout(timing.connectTimeout) { try await socket.open() }
        } catch {
            socket.close()
            if error is TimedOut {
                outcome.end = .failed(.slow)
                outcome.detail = "connect timed out"
            } else if let error = error as? SocketError {
                outcome.end = .failed(.from(socketError: error, opened: false))
                outcome.detail = describe(error)
            } else {
                outcome.detail = "open failed"
            }
            return outcome
        }
        outcome.opened = true

        let (inputs, feed) = AsyncStream<Input>.makeStream()
        var helpers: [Task<Void, Never>] = []
        func after(_ seconds: TimeInterval, _ input: Input) {
            helpers.append(Task {
                try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                if !Task.isCancelled { feed.yield(input) }
            })
        }
        helpers.append(Task {
            for await chunk in audio { feed.yield(.audio(chunk)) }
            if !Task.isCancelled { feed.yield(.audioEnded) }
        })
        helpers.append(Task {
            while !Task.isCancelled {
                do {
                    let frame = try await socket.receive()
                    feed.yield(.frame(frame))
                    switch frame {
                    case .none, .close: return
                    default: break
                    }
                } catch {
                    feed.yield(.socketFailed((error as? SocketError).map(describe) ?? "receive failed"))
                    return
                }
            }
        })

        var transcript = TranscriptAccumulator()
        var pending = Data()
        // True once "end" was sent: a normal close is then an ending, not a break.
        var ending = false
        // A send failed: the server may already have said why (no credit, sign-in refused)
        // in a message that is still unread, so the socket is read a little longer.
        var breakDetail: String?

        func send(_ work: () async throws -> Void) async {
            do {
                try await work()
            } catch {
                breakDetail = (error as? SocketError).map(describe) ?? "send failed"
                // A close from here on is the break itself, whatever was sent before.
                ending = false
                after(timing.causeWait, .causeTimeout)
            }
        }

        func closed(_ detail: String) -> SessionEnd {
            if ending { return .closed }
            outcome.detail = detail
            return .failed(.cut)
        }

        /// Handles one thing read from the socket; a value ends the session.
        func incoming(_ frame: SocketFrame?) -> SessionEnd? {
            switch frame {
            case .text(let raw):
                let message = ServerMessage.parse(raw)
                switch message {
                case .partial, .final:
                    transcript.apply(message)
                    onEvent(.live(transcript.liveText))
                    return nil
                case .finished(let taskUid):
                    outcome.taskUid = taskUid
                    return .finished
                case .session(let billing):
                    switch billing.billing {
                    case "subscription", "coin": outcome.billing = billing.billing
                    default: outcome.billing = "other"
                    }
                    onEvent(.billing(billing))
                    return nil
                case .error(let error):
                    outcome.detail = "server error error_code=\(error.errorCode ?? "-") code=\(error.code ?? "-") detail=\(error.detail)"
                    return .failed(.from(serverError: error))
                case .unknown:
                    return nil
                }
            case .close(let code):
                if let code, let failure = Failure.from(closeCode: code) {
                    outcome.detail = "close code \(code)"
                    return .failed(failure)
                }
                return closed("closed with code \(code ?? 0)")
            case .binary:
                return nil
            case .none:
                return closed("socket ended without a close")
            }
        }

        await send { try await socket.send(text: configJSON) }
        if breakDetail == nil { onEvent(.opened) }

        loop: for await input in inputs {
            switch input {
            case .audio(let chunk):
                guard !ending, breakDetail == nil else { continue }
                outcome.audioBytes += chunk.count
                pending.append(chunk)
                if pending.count >= frameBytes {
                    let frame = pending
                    pending = Data()
                    await send { try await socket.send(binary: frame) }
                }
            case .audioEnded:
                guard !ending, breakDetail == nil else { continue }
                // The user stopped: the rest of the audio, then "end".
                ending = true
                after(finishWait(grace: timing.finishGrace, audioBytes: outcome.audioBytes), .deadline)
                let rest = pending
                pending = Data()
                await send {
                    if !rest.isEmpty { try await socket.send(binary: rest) }
                    try await socket.send(text: LiveProtocol.endMessage)
                }
            case .frame(let frame):
                if let end = incoming(frame) {
                    outcome.end = end
                    break loop
                }
            case .socketFailed(let detail):
                outcome.detail = detail
                outcome.end = .failed(.cut)
                break loop
            case .deadline:
                guard breakDetail == nil else { continue }
                outcome.end = .finishTimeout
                break loop
            case .causeTimeout:
                outcome.detail = breakDetail
                outcome.end = .failed(.cut)
                break loop
            }
        }

        helpers.forEach { $0.cancel() }
        feed.finish()
        socket.close()
        outcome.text = transcript.liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        return outcome
    }

    private static func describe(_ error: SocketError) -> String {
        switch error {
        case .http(let status): return "handshake status \(status)"
        case .transport(_, let detail): return detail
        }
    }
}

struct TimedOut: Error {}

/// Runs `work`, or throws `TimedOut` when it takes longer than `seconds`. It does not wait
/// for a `work` that ignores its cancellation.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let once = Once<T>()
    return try await withCheckedThrowingContinuation { continuation in
        once.continuation = continuation
        let running = Task {
            do {
                once.resume(.success(try await work()))
            } catch {
                once.resume(.failure(error))
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            if once.resume(.failure(TimedOut())) { running.cancel() }
        }
    }
}

/// Resumes a continuation once, whoever comes first.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T, Error>?

    @discardableResult
    func resume(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
        return waiting != nil
    }
}

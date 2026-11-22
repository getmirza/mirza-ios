import Foundation

/// The live transcription socket (`WS /transcribes/realtime` of the AI toolkit).
///
/// Client: one JSON config as the first text frame, then raw audio as binary frames,
/// then the text frame `{"type":"end"}`. Server: JSON text frames, see `ServerMessage`.
public enum LiveProtocol {
    /// The audio the app sends: 16 kHz, mono, signed 16-bit little-endian PCM.
    public static let sampleRate = 16_000
    public static let bytesPerSecond = sampleRate * 2
    /// Sent when the user stops: the server answers with the last words and `finished`.
    public static let endMessage = #"{"type":"end"}"#
    /// Tells the server this is a dictation, so it can be paid from the dictation subscription.
    public static let purposeDictation = "dictation"
    public static let defaultLanguageHints = ["fa", "en"]

    /// Close codes of the server.
    public static let closeUnauthorized = 4401
    public static let closePaymentRequired = 4402
    public static let closeForbidden = 4403

    /// The session config, the first message on the socket.
    ///
    /// The same fields the Android keyboard sends, plus `"purpose":"dictation"`.
    /// `attemptId` lets the server charge one dictation once; like the keyboard, no
    /// `attempt_mode` is sent with it. Empty `languageHints` become `["fa","en"]`.
    public static func configJSON(
        sampleRate: Int = LiveProtocol.sampleRate,
        languageHints: [String] = [],
        attemptId: String? = nil
    ) -> String {
        var config: [String: Any] = [
            "audio_format": "pcm_s16le",
            "sample_rate": sampleRate,
            "num_channels": 1,
            "language_hints": languageHints.isEmpty ? defaultLanguageHints : languageHints,
            "enable_endpoint_detection": true,
            "purpose": purposeDictation,
        ]
        if let attemptId { config["attempt_id"] = attemptId }
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// `https://host/api/ai/v1` becomes `wss://host/api/ai/v1/transcribes/realtime`.
    public static func realtimeURL(apiBase: String) -> String {
        var base = apiBase
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasPrefix("https://") {
            base = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            base = "ws://" + base.dropFirst("http://".count)
        }
        return base + "/transcribes/realtime"
    }
}

/// An `error` message. `errorCode` is the billing refusal (`insufficient_quota`,
/// `subscription_exhausted`, `session_over`); `code` is the technical kind
/// (`provider_error`, `internal_error`, `audio_buffer_limit`, `invalid_control`).
public struct ServerError: Equatable, Sendable {
    public var errorCode: String?
    public var code: String?
    public var retryable: Bool?
    public var detail: String

    public init(errorCode: String? = nil, code: String? = nil, retryable: Bool? = nil, detail: String = "error") {
        self.errorCode = errorCode
        self.code = code
        self.retryable = retryable
        self.detail = detail
    }
}

/// One message from the server.
public enum ServerMessage: Equatable, Sendable {
    /// Words that may still change; each one replaces the previous partial.
    case partial(String)
    /// Words that are settled; they are appended.
    case final(String)
    /// The server has turned all the audio into text.
    case finished(taskUid: String?)
    /// How a `purpose: "dictation"` session is paid: `subscription` or `coin`.
    case session(SessionBilling)
    case error(ServerError)
    case unknown

    public static func parse(_ raw: String) -> ServerMessage {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let json = object as? [String: Any]
        else { return .unknown }
        func text(_ key: String) -> String? {
            guard let value = json[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        switch json["type"] as? String {
        case "partial": return .partial(json["text"] as? String ?? "")
        case "final": return .final(json["text"] as? String ?? "")
        case "finished": return .finished(taskUid: text("task_uid"))
        case "session":
            return .session(SessionBilling(
                billing: text("billing") ?? "",
                secondsLeft: (json["seconds_left"] as? Int).flatMap { $0 >= 0 ? $0 : nil },
                reason: text("reason")
            ))
        case "error":
            return .error(ServerError(
                errorCode: text("error_code"),
                code: text("code"),
                retryable: json["retryable"] as? Bool,
                detail: text("detail") ?? "error"
            ))
        default: return .unknown
        }
    }
}

/// The `session` message: where the dictation is paid from.
public struct SessionBilling: Equatable, Sendable {
    public var billing: String
    public var secondsLeft: Int?
    /// Why not the subscription: `session_limit`, `no_seconds`, `attempt`, `unavailable`.
    public var reason: String?

    public init(billing: String, secondsLeft: Int? = nil, reason: String? = nil) {
        self.billing = billing
        self.secondsLeft = secondsLeft
        self.reason = reason
    }
}

/// Collects the text of one dictation from the server's `final` and `partial` messages.
public struct TranscriptAccumulator: Sendable {
    public private(set) var finalText = ""
    public private(set) var partial = ""

    public init() {}

    /// A `final` is appended and clears the tail; a `partial` replaces the tail.
    public mutating func apply(_ message: ServerMessage) {
        switch message {
        case .final(let text):
            finalText += text
            partial = ""
        case .partial(let text):
            partial = text
        default:
            break
        }
    }

    /// What the user has said so far: the settled text and the tail.
    public var liveText: String { finalText + partial }
}

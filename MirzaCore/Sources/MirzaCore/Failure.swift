import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What went wrong, and the Persian sentence the user reads.
///
/// The sentences say what happened and what to do: never a number, never the server's
/// English. They are the sentences of the Android keyboard and the desktop app, except
/// where they would send the user to buy something (see `noCredit`).
public enum Failure: String, Error, Equatable, Sendable, CaseIterable {
    /// The sign-in is gone or refused: the user must sign in again.
    case signedOut = "signed_out"
    /// `insufficient_quota`: no coins or credit left.
    case noCredit = "insufficient_quota"
    /// `subscription_exhausted`: the subscription's time ran out and there are no coins.
    case subscriptionExhausted = "subscription_exhausted"
    /// `session_over`: the server closed this dictation; a new one can start.
    case sessionOver = "session_over"
    case noInternet = "no_internet"
    /// The connection broke midway.
    case cut = "connection_cut"
    case slow = "slow"
    case serverDown = "server_down"
    case notAllowed = "not_allowed"
    case tooMany = "too_many"
    case noMicrophone = "no_microphone"
    case noSpeech = "no_speech"
    case unknown = "unknown"

    /// Stable name for the event log.
    public var code: String { rawValue }

    /// Why it failed and what to do.
    public var whyFa: String {
        switch self {
        case .signedOut:
            return "از حساب میرزا بیرون آمده‌اید؛ دوباره وارد شوید."
        // The App Store does not let an app send people elsewhere to buy, so these two
        // only say what happened (the wording of the Android store build).
        case .noCredit:
            return "اعتبار حساب میرزا تمام شده است."
        case .subscriptionExhausted:
            return "زمان اشتراک دیکته تمام شده و اعتباری هم نمانده است."
        case .sessionOver:
            return "این دیکته روی سرور بسته شد؛ دوباره روی میکروفون بزنید و ادامه دهید."
        case .noInternet:
            return "اینترنت وصل نیست؛ وقتی وصل شد دوباره امتحان کنید."
        case .cut:
            return "اتصال وسط کار قطع شد. اگر فیلترشکن روشن است، شاید از آن باشد؛ دوباره امتحان کنید."
        case .slow:
            return "اتصال خیلی کند است و جواب دیر رسید؛ دوباره امتحان کنید."
        case .serverDown:
            return "سرور میرزا الان جواب نمی‌دهد؛ چند دقیقهٔ دیگر دوباره امتحان کنید."
        case .notAllowed:
            return "این کار برای حسابتان باز نیست. یک بار از حساب بیرون بیایید و دوباره وارد شوید."
        case .tooMany:
            return "درخواست‌ها پشت سر هم زیاد بود؛ یک دقیقهٔ دیگر امتحان کنید."
        case .noMicrophone:
            return "میکروفون در دسترس نیست"
        case .noSpeech:
            return "صدایی شنیده نشد"
        case .unknown:
            return "کار انجام نشد؛ دوباره امتحان کنید."
        }
    }

    /// The whole sentence for a failed dictation: «دیکته انجام نشد. …», as on Android.
    public var dictationMessage: String {
        switch self {
        case .noMicrophone, .noSpeech: return whyFa
        default: return "دیکته انجام نشد. \(whyFa)"
        }
    }

    /// The whole sentence for a failed sign-in.
    public var signInMessage: String { "ورود انجام نشد. \(whyFa)" }

    /// True when the user has to act on the account (sign in, credit), so the notice is
    /// shown even when some text was recognised and inserted.
    public var needsUserAction: Bool {
        self == .signedOut || self == .noCredit || self == .subscriptionExhausted
    }

    /// An `error` message of the live socket.
    public static func from(serverError error: ServerError) -> Failure {
        switch error.errorCode {
        case "insufficient_quota": return .noCredit
        case "subscription_exhausted": return .subscriptionExhausted
        case "session_over": return .sessionOver
        default: break
        }
        switch error.code {
        case "provider_error", "internal_error": return .serverDown
        default: return .unknown
        }
    }

    /// A close code of the live socket; `nil` for an ordinary close.
    public static func from(closeCode code: Int) -> Failure? {
        switch code {
        case LiveProtocol.closeUnauthorized: return .signedOut
        case LiveProtocol.closePaymentRequired: return .noCredit
        case LiveProtocol.closeForbidden: return .notAllowed
        default: return nil
        }
    }

    /// An HTTP status, as the Android app maps it.
    public static func from(httpStatus status: Int) -> Failure {
        switch status {
        case 401: return .signedOut
        case 402: return .noCredit
        case 403: return .notAllowed
        case 408, 504: return .slow
        case 429: return .tooMany
        case 499...599: return .serverDown
        default: return .unknown
        }
    }

    /// A request that got no answer.
    public static func from(urlErrorCode code: URLError.Code) -> Failure {
        switch code {
        case .timedOut:
            return .slow
        case .networkConnectionLost, .secureConnectionFailed, .badServerResponse, .cannotParseResponse,
             .cannotDecodeRawData, .cannotDecodeContentData:
            return .cut
        default:
            return .noInternet
        }
    }

    /// A socket error. `opened` says whether the connection had been set up: after that,
    /// every break is "cut midway".
    public static func from(socketError error: SocketError, opened: Bool) -> Failure {
        if opened { return .cut }
        switch error {
        // The server refuses a bad token before the upgrade, so the handshake ends with a status.
        case .http(let status): return from(httpStatus: status)
        case .transport(let failure, _): return failure
        }
    }
}

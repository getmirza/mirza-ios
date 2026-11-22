import Foundation

/// The keyboard subscription of the signed-in user (`GET /dictation/subscription`): the online
/// dictation seconds left, when they end (ISO time, or nil), and how many subscription
/// dictations run now of the most allowed.
public struct DictationSubscription: Equatable, Sendable {
    public var active: Bool
    public var secondsLeft: Int
    public var expiresAt: String?
    public var activeSessions: Int
    public var maxSessions: Int?

    public init(active: Bool, secondsLeft: Int, expiresAt: String? = nil, activeSessions: Int = 0, maxSessions: Int? = nil) {
        self.active = active
        self.secondsLeft = secondsLeft
        self.expiresAt = expiresAt
        self.activeSessions = activeSessions
        self.maxSessions = maxSessions
    }

    public static func parse(_ data: Data) -> DictationSubscription? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let expires = json["expires_at"] as? String
        return DictationSubscription(
            active: json["active"] as? Bool ?? false,
            secondsLeft: json["seconds_left"] as? Int ?? 0,
            expiresAt: expires?.isEmpty == false ? expires : nil,
            activeSessions: json["active_sessions"] as? Int ?? 0,
            maxSessions: json["max_sessions"] as? Int
        )
    }

    /// One line about the subscription for the app's card (the Android card's sentence).
    public func describe(timeZone: TimeZone = .current) -> String {
        guard active else { return "اشتراک فعالی ندارید. دیکتهٔ آنلاین با سکه کار می‌کند." }
        let left = "\(PersianText.hoursLeft(seconds: secondsLeft)) دیکتهٔ آنلاین باقی مانده"
        let until = expiresAt.flatMap { PersianText.fullDate(iso: $0, timeZone: timeZone) }.map { "، تا \($0)" } ?? ""
        var busy = ""
        if let max = maxSessions, activeSessions >= max {
            busy = ". اکنون \(PersianText.persianDigits(String(max))) دیکتهٔ هم‌زمان در حال اجراست"
        }
        return "\(left)\(until)\(busy)."
    }
}

/// How the last dictation of this app run was paid ("subscription" or "coin"), so the user is
/// told where a dictation is paid from on the first one and whenever it changes, not every time.
public struct PaidFrom: Equatable, Sendable {
    public private(set) var last: String?

    public init(last: String? = nil) { self.last = last }

    public mutating func seen(_ message: SessionBilling) {
        if message.billing == "subscription" || message.reason == "no_seconds" { last = message.billing }
    }

    /// What the user is told about how a dictation is paid, or `nil` to say nothing:
    /// - the session limit, always (two dictations already use the package);
    /// - on the first dictation and when it changes: from the package (with the time left), or
    ///   from coins because there is no package left. Other coin sessions say nothing.
    public static func notice(_ message: SessionBilling, lastPaidFrom: String?) -> String? {
        if message.billing != "subscription", message.reason == "session_limit" {
            return "دو دیکتهٔ هم‌زمان از اشتراک شما در حال اجراست. این دیکته از سکه‌ها کم می‌شود."
        }
        if message.billing == lastPaidFrom { return nil }
        if message.billing == "subscription" {
            var left = ""
            if let seconds = message.secondsLeft, seconds >= 60 {
                left = "؛ \(PersianText.hoursLeft(seconds: seconds)) مانده"
            }
            return "این دیکته از بستهٔ دیکتهٔ شما کم می‌شود\(left)."
        }
        if message.reason == "no_seconds" {
            return "بستهٔ دیکتهٔ فعالی ندارید؛ دیکتهٔ آنلاین از سکه‌های شما کم می‌شود."
        }
        return nil
    }
}

/// What is done to the dictated text before it is inserted.
public enum CleanupMode: String, CaseIterable, Sendable {
    case off, speed, accuracy

    public var titleFa: String {
        switch self {
        case .off: return "خاموش"
        case .speed: return "سریع"
        case .accuracy: return "دقیق"
        }
    }
}

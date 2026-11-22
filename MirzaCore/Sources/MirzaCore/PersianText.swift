import Foundation

/// Small pieces of Persian text shown to the user.
public enum PersianText {
    /// "123" becomes "۱۲۳".
    public static func persianDigits(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            if scalar.value >= 0x30, scalar.value <= 0x39, let digit = Unicode.Scalar(0x06F0 + scalar.value - 0x30) {
                return Character(digit)
            }
            return Character(scalar)
        })
    }

    /// «۴ ساعت و ۱۲ دقیقه» from seconds.
    public static func hoursLeft(seconds: Int) -> String {
        let minutes = max(seconds, 0) / 60
        let h = minutes / 60
        let m = minutes % 60
        let text: String
        if h > 0, m > 0 {
            text = "\(h) ساعت و \(m) دقیقه"
        } else if h > 0 {
            text = "\(h) ساعت"
        } else {
            text = "\(m) دقیقه"
        }
        return persianDigits(text)
    }

    /// "۹ آبان ۱۴۰۵" from the server's ISO time, or `nil` when it cannot be read.
    public static func fullDate(iso: String, timeZone: TimeZone = .current) -> String? {
        guard let date = parseISO(iso) else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .persian)
        formatter.locale = Locale(identifier: "fa_IR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM y"
        return persianDigits(formatter.string(from: date))
    }

    static func parseISO(_ iso: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: iso) { return date }
        if let date = ISO8601DateFormatter().date(from: iso) { return date }
        // A time without a zone is read as UTC.
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss"] {
            plain.dateFormat = format
            if let date = plain.date(from: iso) { return date }
        }
        return nil
    }

    /// Removes what the recogniser adds that nobody said: tags, bracketed marks and a closing "end".
    public static func cleanTranscript(_ text: String) -> String {
        var out = text
        for pattern in [#"<[^>]+>|\[[^\]]+\]"#, #"(?i)\b(?:end)\b[.\s]*$"#] {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The dictated text as it goes into the field: with a space in front when the text
    /// before the cursor does not end with one. `before` is the text before the cursor.
    public static func textToInsert(_ text: String, before: String?) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Scalars, not characters: a half-space joins the letter before it into one character.
        guard let first = text.unicodeScalars.first, let last = before?.unicodeScalars.last else { return text }
        if last.properties.isWhitespace || "([{«\u{200C}".unicodeScalars.contains(last) { return text }
        if ".,،؛:;!?؟)]}»".unicodeScalars.contains(first) { return text }
        return " " + text
    }
}

import Foundation

/// The addresses and names the app uses. One place, so the app and the keyboard agree.
public enum MirzaConfig {
    public static let apiBase = "https://getmirza.ir/api/ai/v1"
    public static let mediaBase = "https://getmirza.ir/api/media/v1"
    public static let ussoBase = "https://sso.getmirza.ir/api/sso/v1"
    /// This app's name at the sign-in server (the same as the Android keyboard app).
    public static let clientId = "mirza-keyboard"
    public static let callbackScheme = "app.getmirza.keyboard"
    public static let redirectURI = "app.getmirza.keyboard:/oauth"
    public static let scopes = "openid profile read write"
    public static let userAgent = "MirzaKeyboard/0.1 (iOS)"

    /// The container the app and the keyboard both read and write.
    public static let appGroup = "group.app.getmirza.keyboard"
    /// The keyboard opens the app with this link when no dictation session is on.
    public static let dictateURL = "mirzakeyboard://dictate"
    public static let dictateScheme = "mirzakeyboard"
}

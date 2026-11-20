import Foundation
import MirzaCore
import SwiftUI

/// What the app's screen shows, and the actions behind its buttons.
@MainActor
final class AppModel: ObservableObject {
    /// The signed-in account's name; `nil` when signed out.
    @Published private(set) var account: String?
    @Published private(set) var signingIn = false
    @Published private(set) var signInError: String?
    /// One line about the dictation subscription (hours left).
    @Published private(set) var subscriptionLine: String?
    @Published private(set) var recent = RecentDictations()
    /// The keyboard opened the app: tell the user to go back and press the microphone again.
    @Published var showReturnHint = false

    let session: SessionController

    private let http: URLSessionHTTP
    private let tokens: KeychainTokenStore
    private let webSignIn = WebSignIn()
    private let recentFile: URL

    init() {
        let http = URLSessionHTTP()
        let tokens = KeychainTokenStore(accessGroup: Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
        self.http = http
        self.tokens = tokens
        recentFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recent.json")
        let accessToken: @Sendable () async -> Result<String, TokenError> = {
            await Auth.validAccessToken(http: http, store: tokens)
        }
        session = SessionController(dependencies: .init(
            microphone: AudioCapture(),
            store: SharedContainer.store,
            settings: { AppSettings() },
            accessToken: accessToken,
            api: MirzaApi(http: http, token: accessToken),
            makeSocket: { url, token in URLSessionLiveSocket(url: url, token: token) }
        ))

        recent = RecentDictations.load(from: recentFile)
        session.onText = { [weak self] id, text in self?.remember(id: id, text: text) }
        session.onDictationEnd = { [weak self] in self?.refreshAccount() }
        refreshAccount()
    }

    private var api: MirzaApi {
        let http = self.http
        let tokens = self.tokens
        return MirzaApi(http: http, token: { await Auth.validAccessToken(http: http, store: tokens) })
    }

    private var savedTokens: Tokens? { try? tokens.load() }

    // MARK: account

    /// Reads the sign-in again (a refused renewal signs the user out) and the hours left.
    func refreshAccount() {
        account = savedTokens.map { Auth.displayName($0.access) ?? "حساب میرزا" }
        guard account != nil else {
            subscriptionLine = nil
            return
        }
        Task {
            do {
                subscriptionLine = try await api.subscription().describe()
            } catch {
                // A refused renewal has cleared the sign-in.
                if savedTokens == nil {
                    account = nil
                    subscriptionLine = nil
                } else {
                    subscriptionLine = "اکنون اشتراک خوانده نمی‌شود."
                }
            }
        }
    }

    func signIn() async {
        guard !signingIn, let pending = Auth.beginSignIn() else { return }
        signingIn = true
        signInError = nil
        defer { signingIn = false }
        EventLog.event("sign_in_start")
        guard let callback = await webSignIn.open(pending.url, callbackScheme: MirzaConfig.callbackScheme) else {
            // The user closed the sign-in sheet.
            return
        }
        let result: Result<Tokens, AuthError>
        switch Auth.code(fromCallback: callback, pending: pending) {
        case .failure(let error):
            result = .failure(error)
        case .success(let code):
            result = await Auth.exchangeCode(http: http, code: code, verifier: pending.verifier)
        }
        switch result {
        case .success(let received):
            do {
                try tokens.save(received)
                EventLog.event("sign_in")
            } catch {
                signInError = "ورود ذخیره نشد؛ دوباره امتحان کنید."
                EventLog.event("sign_in_failed", "reason=keychain")
            }
        case .failure(let error):
            signInError = error.userMessage
            EventLog.event("sign_in_failed", "reason=\(error.code)")
        }
        refreshAccount()
    }

    func signOut() {
        session.stop(reason: "sign_out")
        try? tokens.clear()
        EventLog.event("sign_out")
        refreshAccount()
    }

    // MARK: the dictation session

    func setSession(on: Bool) {
        if on {
            Task { await session.start() }
        } else {
            showReturnHint = false
            session.stop()
        }
    }

    /// A link opened the app. `mirzakeyboard://dictate` comes from the keyboard's microphone key.
    func open(_ url: URL) {
        guard url.scheme == MirzaConfig.dictateScheme else { return }
        session.forgetCommand()
        guard account != nil else {
            signInError = "برای دیکته، اول وارد حساب میرزا شوید."
            return
        }
        Task {
            showReturnHint = await session.start()
        }
    }

    // MARK: recent writings

    private func remember(id: String, text: String) {
        recent.add(id: id, text: text, at: Date())
        recent.save(to: recentFile)
    }
}

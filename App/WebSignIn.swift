import AuthenticationServices
import UIKit

/// The sign-in page in the system's sign-in sheet. It comes back to the app through the
/// app's own link (`app.getmirza.keyboard:/oauth`).
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// The address the page came back to, or `nil` when the user closed the sheet.
    func open(_ url: URL, callbackScheme: String) async -> URL? {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, _ in
                answer.give(callback)
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { answer.give(nil) }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Called by the system on the main thread.
        MainActor.assumeIsolated {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            return windows.first { $0.isKeyWindow } ?? windows.first ?? ASPresentationAnchor()
        }
    }
}

/// Answers the waiting sign-in once, whichever way the sheet ends.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL?, Never>?

    init(_ continuation: CheckedContinuation<URL?, Never>) {
        self.continuation = continuation
    }

    func give(_ url: URL?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: url)
    }
}

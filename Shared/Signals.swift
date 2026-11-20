import Foundation
import MirzaCore

/// System-wide notifications between the app and the keyboard: "the shared file changed".
/// They carry no data; the receiver reads the file.
final class SignalObserver {
    private let name: String
    private let handler: () -> Void

    /// `handler` runs on the main thread.
    init(name: String, handler: @escaping () -> Void) {
        self.name = name
        self.handler = handler
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let receiver = Unmanaged<SignalObserver>.fromOpaque(observer).takeUnretainedValue()
                if Thread.isMainThread {
                    receiver.handler()
                } else {
                    DispatchQueue.main.async { receiver.handler() }
                }
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(name as CFString),
            nil
        )
    }

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}

enum SharedContainer {
    /// The folder the app and the keyboard share; `nil` when the build has no App Group.
    static let store: SharedStore? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: MirzaConfig.appGroup)
        .map { SharedStore(directory: $0.appendingPathComponent("dictation", isDirectory: true)) }
}

import Foundation

/// What the app and the keyboard tell each other through the shared container.
///
/// The app writes `SharedState`; the keyboard writes `KeyboardCommand`. Each side posts a
/// system-wide notification after writing, and the other side reads the file again.

public enum DictationPhase: String, Codable, Sendable {
    case idle, connecting, recording, finishing, cleaning

    public var isBusy: Bool { self != .idle }
}

/// The text of a finished dictation, waiting for the keyboard to insert it.
public struct DictationResult: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var at: Date

    public init(id: String, text: String, at: Date) {
        self.id = id
        self.text = text
        self.at = at
    }
}

/// A short message for the user, shown on the keyboard for a few seconds.
public struct SharedNotice: Codable, Equatable, Sendable {
    public var text: String
    public var at: Date

    public init(text: String, at: Date) {
        self.text = text
        self.at = at
    }

    /// How long the keyboard shows a notice in place of its usual line.
    public static let shownFor: TimeInterval = 6
}

public struct SharedState: Codable, Equatable, Sendable {
    /// The app is recording-ready: the microphone key works without leaving the other app.
    public var sessionActive = false
    /// Written every few seconds while the session is on. An old one means the app was stopped.
    public var heartbeat = Date(timeIntervalSince1970: 0)
    public var phase = DictationPhase.idle
    /// The id of the running dictation, or of the last one (the id of the keyboard's start
    /// command: this is how the keyboard knows the app heard it).
    public var dictationId: String?
    /// The words so far of the running dictation.
    public var live = ""
    public var result: DictationResult?
    public var notice: SharedNotice?

    public init() {}

    /// A heartbeat older than this means the session is gone.
    public static let staleAfter: TimeInterval = 6
    public static let heartbeatEvery: TimeInterval = 2

    public func isSessionAlive(now: Date) -> Bool {
        sessionActive && now.timeIntervalSince(heartbeat) < SharedState.staleAfter
    }
}

public struct KeyboardCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case start, stop
    }

    public var id: String
    public var action: Action
    public var at: Date

    public init(id: String, action: Action, at: Date) {
        self.id = id
        self.action = action
        self.at = at
    }

    /// A command older than this is not obeyed: the app was not there to hear it in time.
    public static let goodFor: TimeInterval = 5

    public func isFresh(now: Date) -> Bool {
        abs(now.timeIntervalSince(at)) < KeyboardCommand.goodFor
    }
}

/// The names of the system-wide notifications.
public enum SharedSignal {
    /// The app changed `SharedState`.
    public static let state = "app.getmirza.keyboard.state"
    /// The keyboard wrote a `KeyboardCommand`.
    public static let command = "app.getmirza.keyboard.command"
}

/// The files in the shared container. Writes replace the whole file at once.
public struct SharedStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func read<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    private func write<T: Encodable>(_ value: T, _ name: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// A missing or damaged file gives the empty state: no session.
    public func readState() -> SharedState { read("state.json") ?? SharedState() }

    @discardableResult
    public func write(state: SharedState) -> Bool { write(state, "state.json") }

    public func readCommand() -> KeyboardCommand? { read("command.json") }

    /// False when the keyboard may not write to the shared container (no full access).
    @discardableResult
    public func write(command: KeyboardCommand) -> Bool { write(command, "command.json") }

    /// The id of the last result the keyboard inserted, so no text is inserted twice.
    public var lastInsertedId: String? {
        get { (read("inserted.json") as [String]?)?.first }
        nonmutating set { write(newValue.map { [$0] } ?? [], "inserted.json") }
    }
}

/// What the keyboard does when the microphone key is pressed.
public enum MicAction: Equatable, Sendable {
    /// The keyboard cannot reach the app: the user must allow full access.
    case needFullAccess
    /// No session: open the app so it can start one.
    case openApp
    case start
    case stop
    /// The last words are being prepared: nothing to do.
    case wait

    public static func decide(hasFullAccess: Bool, state: SharedState, now: Date) -> MicAction {
        guard hasFullAccess else { return .needFullAccess }
        guard state.isSessionAlive(now: now) else { return .openApp }
        switch state.phase {
        case .idle: return .start
        case .connecting, .recording: return .stop
        case .finishing, .cleaning: return .wait
        }
    }
}

extension SharedState {
    /// A result is inserted by the keyboard only while it is this new: an older one belongs
    /// to a text field the user has left, and stays in the app's recent writings.
    public static let resultGoodFor: TimeInterval = 60

    /// The result to insert now, if any.
    public func resultToInsert(lastInsertedId: String?, now: Date) -> DictationResult? {
        guard let result, result.id != lastInsertedId, !result.text.isEmpty,
              now.timeIntervalSince(result.at) < SharedState.resultGoodFor
        else { return nil }
        return result
    }

    /// The line the keyboard shows next to the microphone key.
    public func keyboardLine(now: Date) -> String {
        if let notice, now.timeIntervalSince(notice.at) < SharedNotice.shownFor { return notice.text }
        guard isSessionAlive(now: now) else { return "برای دیکته روی میکروفون بزنید" }
        switch phase {
        case .idle: return "آمادهٔ دیکته؛ روی میکروفون بزنید"
        case .connecting: return "در حال وصل شدن…"
        case .recording: return live.isEmpty ? "بگویید؛ می‌شنوم…" : live
        case .finishing: return live.isEmpty ? "در حال نوشتن…" : live
        case .cleaning: return "در حال مرتب کردن متن…"
        }
    }
}

/// The last writings, newest first, kept on the phone only.
public struct RecentDictations: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var text: String
        public var at: Date
    }

    public static let limit = 10
    public private(set) var items: [Item] = []

    public init() {}

    public mutating func add(id: String, text: String, at: Date) {
        guard !text.isEmpty else { return }
        items.removeAll { $0.id == id }
        items.insert(Item(id: id, text: text, at: at), at: 0)
        if items.count > RecentDictations.limit { items.removeLast(items.count - RecentDictations.limit) }
    }

    public static func load(from file: URL) -> RecentDictations {
        guard let data = try? Data(contentsOf: file) else { return RecentDictations() }
        return (try? JSONDecoder().decode(RecentDictations.self, from: data)) ?? RecentDictations()
    }

    public func save(to file: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

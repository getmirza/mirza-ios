import MirzaCore
import UIKit

/// The Mirza keyboard: Persian and English keys, and a microphone key that dictates
/// through the Mirza app (a keyboard may not use the microphone itself).
final class KeyboardViewController: UIInputViewController {
    private static let languageKey = "keyboard_language"
    /// How long the app has to answer a start before the keyboard opens it.
    private static let startWait: TimeInterval = 1.5

    private var language = KeyboardLanguage(rawValue: UserDefaults.standard.string(forKey: KeyboardViewController.languageKey) ?? "") ?? .persian
    private var page = KeyboardPage.letters
    private var shifted = false
    private var shownGlobe = false

    private let store = SharedContainer.store
    private var stateObserver: SignalObserver?
    private var poll: Timer?
    private var deleteTimer: Timer?
    /// A start the app has not answered yet.
    private var pendingStart: (id: String, at: Date)?
    /// Results inserted by this keyboard, also when it may not write to the shared folder.
    private var inserted = Set<String>()
    private var hint: (text: String, until: Date)?

    private let micButton = UIButton(type: .system)
    private let line = UILabel()
    private let rows = UIStackView()

    // MARK: life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.semanticContentAttribute = .forceLeftToRight

        line.font = .systemFont(ofSize: 15)
        line.textColor = .secondaryLabel
        line.textAlignment = .right
        line.numberOfLines = 2
        line.lineBreakMode = .byTruncatingHead

        micButton.layer.cornerRadius = 22
        micButton.tintColor = .white
        micButton.addTarget(self, action: #selector(micPressed), for: .touchUpInside)
        micButton.accessibilityLabel = "دیکته"
        micButton.widthAnchor.constraint(equalToConstant: 64).isActive = true
        micButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let top = UIStackView(arrangedSubviews: [line, micButton])
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 10
        top.semanticContentAttribute = .forceLeftToRight

        rows.axis = .vertical
        rows.spacing = 8
        rows.alignment = .center
        rows.distribution = .fillEqually

        let all = UIStackView(arrangedSubviews: [top, rows])
        all.axis = .vertical
        all.spacing = 6
        all.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(all)
        let height = view.heightAnchor.constraint(equalToConstant: 276)
        height.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            height,
            top.heightAnchor.constraint(equalToConstant: 48),
            all.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            all.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            all.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            all.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
        ])
        buildKeys()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        stateObserver = SignalObserver(name: SharedSignal.state) { [weak self] in self?.refresh() }
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // Known only once the keyboard is on the screen.
        if needsInputModeSwitchKey != shownGlobe { buildKeys() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stateObserver = nil
        poll?.invalidate()
        poll = nil
        stopDeleting()
        // The keyboard is going away: a dictation it started must not run on unseen.
        if let store, [.connecting, .recording].contains(store.readState().phase) { send(.stop) }
    }

    // MARK: keys

    private func buildKeys() {
        shownGlobe = needsInputModeSwitchKey
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let layout = KeyboardLayout.rows(language: language, page: page, shifted: shifted, showsGlobe: shownGlobe)
        // The widest row sets the width of a letter key; narrower rows sit in the middle.
        let widest = layout.map { row in row.reduce(CGFloat(0)) { $0 + (KeyButton.width(of: $1) ?? 3) } }.max() ?? 10
        for keys in layout {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 5
            row.semanticContentAttribute = .forceLeftToRight
            rows.addArrangedSubview(row)
            for key in keys {
                let button = KeyButton(key: key, shiftOn: shifted)
                wire(button)
                row.addArrangedSubview(button)
                if let width = KeyButton.width(of: key) {
                    let constraint = button.widthAnchor.constraint(equalTo: rows.widthAnchor, multiplier: width / widest, constant: -5)
                    constraint.priority = UILayoutPriority(999)
                    constraint.isActive = true
                } else {
                    // The space key takes what is left of a full-width row.
                    button.setContentHuggingPriority(.defaultLow, for: .horizontal)
                    row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                }
            }
        }
    }

    private func wire(_ button: KeyButton) {
        switch button.key {
        case .globe:
            button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        case .delete:
            button.addTarget(self, action: #selector(deleteDown), for: .touchDown)
            button.addTarget(self, action: #selector(stopDeleting), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        default:
            button.addTarget(self, action: #selector(keyPressed(_:)), for: .touchUpInside)
        }
    }

    @objc private func keyPressed(_ button: KeyButton) {
        switch button.key {
        case .character(let text):
            textDocumentProxy.insertText(text)
            if shifted {
                shifted = false
                buildKeys()
            }
        case .space:
            textDocumentProxy.insertText(" ")
        case .halfSpace:
            textDocumentProxy.insertText(KeyboardLayout.halfSpace)
        case .enter:
            textDocumentProxy.insertText("\n")
        case .shift:
            shifted.toggle()
            buildKeys()
        case .page(let page):
            self.page = page
            buildKeys()
        case .language(let language):
            self.language = language
            page = .letters
            shifted = false
            UserDefaults.standard.set(language.rawValue, forKey: KeyboardViewController.languageKey)
            buildKeys()
        case .delete, .globe:
            break
        }
    }

    /// Deletes once, and after a short hold keeps deleting until the finger lifts.
    @objc private func deleteDown() {
        textDocumentProxy.deleteBackward()
        deleteTimer?.invalidate()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
            }
        }
    }

    @objc private func stopDeleting() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    // MARK: dictation

    private var canReachApp: Bool { hasFullAccess && store != nil }

    @objc private func micPressed() {
        let state = store?.readState() ?? SharedState()
        switch MicAction.decide(hasFullAccess: canReachApp, state: state, now: Date()) {
        case .needFullAccess:
            needFullAccess()
        case .openApp:
            openApp()
        case .start:
            let id = UUID().uuidString.lowercased()
            if send(.start, id: id) { pendingStart = (id, Date()) }
        case .stop:
            send(.stop, id: state.dictationId)
        case .wait:
            break
        }
        refresh()
    }

    @discardableResult
    private func send(_ action: KeyboardCommand.Action, id: String? = nil) -> Bool {
        let command = KeyboardCommand(id: id ?? UUID().uuidString.lowercased(), action: action, at: Date())
        guard let store, store.write(command: command) else {
            needFullAccess()
            return false
        }
        SignalObserver.post(SharedSignal.command)
        return true
    }

    private func needFullAccess() {
        say("برای دیکته، در تنظیمات آیفون برای صفحه‌کلید میرزا «اجازهٔ دسترسی کامل» را روشن کنید.")
    }

    private func openApp() {
        pendingStart = nil
        guard let url = URL(string: MirzaConfig.dictateURL), OpenApp.open(url, from: self) else {
            say("برنامهٔ میرزا را باز کنید، دیکته را روشن کنید و برگردید.")
            return
        }
    }

    private func say(_ text: String) {
        hint = (text, Date().addingTimeInterval(SharedNotice.shownFor))
    }

    /// Reads what the app wrote: inserts a finished text, and shows where the dictation is.
    private func refresh() {
        let now = Date()
        let state = store?.readState() ?? SharedState()

        if canReachApp, let store,
           let result = state.resultToInsert(lastInsertedId: store.lastInsertedId, now: now),
           !inserted.contains(result.id) {
            inserted.insert(result.id)
            store.lastInsertedId = result.id
            textDocumentProxy.insertText(PersianText.textToInsert(result.text, before: textDocumentProxy.documentContextBeforeInput))
        }

        if let pending = pendingStart {
            if state.dictationId == pending.id {
                pendingStart = nil
            } else if now.timeIntervalSince(pending.at) > KeyboardViewController.startWait {
                // The app did not answer: its session is gone.
                openApp()
            }
        }

        let alive = state.isSessionAlive(now: now)
        let recording = alive && (state.phase == .connecting || state.phase == .recording)
        let busy = alive && (state.phase == .finishing || state.phase == .cleaning)
        micButton.setImage(UIImage(systemName: recording ? "stop.fill" : busy ? "ellipsis" : "mic.fill"), for: .normal)
        micButton.backgroundColor = recording ? .systemRed : alive ? .systemBlue : .systemGray
        micButton.accessibilityValue = recording ? "در حال شنیدن" : nil

        if let hint, hint.until > now {
            line.text = hint.text
        } else if pendingStart != nil {
            line.text = "در حال وصل شدن…"
        } else {
            line.text = state.keyboardLine(now: now)
        }
    }
}

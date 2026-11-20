import UIKit

/// One key of the keyboard.
final class KeyButton: UIButton {
    let key: Key

    private static let letterColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white
    }
    private static let otherColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.27, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1)
    }

    private var restColor: UIColor {
        switch key {
        case .character, .space, .halfSpace: return KeyButton.letterColor
        default: return KeyButton.otherColor
        }
    }

    init(key: Key, shiftOn: Bool) {
        self.key = key
        super.init(frame: .zero)
        layer.cornerRadius = 5
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 0, height: 1)
        backgroundColor = restColor
        tintColor = .label
        setTitleColor(.label, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 22)
        titleLabel?.adjustsFontSizeToFitWidth = true

        switch key {
        case .character(let text):
            setTitle(text, for: .normal)
            accessibilityLabel = text
        case .shift:
            setImage(UIImage(systemName: shiftOn ? "shift.fill" : "shift"), for: .normal)
            accessibilityLabel = "Shift"
        case .delete:
            setImage(UIImage(systemName: "delete.left"), for: .normal)
            accessibilityLabel = "پاک کردن"
        case .space:
            accessibilityLabel = "فاصله"
        case .enter:
            setImage(UIImage(systemName: "return"), for: .normal)
            accessibilityLabel = "خط بعد"
        case .globe:
            setImage(UIImage(systemName: "globe"), for: .normal)
            accessibilityLabel = "صفحه‌کلید بعدی"
        case .halfSpace:
            small("نیم‌فاصله")
        case .page(let page):
            switch page {
            case .letters: small("ا‌ب‌پ")
            case .numbers: small("۱۲۳")
            case .symbols: small("#+=")
            }
        case .language(let language):
            small(language == .english ? "EN" : "فا")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private func small(_ title: String) {
        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 14)
        accessibilityLabel = title
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? restColor.withAlphaComponent(0.5) : restColor }
    }

    /// The width of a key, in letter keys; `nil` for the space key, which takes what is left.
    static func width(of key: Key) -> CGFloat? {
        switch key {
        case .character: return 1
        case .space: return nil
        case .halfSpace: return 1.7
        case .enter: return 1.9
        default: return 1.35
        }
    }
}

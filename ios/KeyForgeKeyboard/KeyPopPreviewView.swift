import UIKit

/// Floating keycap preview bubble displayed above a pressed key on `.touchDown`.
///
/// Non-interactive and reused across presses for zero per-keystroke allocations.
@MainActor
final class KeyPopPreviewView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.cornerRadius = 10
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)

        label.font = .systemFont(ofSize: 28, weight: .medium)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(character: String, above keyView: UIView, in rootView: UIView, theme: KeyboardTheme) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        backgroundColor = theme.keyBackground
        label.textColor = theme.keyText
        label.text = character
        layer.borderWidth = 0.5
        layer.borderColor = theme.secondaryText.withAlphaComponent(0.35).cgColor

        let keyFrame = keyView.convert(keyView.bounds, to: rootView)
        let width = max(44, keyFrame.width + 14)
        let height: CGFloat = 52
        let x = min(max(keyFrame.midX - width / 2, 4), rootView.bounds.width - width - 4)
        let y = max(2, keyFrame.minY - height - 6)
        frame = CGRect(x: x, y: y, width: width, height: height)

        if superview !== rootView {
            rootView.addSubview(self)
        }
        rootView.bringSubviewToFront(self)
        layer.removeAllAnimations()
        isHidden = false
        alpha = 1.0
        transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        UIView.animate(withDuration: 0.06, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.transform = .identity
        }
    }

    func hide() {
        guard !isHidden else { return }
        if UIAccessibility.isReduceMotionEnabled {
            isHidden = true
            return
        }
        UIView.animate(withDuration: 0.08, delay: 0, options: [.allowUserInteraction]) {
            self.alpha = 0.0
        } completion: { _ in
            if self.alpha == 0.0 {
                self.isHidden = true
                self.alpha = 1.0
            }
        }
    }
}

import UIKit

/// Floating thumb-slide popup pill shown when pressing and holding the `.` key.
@MainActor
final class SymbolPopupView: UIView {
    private let stack = UIStackView()
    private var labels: [UILabel] = []
    private var symbols: [String] = []
    private(set) var selectedIndex: Int = 0

    private var accentColor: UIColor = .systemBlue
    private var textColor: UIColor = .label

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        stack.axis = .horizontal
        stack.spacing = 2
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbols: [String], background: UIColor, textColor: UIColor, accentColor: UIColor) {
        self.symbols = symbols.isEmpty ? [".", ",", "?", "!", "*"] : symbols
        self.textColor = textColor
        self.accentColor = accentColor
        self.backgroundColor = background

        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        labels = self.symbols.map { sym in
            let lbl = UILabel()
            lbl.text = sym
            lbl.font = .systemFont(ofSize: 18, weight: .medium)
            lbl.textAlignment = .center
            lbl.layer.cornerRadius = 6
            lbl.clipsToBounds = true
            stack.addArrangedSubview(lbl)
            return lbl
        }
        selectedIndex = 0
        refreshHighlight()
    }

    func updateSelection(atXInSelf x: CGFloat) {
        guard !labels.isEmpty, bounds.width > 1 else { return }
        let ratio = min(max(x / bounds.width, 0), 0.999)
        let idx = Int(ratio * CGFloat(labels.count))
        if idx != selectedIndex {
            selectedIndex = idx
            refreshHighlight()
        }
    }

    var selectedSymbol: String? {
        guard selectedIndex >= 0 && selectedIndex < symbols.count else { return nil }
        return symbols[selectedIndex]
    }

    private func refreshHighlight() {
        for (idx, lbl) in labels.enumerated() {
            let active = (idx == selectedIndex)
            lbl.backgroundColor = active ? accentColor : .clear
            lbl.textColor = active ? .white : textColor
        }
    }
}

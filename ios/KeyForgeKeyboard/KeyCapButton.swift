import UIKit

/// Tactile 2.5D/3D mechanical keycap button rendered purely with `CALayer` / `CAGradientLayer`.
///
/// Supports `mechanical_3d` (sculpted skirt + vertical gradient + top specular rim + 2 pt press travel),
/// `liquid_glass` (translucent frosted fill + specular rim), and `flat_modern`.
@MainActor
final class KeyCapButton: UIButton {
    private let skirtLayer = CALayer()
    private let faceContainer = CALayer()
    private let faceGradient = CAGradientLayer()
    private let topSpecularRim = CALayer()
    private var subHintLabel: UILabel?
    var secondarySymbol: String?

    private var styleID: String = "mechanical_3d"
    private var baseFill: UIColor = .systemBackground
    private var keyCornerRadius: CGFloat = 7.0
    private var showBorder: Bool = false
    private var borderTint: UIColor = .secondaryLabel
    private var isDepressed: Bool = false

    private let skirtDepth: CGFloat = 2.8

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        layer.masksToBounds = false

        skirtLayer.masksToBounds = true
        faceContainer.masksToBounds = true

        layer.insertSublayer(skirtLayer, at: 0)
        layer.insertSublayer(faceContainer, at: 1)
        faceContainer.addSublayer(faceGradient)
        faceContainer.addSublayer(topSpecularRim)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        title: String,
        fontSize: CGFloat,
        fill: UIColor,
        textColor: UIColor,
        secondaryText: UIColor,
        cornerRadius: CGFloat,
        styleID: String,
        showBorder: Bool,
        subLabel: String?
    ) {
        self.styleID = styleID
        self.baseFill = fill
        self.keyCornerRadius = cornerRadius
        self.showBorder = showBorder
        self.borderTint = secondaryText

        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: fontSize, weight: .regular)
        setTitleColor(textColor, for: .normal)
        backgroundColor = .clear

        if let sub = subLabel {
            let hint = subHintLabel ?? {
                let lbl = UILabel()
                lbl.font = .systemFont(ofSize: 9, weight: .medium)
                lbl.isUserInteractionEnabled = false
                lbl.isAccessibilityElement = false
                lbl.translatesAutoresizingMaskIntoConstraints = false
                addSubview(lbl)
                NSLayoutConstraint.activate([
                    lbl.topAnchor.constraint(equalTo: topAnchor, constant: 2),
                    lbl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
                ])
                subHintLabel = lbl
                return lbl
            }()
            hint.text = sub
            hint.textColor = secondaryText
            hint.isHidden = false
        } else {
            subHintLabel?.isHidden = true
        }

        applyLayerAppearance()
        setNeedsLayout()
    }

    func setDepressed(_ depressed: Bool) {
        guard isDepressed != depressed else { return }
        isDepressed = depressed
        if UIAccessibility.isReduceMotionEnabled {
            layoutKeycapLayers()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(depressed ? 0.045 : 0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        layoutKeycapLayers()
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutKeycapLayers()
        if let lbl = titleLabel {
            bringSubviewToFront(lbl)
        }
        if let hint = subHintLabel {
            bringSubviewToFront(hint)
        }
    }

    private func applyLayerAppearance() {
        let cr = keyCornerRadius
        skirtLayer.cornerRadius = cr
        faceContainer.cornerRadius = cr

        switch styleID {
        case "flat_modern":
            skirtLayer.isHidden = true
            topSpecularRim.isHidden = true
            faceGradient.colors = [baseFill.cgColor, baseFill.cgColor]
            faceContainer.borderWidth = showBorder ? 0.5 : 0
            faceContainer.borderColor = borderTint.withAlphaComponent(0.35).cgColor
            layer.shadowOpacity = 0.08
            layer.shadowRadius = 1.0
            layer.shadowOffset = CGSize(width: 0, height: 1)
            layer.shadowColor = UIColor.black.cgColor

        case "liquid_glass":
            skirtLayer.isHidden = true
            topSpecularRim.isHidden = false
            let topTint = baseFill.withAlphaComponent(0.62)
            let botTint = baseFill.withAlphaComponent(0.46)
            faceGradient.colors = [topTint.cgColor, botTint.cgColor]
            topSpecularRim.backgroundColor = UIColor.white.withAlphaComponent(0.32).cgColor
            faceContainer.borderWidth = 0.75
            faceContainer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor
            layer.shadowOpacity = 0.16
            layer.shadowRadius = 3.0
            layer.shadowOffset = CGSize(width: 0, height: 2)
            layer.shadowColor = UIColor.black.cgColor

        default: // "mechanical_3d"
            skirtLayer.isHidden = false
            topSpecularRim.isHidden = false
            let topColor = Self.adjustBrightness(of: baseFill, delta: 0.06)
            let bottomColor = Self.adjustBrightness(of: baseFill, delta: -0.04)
            let skirtColor = Self.adjustBrightness(of: baseFill, delta: -0.18)

            skirtLayer.backgroundColor = skirtColor.cgColor
            faceGradient.colors = [topColor.cgColor, bottomColor.cgColor]
            faceGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
            faceGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
            topSpecularRim.backgroundColor = UIColor.white.withAlphaComponent(0.24).cgColor

            faceContainer.borderWidth = showBorder ? 0.5 : 0.4
            faceContainer.borderColor = UIColor.white.withAlphaComponent(showBorder ? 0.16 : 0.08).cgColor

            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.28
            layer.shadowRadius = 2.0
            layer.shadowOffset = CGSize(width: 0, height: 2.0)
        }
    }

    private func layoutKeycapLayers() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        layer.shadowPath = UIBezierPath(roundedRect: b, cornerRadius: keyCornerRadius).cgPath

        if styleID == "mechanical_3d" {
            let travel: CGFloat = isDepressed ? 2.0 : 0.0
            skirtLayer.frame = CGRect(x: 0, y: skirtDepth, width: b.width, height: max(1, b.height - skirtDepth))
            let faceFrame = CGRect(x: 0, y: travel, width: b.width, height: max(1, b.height - skirtDepth))
            faceContainer.frame = faceFrame
            faceGradient.frame = faceContainer.bounds
            topSpecularRim.frame = CGRect(x: keyCornerRadius * 0.4, y: 0.5, width: max(0, faceFrame.width - keyCornerRadius * 0.8), height: 0.75)
            layer.shadowOpacity = isDepressed ? 0.08 : 0.28
            layer.shadowOffset = CGSize(width: 0, height: isDepressed ? 0.5 : 2.0)
        } else {
            let travel: CGFloat = isDepressed ? 1.0 : 0.0
            faceContainer.frame = CGRect(x: 0, y: travel, width: b.width, height: b.height)
            faceGradient.frame = faceContainer.bounds
            topSpecularRim.frame = CGRect(x: keyCornerRadius * 0.4, y: 0.5, width: max(0, b.width - keyCornerRadius * 0.8), height: 0.75)
        }
    }

    private static func adjustBrightness(of color: UIColor, delta: CGFloat) -> UIColor {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return UIColor(
                red: min(max(r + delta, 0), 1),
                green: min(max(g + delta, 0), 1),
                blue: min(max(b + delta, 0), 1),
                alpha: a
            )
        }
        return color
    }
}

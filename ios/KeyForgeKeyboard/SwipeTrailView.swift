import UIKit

/// Lightweight CALayer overlay rendering customizable real-time swipe trails.
///
/// Supports four styles: `neon`, `ribbon`, `gradient`, and `dashed`.
/// Zero idle timers or redraws; clears and fades immediately on touch lift.
@MainActor
final class SwipeTrailView: UIView {
    private let glowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private let gradientLayer = CAGradientLayer()
    private let gradientMask = CAShapeLayer()

    private var points: [CGPoint] = []
    var trailStyle: String = "neon"
    var trailColor: UIColor = .systemBlue
    var trailWidth: CGFloat = 6.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        for shape in [glowLayer, coreLayer, gradientMask] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
        }

        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.mask = gradientMask

        layer.addSublayer(glowLayer)
        layer.addSublayer(coreLayer)
        layer.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glowLayer.frame = bounds
        coreLayer.frame = bounds
        gradientLayer.frame = bounds
        gradientMask.frame = bounds
    }

    func beginTrail(at point: CGPoint) {
        layer.removeAllAnimations()
        alpha = 1.0
        points.removeAll(keepingCapacity: true)
        points.append(point)
        applyStyle()
        redrawPath()
    }

    func appendPoint(_ point: CGPoint) {
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 2.5 {
            return
        }
        if points.count > 48 {
            points.removeFirst()
        }
        points.append(point)
        redrawPath()
    }

    func endTrail() {
        guard !points.isEmpty else { return }
        if UIAccessibility.isReduceMotionEnabled {
            clearImmediately()
            return
        }
        UIView.animate(withDuration: 0.18, animations: {
            self.alpha = 0.0
        }, completion: { _ in
            self.clearImmediately()
        })
    }

    func clearImmediately() {
        points.removeAll(keepingCapacity: false)
        glowLayer.path = nil
        coreLayer.path = nil
        gradientMask.path = nil
        alpha = 1.0
    }

    private func applyStyle() {
        let w = min(max(trailWidth, 3.0), 12.0)
        glowLayer.isHidden = true
        coreLayer.isHidden = true
        gradientLayer.isHidden = true
        glowLayer.lineDashPattern = nil
        coreLayer.lineDashPattern = nil
        glowLayer.shadowOpacity = 0

        switch trailStyle {
        case "ribbon":
            coreLayer.isHidden = false
            coreLayer.strokeColor = trailColor.withAlphaComponent(0.88).cgColor
            coreLayer.lineWidth = w
        case "dashed":
            coreLayer.isHidden = false
            coreLayer.strokeColor = trailColor.withAlphaComponent(0.92).cgColor
            coreLayer.lineWidth = w * 0.85
            coreLayer.lineDashPattern = [NSNumber(value: Double(w * 1.6)), NSNumber(value: Double(w * 1.2))]
        case "gradient":
            gradientLayer.isHidden = false
            gradientLayer.colors = [
                UIColor.systemCyan.cgColor,
                trailColor.cgColor,
                UIColor.systemPurple.cgColor
            ]
            gradientMask.strokeColor = UIColor.white.cgColor
            gradientMask.lineWidth = w
        default: // "neon"
            glowLayer.isHidden = false
            coreLayer.isHidden = false
            glowLayer.strokeColor = trailColor.withAlphaComponent(0.85).cgColor
            glowLayer.lineWidth = w * 1.3
            glowLayer.shadowColor = trailColor.cgColor
            glowLayer.shadowRadius = w * 1.5
            glowLayer.shadowOpacity = 0.95
            glowLayer.shadowOffset = .zero

            coreLayer.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
            coreLayer.lineWidth = max(2.0, w * 0.45)
        }
    }

    private func redrawPath() {
        guard points.count >= 2 else {
            glowLayer.path = nil
            coreLayer.path = nil
            gradientMask.path = nil
            return
        }
        let path = UIBezierPath()
        path.move(to: points[0])
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, controlPoint: prev)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        let cg = path.cgPath
        glowLayer.path = cg
        coreLayer.path = cg
        gradientMask.path = cg
    }
}

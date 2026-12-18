import UIKit

/// WCAG 2.2 AA (>= 4.5:1 text contrast) keyboard themes plus full custom color overrides.
struct KeyboardTheme {
    let id: String
    let background: UIColor
    let keyBackground: UIColor
    let specialKeyBackground: UIColor
    let keyText: UIColor
    let accentBackground: UIColor
    let accentText: UIColor
    let secondaryText: UIColor

    static func color(fromHex hex: String?, fallback: UIColor) -> UIColor {
        guard let hex else { return fallback }
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return fallback }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    private static func relativeLuminance(of color: UIColor) -> CGFloat {
        func linearize(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if !color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            if let rgb = color.cgColor.converted(
                to: CGColorSpaceCreateDeviceRGB(),
                intent: .defaultIntent,
                options: nil
            ),
               let comps = rgb.components, comps.count >= 3 {
                r = comps[0]
                g = comps[1]
                b = comps[2]
            } else {
                return 0.0
            }
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    static func resolve(
        _ id: String,
        customBgHex: String? = nil,
        customKeyHex: String? = nil,
        customSpecialHex: String? = nil,
        customTextHex: String? = nil,
        customAccentHex: String? = nil
    ) -> KeyboardTheme {
        switch id {
        case "custom":
            let base = resolve("obsidian")
            let accent = color(fromHex: customAccentHex, fallback: base.accentBackground)
            let accentText: UIColor = relativeLuminance(of: accent) > 0.55 ? .black : .white
            return KeyboardTheme(
                id: "custom",
                background: color(fromHex: customBgHex, fallback: base.background),
                keyBackground: color(fromHex: customKeyHex, fallback: base.keyBackground),
                specialKeyBackground: color(fromHex: customSpecialHex, fallback: base.specialKeyBackground),
                keyText: color(fromHex: customTextHex, fallback: base.keyText),
                accentBackground: accent,
                accentText: accentText,
                secondaryText: color(fromHex: customTextHex, fallback: base.keyText).withAlphaComponent(0.65)
            )
        case "obsidian":
            return KeyboardTheme(
                id: "obsidian",
                background: UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0),
                keyBackground: UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0),
                specialKeyBackground: UIColor(red: 0.10, green: 0.12, blue: 0.15, alpha: 1.0),
                keyText: UIColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1.0),
                accentBackground: UIColor(red: 0.04, green: 0.52, blue: 0.72, alpha: 1.0),
                accentText: .white,
                secondaryText: UIColor(red: 0.68, green: 0.73, blue: 0.80, alpha: 1.0)
            )
        case "nord":
            return KeyboardTheme(
                id: "nord",
                background: UIColor(red: 0.18, green: 0.20, blue: 0.25, alpha: 1.0),
                keyBackground: UIColor(red: 0.26, green: 0.30, blue: 0.37, alpha: 1.0),
                specialKeyBackground: UIColor(red: 0.23, green: 0.26, blue: 0.32, alpha: 1.0),
                keyText: UIColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1.0),
                accentBackground: UIColor(red: 0.37, green: 0.51, blue: 0.67, alpha: 1.0),
                accentText: .white,
                secondaryText: UIColor(red: 0.85, green: 0.87, blue: 0.91, alpha: 1.0)
            )
        case "high_contrast":
            return KeyboardTheme(
                id: "high_contrast",
                background: .black,
                keyBackground: UIColor(white: 0.12, alpha: 1.0),
                specialKeyBackground: UIColor(white: 0.20, alpha: 1.0),
                keyText: .white,
                accentBackground: UIColor(red: 0.0, green: 0.45, blue: 0.90, alpha: 1.0),
                accentText: .white,
                secondaryText: UIColor(white: 0.85, alpha: 1.0)
            )
        default:
            return KeyboardTheme(
                id: "system",
                background: .secondarySystemBackground,
                keyBackground: .systemBackground,
                specialKeyBackground: .systemGray4,
                keyText: .label,
                accentBackground: .systemBlue,
                accentText: .white,
                secondaryText: .secondaryLabel
            )
        }
    }
}

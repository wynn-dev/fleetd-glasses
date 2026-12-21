import SwiftUI

// fleetd's palette (the phone app's theme.ts): neutral greys with a little blue-black in them, one accent that is
// near-black by day and near-white at night, and each bot's own tint. Colour carries meaning, never decoration.
enum Theme {
    static let ground = Color(light: 0xF4F5F7, dark: 0x000000)
    static let cell = Color(light: 0xFFFFFF, dark: 0x1A1B1F)
    static let thread = Color(light: 0xFFFFFF, dark: 0x000000)
    static let label = Color(light: 0x0B0D10, dark: 0xECEDF0)
    static let secondary = Color(light: 0x5C626B, dark: 0x9A9FA8)
    static let tertiary = Color(light: 0xABB0B7, dark: 0x5A5F67)
    static let separator = Color(light: 0x0F1720, dark: 0xFFFFFF, lightAlpha: 0.12, darkAlpha: 0.12)
    static let accent = Color(light: 0x0B0D10, dark: 0xF3F4F6)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x0C0E11)
    static let accentSoft = Color(light: 0x0B0D10, dark: 0xF3F4F6, lightAlpha: 0.07, darkAlpha: 0.12)
    /// The person's own bubble.
    static let mine = Color(light: 0x0B0D10, dark: 0x3E4148)
    static let onMine = Color(light: 0xFFFFFF, dark: 0xF3F4F6)
    static let bubble = Color(light: 0xF2F3F4, dark: 0x1C1D21)
    static let danger = Color(light: 0xFF3B30, dark: 0xFF453A)
    static let success = Color(light: 0x34C759, dark: 0x30D158)
    static let warning = Color(light: 0xFF9500, dark: 0xFF9F0A)

    private static let tints: [(light: UInt32, dark: UInt32)] = [
        (0x007AFF, 0x0A84FF), (0x34C759, 0x30D158), (0xFF9500, 0xFF9F0A), (0xAF52DE, 0xBF5AF2), (0xFF2D55, 0xFF375F),
        (0x30B0C7, 0x40C8E0), (0x5856D6, 0x5E5CE6), (0xA2845E, 0xAC8E68), (0x00C7BE, 0x66D4CF), (0xFF3B30, 0xFF453A),
    ]

    private static let named: [String: (light: UInt32, dark: UInt32)] = [
        "mono": (0x0B0D10, 0xECEDF0), "brown": (0xA2845E, 0xAC8E68), "red": (0xFF3B30, 0xFF453A),
        "orange": (0xFF9500, 0xFF9F0A), "amber": (0xFFB800, 0xFFCC00), "green": (0x34C759, 0x30D158),
        "teal": (0x30B0C7, 0x40C8E0), "blue": (0x007AFF, 0x0A84FF), "purple": (0xAF52DE, 0xBF5AF2),
        "pink": (0xFF2D55, 0xFF375F), "grey": (0x8E8E93, 0x98989D),
    ]

    /// A bot's tint: its own colour, else one picked steadily from its title.
    static func tint(_ color: String?, title: String) -> Color {
        if let color, let pair = named[color] { return Color(light: pair.light, dark: pair.dark) }
        let sum = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        let pair = tints[sum % tints.count]
        return Color(light: pair.light, dark: pair.dark)
    }
}

extension Color {
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: darkAlpha) : UIColor(hex: light, alpha: lightAlpha)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

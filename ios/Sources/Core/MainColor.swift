import Foundation

/// A colour the user can choose for the app, with a readable version for light and for dark mode.
struct MainColor: Identifiable, Equatable {
    /// What is saved: a name, or six hex digits for the user's own colour.
    let id: String
    /// The colour as it was chosen.
    let base: UInt32
    /// White text can be read on this one, and it on white.
    let light: UInt32
    /// Black text can be read on this one, and it on black.
    let dark: UInt32

    static let orange = MainColor("orange", base: 0xFF9A1F, light: 0xB34700, dark: 0xFF9A1F)
    static let presets: [MainColor] = [
        orange,
        MainColor("red", 0xFF3B30),
        MainColor("pink", 0xFF2D87),
        MainColor("purple", 0xAF52DE),
        MainColor("blue", 0x2F7BFF),
        MainColor("green", 0x34C759),
    ]

    private init(_ id: String, base: UInt32, light: UInt32, dark: UInt32) {
        self.id = id
        self.base = base
        self.light = light
        self.dark = dark
    }
    private init(_ id: String, _ base: UInt32) {
        self.init(id, base: base, light: MainColor.forLightMode(base), dark: MainColor.forDarkMode(base))
    }
    /// Any colour the user likes.
    init(custom rgb: UInt32) {
        let color = rgb & 0xFFFFFF
        self.init(String(format: "%06X", color), color)
    }

    /// Orange when nothing useful was saved.
    static func saved(_ text: String?) -> MainColor {
        guard let text else { return orange }
        if let preset = presets.first(where: { $0.id == text }) { return preset }
        guard text.count == 6, text.allSatisfy({ $0.isHexDigit }), let rgb = UInt32(text, radix: 16) else { return orange }
        return MainColor(custom: rgb)
    }

    var name: String { id.capitalized }
    var isCustom: Bool { !MainColor.presets.contains(self) }

    // MARK: Contrast

    /// Darkened only as far as needed: at least 4.5 to 1 with white.
    static func forLightMode(_ rgb: UInt32) -> UInt32 { adjusted(rgb, toward: 0x000000, against: 0xFFFFFF, atLeast: 4.5) }
    /// Lightened only as far as needed: at least 7 to 1 with black.
    static func forDarkMode(_ rgb: UInt32) -> UInt32 { adjusted(rgb, toward: 0xFFFFFF, against: 0x000000, atLeast: 7) }

    /// From 1 (the same) to 21 (black and white), as in the web's accessibility rules.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func adjusted(_ rgb: UInt32, toward end: UInt32, against text: UInt32, atLeast wanted: Double) -> UInt32 {
        for step in 0..<100 {
            let color = blend(rgb, end, Double(step) / 100)
            if contrast(color, text) >= wanted { return color }
        }
        return end
    }

    private static func part(_ rgb: UInt32, _ shift: UInt32) -> Double { Double((rgb >> shift) & 255) }

    private static func blend(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
        var mixed: UInt32 = 0
        let shifts: [UInt32] = [16, 8, 0]
        for shift in shifts {
            let from = part(a, shift), to = part(b, shift)
            let value = (from + (to - from) * amount).rounded()
            mixed |= UInt32(value) << shift
        }
        return mixed
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ shift: UInt32) -> Double {
            let c = part(rgb, shift) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let red = linear(16), green = linear(8), blue = linear(0)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}

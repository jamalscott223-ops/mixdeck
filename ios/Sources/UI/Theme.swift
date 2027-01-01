import Observation
import SwiftUI

/// The app's main colour. Views that use `.accent` redraw when it changes. Nothing is rebuilt, so the music plays on.
@Observable
final class Theme {
    static let key = "mainColor"
    static let shared = Theme()

    private(set) var main: MainColor
    /// What `.accent` stands for.
    private(set) var accent: Color
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        let saved = MainColor.saved(defaults.string(forKey: Theme.key))
        self.defaults = defaults
        self.main = saved
        self.accent = Color.deck(light: saved.light, dark: saved.dark)
    }

    func choose(_ new: MainColor) {
        guard new != main else { return }
        main = new
        accent = Color.deck(light: new.light, dark: new.dark)
        defaults.set(new.id, forKey: Theme.key)
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
    }
    /// Colours an iPhone can show but sRGB can't are moved to the nearest one it can.
    var rgb: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        var all: UInt32 = 0
        for part in [r, g, b] {
            let value = (min(1, max(0, part)) * 255).rounded()
            all = (all << 8) | UInt32(value)
        }
        return all
    }
}

/// The colours to choose from, as rows in Settings.
struct MainColorRows: View {
    @ScaledMetric private var scaled: CGFloat = 44
    /// Never smaller than a finger needs.
    private var side: CGFloat { min(80, max(44, scaled)) }

    private var own: Binding<Color> {
        Binding(get: { Color(rgb: Theme.shared.main.base) }, set: { Theme.shared.choose(MainColor(custom: $0.rgb)) })
    }

    var body: some View {
        let chosen = Theme.shared.main
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Main Color")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: side), spacing: Space.s)], spacing: Space.s) {
                ForEach(MainColor.presets) { color in swatch(color, isOn: color == chosen) }
            }
        }
        .padding(.vertical, Space.xs)
        ColorPicker(selection: own, supportsOpacity: false) {
            HStack(spacing: Space.s) {
                Text("Any Color")
                if chosen.isCustom { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.accent).accessibilityLabel("Selected") }
            }
        }
    }

    private func swatch(_ color: MainColor, isOn: Bool) -> some View {
        Button { Theme.shared.choose(color) } label: {
            Circle().fill(Color.deck(light: color.light, dark: color.dark))
                .overlay {
                    // White in light mode and black in dark mode, like the text on large buttons.
                    if isOn { Image(systemName: "checkmark").font(.headline).foregroundStyle(Color(uiColor: .systemBackground)) }
                }
                .frame(width: side, height: side)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(color.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

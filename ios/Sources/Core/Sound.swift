import Foundation

/// The ten-band equalizer and how long songs overlap. Everything starts out off.
struct SoundSettings: Codable, Equatable {
    struct Preset: Codable, Equatable, Identifiable {
        var name: String
        var bands: [Double]
        var id: String { name }
    }

    var isEqualizerOn = false
    /// Decibels for each of `frequencies`, -12 to 12.
    var bands = Self.flat
    /// Seconds two songs overlap. 0 is off.
    var crossfade = 0
    var saved: [Preset] = []

    static let frequencies = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let flat = [Double](repeating: 0, count: 10)
    static let range = -12.0...12.0
    static let longest = 12

    static let presets = [
        Preset(name: "Flat", bands: flat),
        Preset(name: "Bass Boost", bands: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Deep Bass", bands: [8, 6, 3, 0, -1, -1, 0, 0, 1, 1]),
        Preset(name: "Less Bass", bands: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Hip-Hop", bands: [5, 4, 2, 3, -1, -1, 1, 0, 2, 3]),
        Preset(name: "Pop", bands: [-1, 0, 1, 3, 4, 4, 2, 0, -1, -1]),
        Preset(name: "Rock", bands: [5, 4, 3, 1, -1, -1, 1, 3, 4, 4]),
        Preset(name: "Electronic", bands: [5, 4, 1, 0, -2, 1, 1, 2, 4, 5]),
        Preset(name: "R&B", bands: [3, 6, 5, 1, -2, -1, 2, 2, 3, 3]),
        Preset(name: "Vocals", bands: [-2, -3, -2, 1, 4, 4, 3, 2, 1, -1]),
        Preset(name: "Treble Boost", bands: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        Preset(name: "Late Night", bands: [-4, -3, -1, 1, 2, 2, 2, 1, -1, -3]),
    ]

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEqualizerOn = (try? c.decode(Bool.self, forKey: .isEqualizerOn)) ?? false
        bands = Self.tidy((try? c.decode([Double].self, forKey: .bands)) ?? Self.flat)
        crossfade = min(Self.longest, max(0, (try? c.decode(Int.self, forKey: .crossfade)) ?? 0))
        saved = ((try? c.decode([Preset].self, forKey: .saved)) ?? []).map { Preset(name: $0.name, bands: Self.tidy($0.bands)) }
    }

    /// Exactly ten numbers the equalizer can use.
    static func tidy(_ bands: [Double]) -> [Double] {
        guard bands.count == frequencies.count else { return flat }
        return bands.map { $0.isFinite ? min(range.upperBound, max(range.lowerBound, $0)) : 0 }
    }

    var isOn: Bool { isEqualizerOn || crossfade > 0 }
    var active: [Double] { isEqualizerOn ? Self.tidy(bands) : Self.flat }
    /// Turned down by as much as the loudest band is turned up, so loud songs don't crackle.
    var headroom: Double { -max(0, active.max() ?? 0) }
    var presetName: String { (Self.presets + saved).first { $0.bands == bands }?.name ?? "Custom" }

    mutating func save(as name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !Self.presets.contains(where: { $0.name.lowercased() == name.lowercased() }) else { return }
        saved.removeAll { $0.name.lowercased() == name.lowercased() }
        saved.append(Preset(name: name, bands: bands))
    }

    private static let key = "sound"
    static func load() -> SoundSettings {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SoundSettings.self, from: $0) } ?? SoundSettings()
    }
    func store() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

/// When a song makes way for the next one.
enum Handover: Equatable {
    case stay, getReady, go
    /// `early` is how many seconds before its end the song makes way.
    static func at(left: Double, duration: Double, early: Double) -> Handover {
        guard early > 0, duration > 90, left > 0 else { return .stay }
        if left <= early { return .go }
        return left <= early + 12 ? .getReady : .stay
    }
}

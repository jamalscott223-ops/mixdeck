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
    /// The sliders as the user last set them by hand, so trying a preset doesn't lose them.
    var custom: [Double]?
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
        custom = (try? c.decode([Double].self, forKey: .custom)).map(Self.tidy)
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

    /// Moves one slider. The result is the user's own equalizer.
    mutating func set(_ band: Int, to gain: Double) {
        guard bands.indices.contains(band) else { return }
        bands[band] = gain
        custom = bands
    }

    /// The few choices of the easy equalizer, each of them a preset.
    static let easy = [(label: "Normal", preset: "Flat"), (label: "More Bass", preset: "Bass Boost"), (label: "Clear Vocals", preset: "Vocals"), (label: "More Treble", preset: "Treble Boost")]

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

/// How one song goes into another. Auto DJ makes its own, and the user can save one for any two songs.
struct SongMix: Codable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case auto, blend, roll, smooth, bass, filter, echo, cut
        var id: Self { self }
        var label: String {
            switch self {
            case .auto: "Automatic"
            case .blend: "DJ Blend"
            case .roll: "Loop Drop"
            case .smooth: "Smooth Fade"
            case .bass: "Bass Swap"
            case .filter: "Filter"
            case .echo: "Echo Out"
            case .cut: "Quick Cut"
            }
        }
        var about: String {
            switch self {
            case .auto: "Mixdeck picks what fits the two songs."
            case .blend: "Both songs play together at one tempo, and halfway the bass and the voices swap over."
            case .roll: "The end of the song loops faster and faster, then the next one drops in."
            case .smooth: "One song fades out while the other fades in."
            case .bass: "Both play together, and halfway the bass jumps from one to the other."
            case .filter: "One song thins out while the other opens up. Good for songs that don’t match."
            case .echo: "The first song stops and its echo rings into the next."
            case .cut: "Straight into the next song at the end of the overlap."
            }
        }
    }
    var style = Style.auto
    var seconds = 16.0
    /// Where in the first song the transition begins. Nil is near its end.
    var leaveAt: Double?
    /// Where the next song begins. Nil is its start.
    var startAt: Double?
    /// Speeds the next song up or down a little so the beats fall together, when they are close enough.
    var matchesBeat = true

    static let lengths = 2.0...30.0
    enum CodingKeys: String, CodingKey { case style, seconds, leaveAt, startAt, matchesBeat }

    static func key(_ from: String, _ to: String) -> String { from + "|" + to }
    static func songs(in key: String) -> (from: String, to: String)? {
        let parts = key.split(separator: "|").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    static func summary(style: String, matched: Bool, from: Double, to: Double) -> String {
        let name = (Style(rawValue: style) ?? .auto).label
        return matched ? "\(name), beats matched at \(Int(from.rounded())) BPM" : name
    }
}

extension SongMix {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        style = r.value(.style, or: .auto)
        seconds = min(Self.lengths.upperBound, max(Self.lengths.lowerBound, r.value(.seconds, or: 16)))
        leaveAt = r.maybe(.leaveAt)
        startAt = r.maybe(.startAt)
        matchesBeat = r.value(.matchesBeat, or: true)
    }
}

/// What the user wrote about a moment in a song.
struct SongComment: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Seconds into the song.
    var at: Double
    var text: String
    var date = Date()

    /// How long a comment stays on screen while the song plays.
    static let shown = 5.0
    static let longest = 500
    /// The latest one whose moment it is.
    static func current(_ all: [SongComment], at now: Double) -> SongComment? {
        all.filter { now >= $0.at && now < $0.at + shown }.max { ($0.at, $0.date) < ($1.at, $1.date) }
    }
}

/// When a song makes way for the next one.
enum Handover: Equatable {
    case stay, getReady, go
    /// `early` is how many seconds of the song the transition needs. `leaveAt` is the user's own place for it.
    static func at(_ now: Double, duration: Double, early: Double, leaveAt: Double? = nil) -> Handover {
        guard early > 0, duration > 45, now < duration else { return .stay }
        let end = duration - min(early, duration / 3)
        // Past the user's place, as after a jump, the song plays on to its end.
        let leave = leaveAt.map { $0 < end && now < $0 + 3 ? $0 : end } ?? end
        if now >= leave { return .go }
        // Early, so the next song is known by the time the user jumps ahead or presses Mix Now.
        return now >= min(12, leave - 45) ? .getReady : .stay
    }
}

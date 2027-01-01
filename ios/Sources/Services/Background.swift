import AVFoundation
import MediaPlayer
import UIKit

/// Keeps Mixdeck awake while music plays with the phone locked or another app open. iOS suspends an app that makes no
/// sound, which would stop the queue between two songs, so a silent loop runs until the music stops.
@MainActor
final class KeepAwake {
    private var silence: AVAudioPlayer?

    /// Playback that carries on with the ring switch off. Mixing keeps this session from interrupting the web player's own.
    static func prepare() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
    }

    /// False after a phone call too, because iOS stops the sound then.
    var isOn: Bool { silence?.isPlaying == true }

    func start() {
        guard !isOn else { return }
        Self.prepare()
        try? AVAudioSession.sharedInstance().setActive(true)
        silence = try? AVAudioPlayer(data: Self.second)
        silence?.numberOfLoops = -1
        silence?.play()
    }
    func stop() { silence?.stop(); silence = nil }

    /// One second of silence as a WAV file: 8,000 samples of 16 bits, one channel.
    private static let second: Data = {
        let size: UInt32 = 16_000
        var d = Data()
        func add(_ word: String) { d.append(contentsOf: Array(word.utf8)) }
        func add(_ n: UInt32) { withUnsafeBytes(of: n.littleEndian) { d.append(contentsOf: $0) } }
        add("RIFF"); add(36 + size); add("WAVEfmt "); add(16)
        add(0x0001_0001)   // plain samples, one channel
        add(8_000); add(size)
        add(0x0010_0002)   // two bytes a sample, 16 bits
        add("data"); add(size)
        d.append(Data(count: Int(size)))
        return d
    }()
}

/// The song and buttons on the lock screen and in Control Center.
@MainActor
final class LockScreen {
    private var artwork: (url: URL, image: MPMediaItemArtwork)?
    private var loading: Task<Void, Never>?
    /// The cover that is being loaded.
    private var wanted: URL?

    func connect(play: @escaping @MainActor () -> Void, pause: @escaping @MainActor () -> Void, toggle: @escaping @MainActor () -> Void, next: @escaping @MainActor () -> Void,
                 back: @escaping @MainActor () -> Void, seek: @escaping @MainActor (Double) -> Void) {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            command.addTarget { _ in
                Task { @MainActor in action() }
                return .success
            }
        }
        add(center.playCommand, play)
        add(center.pauseCommand, pause)
        add(center.togglePlayPauseCommand, toggle)   // the button on wired headphones
        add(center.nextTrackCommand, next)
        add(center.previousTrackCommand, back)
        center.changePlaybackPositionCommand.addTarget { event in
            guard let to = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in seek(to) }
            return .success
        }
    }

    func show(_ song: Song?, position: Double, duration: Double, isPlaying: Bool, rate: Double = 1) {
        guard let song else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position, MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork, artwork.url == song.thumbnail { info[MPMediaItemPropertyArtwork] = artwork.image } else { load(song) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// The large cover, because a car or the lock screen shows it big. Not every video has one, so the small one stands by.
    private func load(_ song: Song) {
        guard let small = song.thumbnail else { loading?.cancel(); wanted = nil; return }
        guard wanted != small else { return }   // already on its way
        loading?.cancel()
        wanted = small
        let sources = [song.largeThumbnail, small].compactMap { $0 }
        loading = Task { [weak self] in
            var found: UIImage?
            for source in sources where found == nil {
                // A missing cover comes with a grey picture of its own.
                if let (data, response) = try? await URLSession.shared.data(from: source), (response as? HTTPURLResponse)?.statusCode == 200 { found = UIImage(data: data) }
            }
            guard !Task.isCancelled, let self else { return }
            self.wanted = nil
            guard let image = found else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artwork = (url: small, image: art)
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo
            info?[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }
}

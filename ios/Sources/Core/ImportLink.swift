import Foundation

/// What a pasted share link points to.
enum ImportLink: Equatable {
    case youtubePlaylist(String)
    case youtubeVideo(String)
    case spotifyPlaylist(String)
    /// A share link that must be followed to find the real address.
    case shortLink(URL)
    /// A service we recognise but cannot read from its link.
    case unsupported(UnsupportedService)

    static func parse(_ text: String) -> ImportLink? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Share sheets often add words around the link.
        let around = CharacterSet(charactersIn: "()<>[]\"'“”‘’,;.!")
        let words = raw.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: around) }
        let word = words.first { $0.contains("://") || $0.hasPrefix("spotify:") } ?? words.first { $0.contains(".") } ?? raw
        if word.hasPrefix("spotify:playlist:") { return id(String(word.dropFirst(17))).map(ImportLink.spotifyPlaylist) }
        guard let url = URL(string: word.contains("://") ? word : "https://" + word),
              let scheme = url.scheme?.lowercased(), var host = url.host?.lowercased() else { return nil }
        if scheme == "musi" { return .unsupported(.musi) }
        guard scheme == "https" || scheme == "http" else { return nil }
        for prefix in ["www.", "m."] where host.hasPrefix(prefix) { host = String(host.dropFirst(prefix.count)) }
        let path = url.pathComponents.filter { $0 != "/" }
        func after(_ name: String) -> String? { path.firstIndex(of: name).flatMap { $0 + 1 < path.count ? id(path[$0 + 1]) : nil } }
        func query(_ name: String) -> String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value }

        switch host {
        case "youtube.com", "music.youtube.com", "youtu.be":
            if let list = query("list").flatMap(id) { return .youtubePlaylist(list) }
            let video = host == "youtu.be" ? path.first : query("v") ?? after("shorts") ?? after("live") ?? after("embed")
            return video.flatMap(videoID).map(ImportLink.youtubeVideo)
        case "open.spotify.com", "play.spotify.com":
            return after("playlist").map(ImportLink.spotifyPlaylist) ?? .unsupported(.spotifyOther)
        case "spotify.link", "spotify.app.link": return .shortLink(url)
        case "deezer.com", "link.deezer.com", "deezer.page.link": return .unsupported(.deezer)
        case "feelthemusi.com": return .unsupported(.musi)
        case "music.apple.com": return .unsupported(.appleMusic)
        case "soundcloud.com", "on.soundcloud.com": return .unsupported(.soundCloud)
        case "tidal.com", "listen.tidal.com": return .unsupported(.tidal)
        case "music.amazon.com": return .unsupported(.amazonMusic)
        default: return host.contains("demus") ? .unsupported(.demus) : nil
        }
    }

    /// The video a YouTube page address shows, even when the address also names a mix or playlist.
    static func openedVideo(_ url: URL) -> String? {
        guard var host = url.host?.lowercased() else { return nil }
        for prefix in ["www.", "m."] where host.hasPrefix(prefix) { host = String(host.dropFirst(prefix.count)) }
        let path = url.pathComponents.filter { $0 != "/" }
        if host == "youtu.be" { return path.first.flatMap(videoID) }
        guard host == "youtube.com" || host == "music.youtube.com" else { return nil }
        switch path.first {
        case "watch": return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value.flatMap(videoID)
        case "shorts", "live": return path.count > 1 ? videoID(path[1]) : nil
        default: return nil
        }
    }

    private static func id(_ s: String) -> String? {
        !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? s : nil
    }
    private static func videoID(_ s: String) -> String? { s.count == 11 ? id(s) : nil }
}

enum UnsupportedService: String, Equatable {
    case musi, demus, deezer, appleMusic, soundCloud, tidal, amazonMusic, spotifyOther

    var name: String {
        switch self {
        case .musi: "Musi"
        case .demus: "Demus"
        case .deezer: "Deezer"
        case .appleMusic: "Apple Music"
        case .soundCloud: "SoundCloud"
        case .tidal: "TIDAL"
        case .amazonMusic: "Amazon Music"
        case .spotifyOther: "Spotify"
        }
    }

    var reason: String {
        switch self {
        case .musi, .demus: "\(name) has no official way for other apps to read a playlist from its link."
        case .spotifyOther: "This Spotify link isn’t a playlist. Open the playlist, tap Share, then Copy link."
        case .deezer: "Deezer only lets approved apps read playlists, and doesn’t let them keep a copy."
        case .appleMusic: "Apple only lets apps from paid developer accounts read Apple Music playlists."
        default: "\(name) needs developer access that Mixdeck doesn’t have."
        }
    }

    var alternative: String {
        switch self {
        case .musi: "Open the link in Safari, select and copy the song list, then paste it here as text."
        case .spotifyOther: "Paste the playlist’s link instead."
        default: "Copy the song names as text, one “Artist - Title” per line, and paste them here."
        }
    }
}

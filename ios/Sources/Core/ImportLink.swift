import Foundation

/// What a pasted share link points to.
enum ImportLink: Equatable {
    case youtubePlaylist(String)
    case youtubeVideo(String)
    case spotifyPlaylist(String)
    /// Anything else that is read from the public page the link opens.
    case page(SharedPage)
    /// A page only its signed-in owner can open, such as Liked Songs.
    case account(MusicAccount, URL)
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
        // musi://playlist/code
        if scheme == "musi" { return host == "playlist" ? url.pathComponents.filter { $0 != "/" }.first.flatMap(id).map { .page(.musi($0)) } : nil }
        guard scheme == "https" || scheme == "http" else { return nil }
        for prefix in ["www.", "m."] where host.hasPrefix(prefix) { host = String(host.dropFirst(prefix.count)) }
        let path = url.pathComponents.filter { $0 != "/" }
        func after(_ name: String) -> String? { path.firstIndex(of: name).flatMap { $0 + 1 < path.count ? id(path[$0 + 1]) : nil } }
        /// Playlists, albums and single songs all have the kind and then the ID in their address.
        func item(_ make: (SharedPage.Kind, String) -> SharedPage) -> ImportLink {
            for kind in [SharedPage.Kind.playlist, .album, .track] { if let id = after(kind.rawValue) { return .page(make(kind, id)) } }
            return .unsupported(.notAPlaylist)
        }
        func query(_ name: String) -> String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value }

        switch host {
        case "youtube.com", "music.youtube.com", "youtu.be":
            if let list = query("list").flatMap(id) { return .youtubePlaylist(list) }
            let video = host == "youtu.be" ? path.first : query("v") ?? after("shorts") ?? after("live") ?? after("embed")
            return video.flatMap(videoID).map(ImportLink.youtubeVideo)
        case "open.spotify.com", "play.spotify.com":
            if path.suffix(2) == ["collection", "tracks"], let liked = URL(string: "https://open.spotify.com/collection/tracks") { return .account(.spotify, liked) }
            return after("playlist").map(ImportLink.spotifyPlaylist) ?? item(SharedPage.spotify)
        case "spotify.link", "spotify.app.link", "link.deezer.com", "deezer.page.link", "on.soundcloud.com": return .shortLink(url)
        case "deezer.com": return after("artist").map { .page(.deezer(.artist, $0)) } ?? item(SharedPage.deezer)
        case "tidal.com", "listen.tidal.com": return item(SharedPage.tidal)
        case "feelthemusi.com": return after("playlist").map { .page(.musi($0)) } ?? .unsupported(.notAPlaylist)
        case "music.apple.com":
            if path.contains("library") { return path.contains("playlist") ? .account(.appleMusic, url) : .unsupported(.notAPlaylist) }
            return ["playlist", "album", "song"].contains { path.contains($0) } ? .page(.appleMusic(url)) : .unsupported(.notAPlaylist)
        case "soundcloud.com":
            // "/artist/sets/name" is a playlist and "/artist/name" a song. Other pages have fixed names.
            let fixed = ["sets", "likes", "tracks", "albums", "reposts", "popular-tracks", "followers", "following", "comments"]
            let isSong = (2...3).contains(path.count) && !fixed.contains(path[1]) && !["discover", "search", "you", "charts", "pages"].contains(path[0])
            let isSet = path.count >= 3 && path[1] == "sets"
            guard isSong || isSet, let clean = URL(string: "https://soundcloud.com" + url.path(percentEncoded: true)) else { return .unsupported(.notAPlaylist) }
            return .page(.soundCloud(clean))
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
    case demus, amazonMusic, notAPlaylist

    var name: String {
        switch self {
        case .demus: "Demus"
        case .amazonMusic: "Amazon Music"
        case .notAPlaylist: "These"
        }
    }

    var reason: String {
        switch self {
        case .demus, .amazonMusic: "\(name) doesn’t show a playlist’s songs on the page its link opens."
        case .notAPlaylist: "This link opens something else, such as an artist or a show."
        }
    }

    var alternative: String {
        switch self {
        case .notAPlaylist: "Open a playlist, album or song, tap Share, then copy its link."
        default: "Copy the song names as text, one “Artist - Title” per line, and paste them here."
        }
    }
}

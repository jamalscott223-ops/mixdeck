import Foundation
import Observation
import UIKit

/// What Home suggests: mixes of the user's own songs, songs they don't know yet, and new albums by artists they play.
@MainActor @Observable
final class Discovery {
    private(set) var mixes: [ForYouMix] = []
    /// Songs the user doesn't have, by or near the artists they play most.
    private(set) var fresh: ForYouMix?
    private(set) var releases: [FoundList] = []
    @ObservationIgnored private var made = ""
    @ObservationIgnored private var asked = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    func mix(_ id: String) -> ForYouMix? { fresh?.id == id ? fresh : mixes.first { $0.id == id } }

    /// The mixes are made once a day, and again when the library or the unwanted artists change.
    func load(_ app: AppModel) {
        let data = app.library.data, day = Int(Date().timeIntervalSince1970 / 86_400)
        let key = "\(day) \(data.library.count) \(data.blocked.count) \(data.snoozed.count)"
        let songs = app.library.librarySongs.filter { !data.isUnwanted($0) }
        if key != made {
            made = key
            mixes = ForYou.mixes(songs: songs, plays: data.plays, taste: data.taste, day: day)
        }
        let favourites = ForYou.favourites(of: songs, taste: data.taste)
        let wanted = "\(day) \(data.followed)"
        guard asked != wanted, !(favourites.isEmpty && data.followed.isEmpty) else { return }
        asked = wanted
        let names = data.followed.prefix(20) + favourites.prefix(8).map { MusicBrainz.mainArtist($0.artist) }.filter { !data.followed.contains($0) }
        // Not tied to the screen, so opening another tab doesn't stop it.
        task?.cancel()
        task = Task { [weak self, weak app] in
            guard let app else { return }
            let new = await app.newSongs(like: Array(favourites.prefix(4)), avoiding: Set(data.library).union(data.history), limit: 30)
            if Task.isCancelled { return }
            if new.count >= 5 { self?.fresh = ForYouMix(id: "fresh", title: "Discover", detail: "New to you, picked today", songIDs: new.map(\.id)) }
            let albums = await Catalog(send: app.importer.send).newAlbums(by: Array(names))
            if Task.isCancelled { return }
            self?.releases = albums
            if new.isEmpty, albums.isEmpty { self?.asked = "" }   // no connection, for example
        }
    }
}

extension Catalog {
    /// An artist's albums, newest first, and artists with the same listeners.
    func more(about artist: FoundList) async -> (albums: [FoundList], similar: [FoundList]) {
        struct Albums: Decodable { struct Album: Decodable { let id: Int; let title: String; let cover_medium: String?; let release_date: String? }; let data: [Album] }
        struct Artists: Decodable { struct Artist: Decodable { let id: Int; let name: String; let picture_medium: String? }; let data: [Artist] }
        guard let id = artist.link.split(separator: "/").last else { return ([], []) }
        func read<T: Decodable>(_ part: String, _ limit: String) async -> T? {
            guard let (data, http) = try? await Net.patient(Net.named(Net.url("https://api.deezer.com/artist/\(id)/\(part)", ["limit": limit])), with: send),
                  http.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        let albums: Albums? = await read("albums", "100"), similar: Artists? = await read("related", "12")
        var seen = Set<String>()
        let newest = (albums?.data ?? []).sorted { ($0.release_date ?? "") > ($1.release_date ?? "") }.filter { seen.insert($0.title.lowercased()).inserted }
        return (newest.prefix(30).map { a in
            FoundList(title: a.title, detail: a.release_date.map { String($0.prefix(4)) } ?? "Album", artwork: a.cover_medium.flatMap { URL(string: $0) }, link: "https://www.deezer.com/album/\(a.id)")
        }, (similar?.data ?? []).map { a in
            FoundList(title: a.name, detail: "Artist", artwork: a.picture_medium.flatMap { URL(string: $0) }, link: "https://www.deezer.com/artist/\(a.id)")
        })
    }

    /// Albums and singles of the last four months, newest first.
    func newAlbums(by names: [String], now: Date = Date()) async -> [FoundList] {
        struct Reply: Decodable {
            struct Album: Decodable { let id: Int; let title: String; let cover_medium: String?; let release_date: String?; let record_type: String? }
            let data: [Album]
        }
        func day(_ date: Date) -> String { String(date.formatted(.iso8601).prefix(10)) }
        let first = day(now.addingTimeInterval(-120 * 86_400)), last = day(now.addingTimeInterval(86_400))
        var found: [(date: String, list: FoundList)] = []
        for name in names {
            if Task.isCancelled { return [] }
            guard let artist = (try? await artists(name))?.first(where: { Matcher.words($0.title) == Matcher.words(name) }),
                  let id = artist.link.split(separator: "/").last,
                  let (data, http) = try? await Net.patient(Net.named(Net.url("https://api.deezer.com/artist/\(id)/albums", ["limit": "100"])), with: send),
                  http.statusCode == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { continue }
            for album in reply.data {
                guard let date = album.release_date, date >= first, date <= last else { continue }
                let kind = album.record_type == "single" ? "Single" : album.record_type == "ep" ? "EP" : "Album"
                found.append((date: date, list: FoundList(title: album.title, detail: "\(artist.title) · \(kind)", artwork: album.cover_medium.flatMap { URL(string: $0) },
                                                          link: "https://www.deezer.com/album/\(album.id)")))
            }
        }
        var seen = Set<String>()
        // Clean and explicit versions have the same name.
        return Array(found.sorted { $0.date > $1.date }.map(\.list).filter { seen.insert($0.title.lowercased() + $0.detail).inserted }.prefix(20))
    }
}

/// Pictures the user chose for their playlists.
@MainActor
enum CoverStore {
    private static let cache = NSCache<NSString, UIImage>()
    private static func file(_ name: String) -> URL { URL.applicationSupportDirectory.appending(path: "covers").appending(path: name) }

    static func image(_ name: String) -> UIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let image = UIImage(contentsOfFile: file(name).path) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }

    /// Keeps the middle of the picture, as a small square.
    static func save(_ data: Data) -> String? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let side: CGFloat = 600, scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        let name = UUID().uuidString + ".jpg", target = file(name)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: target, options: .atomic)
            return name
        } catch { return nil }
    }

    static func remove(_ name: String?) {
        guard let name else { return }
        cache.removeObject(forKey: name as NSString)
        try? FileManager.default.removeItem(at: file(name))
    }
}

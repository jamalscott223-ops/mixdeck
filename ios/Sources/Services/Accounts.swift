import Observation
import UIKit
import WebKit

/// Services the user can sign in to. Spotify and Apple Music open on their own website inside Mixdeck: iOS keeps the sign-in, as
/// Safari would, and playlists are read from the pages it opens. YouTube uses Google's official sign-in, see `YouTubeAccount`.
/// The password is typed on the service's page and Mixdeck never sees it.
enum MusicAccount: String, CaseIterable, Identifiable {
    case youtube, spotify, appleMusic
    /// The ones this build can sign in to.
    @MainActor static var offered: [MusicAccount] { allCases.filter { $0 != .youtube || YouTubeAccount.shared.isOffered } }
    var id: Self { self }

    var name: String {
        switch self {
        case .youtube: "YouTube"
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        }
    }
    /// The page to sign in on. While signed in it leads on to the user's music.
    var start: URL {
        switch self {
        case .youtube: URL(string: "https://www.youtube.com/")!
        case .spotify: URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
        case .appleMusic: URL(string: "https://music.apple.com/")!
        }
    }
    var site: String {
        switch self {
        case .youtube: "youtube.com"
        case .spotify: "spotify.com"
        case .appleMusic: "apple.com"
        }
    }
    /// A cookie that is only there while someone is signed in. Mixdeck looks at whether it exists, not at what it holds.
    fileprivate var cookie: String? {
        switch self {
        case .youtube: nil
        case .spotify: "sp_dc"
        case .appleMusic: "media-user-token"
        }
    }
    fileprivate func owns(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == site || host.hasSuffix("." + site)
    }
}

/// Which services the user is signed in to.
@MainActor @Observable
final class Accounts {
    private(set) var signedIn: Set<MusicAccount> = []

    static func current() async -> Set<MusicAccount> {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return Set(MusicAccount.allCases.filter { account in
            if account == .youtube { return YouTubeAccount.shared.isSignedIn }
            return cookies.contains { $0.name == account.cookie && account.owns($0.domain) && ($0.expiresDate ?? .distantFuture) > Date() }
        })
    }

    func refresh() async {
        let now = await Self.current()
        if now != signedIn { signedIn = now }
    }

    /// Forgets the sign-in, and everything the service's website stored on this iPhone.
    func signOut(of account: MusicAccount) async {
        if account == .youtube {
            await YouTubeAccount.shared.signOut()
            return await refresh()
        }
        let store = WKWebsiteDataStore.default(), kinds = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: kinds).filter { account.owns($0.displayName) }
        await store.removeData(ofTypes: kinds, for: records)
        await refresh()
    }
}

/// Songs read from a page that lists them all, and how many it says there are.
struct LongList { var name = ""; var tracks: [ImportedTrack]; var total: Int }

/// Reads a playlist of any length the way a person would: it opens the normal web page and scrolls through the list, collecting
/// the rows on the way. With the user signed in, that includes their private playlists.
@MainActor
enum ListReader {
    static func tracks(at url: URL, on service: MusicAccount, progress: ImportProgress) async throws -> LongList {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 1400), configuration: config)
        // The phone page lists only a few songs. On an iPhone the setting above doesn't change the name the page is asked with,
        // so this is the one Safari sends for Request Desktop Website.
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15"
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        // iOS can suspend a page that is in no window. Behind the app's own views it keeps running.
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.insertSubview(view, at: 0)
        defer { view.stopLoading(); view.removeFromSuperview() }
        view.load(URLRequest(url: url))

        let script = service == .spotify ? spotify : appleMusic
        var found: [Int: ImportedTrack] = [:]
        var name = "", total = 0, seen = Set<Int>()
        var quiet = 0
        // The page gets 20 seconds to appear, then 8 seconds without a new row means the end or a problem. Apple Music sends a
        // hundred songs at a time and can take longer than that, so after a full hundred it gets 20 seconds too. Counted in
        // steps, not by the clock, so time the phone spent asleep doesn't count.
        while quiet < (seen.isEmpty || (service == .appleMusic && seen.count % 100 == 0) ? 110 : 44) {
            try await Task.sleep(for: .milliseconds(180))
            quiet += 1
            guard let step = try? await view.callAsyncJavaScript(script, arguments: ["from": seen.count], contentWorld: .defaultClient) as? [String: Any],
                  let rows = step["rows"] as? [[String: Any]] else { continue }
            total = max(total, (step["total"] as? NSNumber)?.intValue ?? 0)
            if let title = step["name"] as? String, !title.isEmpty { name = title }
            for row in rows {
                guard let place = (row["row"] as? NSNumber)?.intValue, seen.insert(place).inserted else { continue }
                quiet = 0
                guard let title = row["title"] as? String, !title.isEmpty else { continue }   // an episode or a file from someone's computer
                found[place] = ImportedTrack(title: title, artist: row["artist"] as? String ?? "", duration: (row["length"] as? String).flatMap(ResultsPage.seconds),
                                             art: (row["art"] as? String).flatMap(cover))
            }
            if !seen.isEmpty { progress(total > 0 ? min(seen.count, total) : seen.count, max(total, seen.count)) }
            if total > 0, seen.count >= total { break }
        }
        guard !found.isEmpty, seen.count >= total else { throw AppError.message("\(service.name)’s page couldn’t be read to the end.") }
        return LongList(name: name, tracks: found.sorted { $0.key < $1.key }.map(\.value), total: max(total, seen.count))
    }

    /// The 300-pixel version of a small cover.
    private static func cover(_ address: String) -> URL? {
        URL(string: address.replacingOccurrences(of: "ab67616d00004851", with: "ab67616d00001e02").replacingOccurrences(of: "/40x40bb", with: "/300x300bb"))
    }

    /// Spotify only draws the rows near the screen, and says how many there are.
    private static let spotify = """
    const list = document.querySelector('[data-testid="playlist-tracklist"]') || document.querySelector('main [role="grid"][aria-rowcount]');
    if (!list) return {total: 0, rows: []};
    const rows = [...list.querySelectorAll('[role="row"][aria-rowindex]')].filter(r => Number(r.getAttribute('aria-rowindex')) > 1);
    const out = rows.map(r => {
      const link = r.querySelector('[data-testid="internal-track-link"]'), cells = r.querySelectorAll('[aria-colindex]'), img = r.querySelector('img');
      const end = cells.length ? cells[cells.length - 1].innerText.match(/\\d+:\\d\\d(:\\d\\d)?/) : null;
      return {row: Number(r.getAttribute('aria-rowindex')), title: link ? link.textContent : '',
              artist: [...r.querySelectorAll('a[href^="/artist/"]')].map(a => a.textContent).join(', '),
              length: end ? end[0] : '', art: img ? img.src : ''};
    });
    if (rows.length) rows[rows.length - 1].scrollIntoView({block: 'start'});
    const title = document.querySelector('main h1');
    return {total: Math.max(0, Number(list.getAttribute('aria-rowcount')) - 1), rows: out, name: title ? title.textContent : ''};
    """

    /// Apple Music keeps every row it has drawn and adds more at the bottom, without saying how many are to come. Only the rows
    /// after the first `from` are read, so long lists stay quick.
    private static let appleMusic = """
    const rows = [...document.querySelectorAll('[data-testid="track-list-item"]')].slice(from);
    const out = rows.map((r, i) => {
      const text = s => { const e = r.querySelector(s); return e ? e.textContent.trim() : ''; }, img = r.querySelector('source');
      return {row: Number(r.dataset.row || from + i), title: text('[data-testid="track-title"]'),
              artist: text('[data-testid="track-title-by-line"]') || text('[data-testid="track-column-secondary"]'),
              length: text('[data-testid="track-duration"]'), art: img ? img.srcset.split(' ')[0] : ''};
    });
    const page = document.querySelector('#scrollable-page');
    // More songs load when the bottom comes into view, so it has to leave and come back.
    if (page) { const up = page.scrollTop > page.scrollHeight - page.clientHeight - 200; page.scrollTop = up ? page.scrollHeight - page.clientHeight - 1500 : page.scrollHeight; }
    const title = document.querySelector('main h1');
    return {total: 0, rows: out, name: title ? title.textContent.trim() : ''};
    """
}

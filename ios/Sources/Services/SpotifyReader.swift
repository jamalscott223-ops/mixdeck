import UIKit
import WebKit

/// Songs read from a page that lists them all, and how many it says there are.
struct LongList { var tracks: [ImportedTrack]; var total: Int }

/// Reads a public Spotify playlist of any length the way a person would: it opens the normal web page, without signing in,
/// and scrolls through the list. Spotify only draws the rows near the screen, so each step collects those and moves on.
@MainActor
enum SpotifyReader {
    static func tracks(in id: String, progress: ImportProgress) async throws -> LongList {
        guard let url = URL(string: "https://open.spotify.com/playlist/\(id)") else { throw AppError.invalidLink }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.defaultWebpagePreferences.preferredContentMode = .desktop   // the phone page lists only a few songs
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 1400), configuration: config)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        // iOS can suspend a page that is in no window. Behind the app's own views it keeps running.
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.insertSubview(view, at: 0)
        defer { view.stopLoading(); view.removeFromSuperview() }
        view.load(URLRequest(url: url))

        var found: [Int: ImportedTrack] = [:]
        var total = 0, seen = Set<Int>()
        var quiet = 0
        // The page gets 20 seconds to appear, then 8 seconds without a new row means the end or a problem. Counted in steps,
        // not by the clock, so time the phone spent asleep doesn't count.
        while quiet < (seen.isEmpty ? 110 : 44) {
            try await Task.sleep(for: .milliseconds(180))
            quiet += 1
            guard let step = try? await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? [String: Any],
                  let rows = step["rows"] as? [[String: Any]] else { continue }
            total = max(total, (step["total"] as? NSNumber)?.intValue ?? 0)
            for row in rows {
                guard let place = (row["row"] as? NSNumber)?.intValue, seen.insert(place).inserted else { continue }
                quiet = 0
                guard let title = row["title"] as? String, !title.isEmpty else { continue }   // an episode or a file from someone's computer
                let art = (row["art"] as? String)?.replacingOccurrences(of: "ab67616d00004851", with: "ab67616d00001e02")   // the 300-pixel cover
                found[place] = ImportedTrack(title: title, artist: row["artist"] as? String ?? "", duration: (row["length"] as? String).flatMap(ResultsPage.seconds),
                                             art: art.flatMap { URL(string: $0) })
            }
            if total > 0 { progress(min(seen.count, total), total) }
            if total > 0, seen.count >= total { break }
        }
        guard !found.isEmpty, seen.count >= total else { throw AppError.message("Spotify’s page couldn’t be read to the end.") }
        return LongList(tracks: found.sorted { $0.key < $1.key }.map(\.value), total: total)
    }

    private static let script = """
    const list = document.querySelector('[data-testid="playlist-tracklist"]');
    if (!list) return {total: 0, rows: []};
    const rows = [...list.querySelectorAll('[role="row"][aria-rowindex]')].filter(r => Number(r.getAttribute('aria-rowindex')) > 1);
    const out = rows.map(r => {
      const link = r.querySelector('[data-testid="internal-track-link"]'), cells = r.querySelectorAll('[aria-colindex]'), img = r.querySelector('img');
      return {row: Number(r.getAttribute('aria-rowindex')), title: link ? link.textContent : '',
              artist: [...r.querySelectorAll('a[href^="/artist/"]')].map(a => a.textContent).join(', '),
              length: cells.length ? cells[cells.length - 1].innerText.trim() : '', art: img ? img.src : ''};
    });
    if (rows.length) rows[rows.length - 1].scrollIntoView({block: 'start'});
    return {total: Math.max(0, Number(list.getAttribute('aria-rowcount')) - 1), rows: out};
    """
}

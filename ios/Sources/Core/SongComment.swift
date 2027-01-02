import Foundation

/// What someone wrote about a moment in a song. The user's own are saved on the iPhone, the others come from `CommentServer`.
struct SongComment: Codable, Identifiable, Equatable {
    /// Somebody else who uses Mixdeck.
    struct Person: Codable, Hashable {
        var id: String
        var name: String
    }

    var id = UUID()
    /// Seconds into the song.
    var at: Double
    var text: String
    var date = Date()
    /// Nil is the user.
    var author: Person?
    /// The comment this one answers.
    var parent: UUID?
    var likes = 0
    var isLiked = false
    /// Meant for everybody. The others never leave this iPhone.
    var isShared = false

    enum CodingKeys: String, CodingKey { case id, at, text, date, author, parent, likes, isLiked, isShared }

    /// How long a comment stays on screen while the song plays.
    static let shown = 5.0
    static let longest = 500
    /// The latest one whose moment it is. Replies belong to the comment they answer.
    static func current(_ all: [SongComment], at now: Double) -> SongComment? {
        all.filter { $0.parent == nil && now >= $0.at && now < $0.at + shown }.max { ($0.at, $0.date) < ($1.at, $1.date) }
    }

    /// Short enough and not empty, or nil.
    static func tidy(_ text: String) -> String? {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longest))
        return text.isEmpty ? nil : text
    }

    /// At most one comment for each stretch of the progress bar, so they don't lie on top of each other: the most liked, then the newest.
    static func marks(_ all: [SongComment], length: Double, slots: Int) -> [SongComment] {
        guard length > 0, slots > 0 else { return [] }
        var best: [Int: SongComment] = [:]
        for comment in all where comment.parent == nil && comment.at >= 0 && comment.at <= length {
            let slot = min(slots - 1, Int(comment.at / length * Double(slots)))
            if let other = best[slot], (other.likes, other.date) >= (comment.likes, comment.date) { continue }
            best[slot] = comment
        }
        return best.sorted { $0.key < $1.key }.map { $0.value }
    }
}

extension SongComment {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        at = try r.need(.at)
        text = try r.need(.text)
        id = r.value(.id, or: UUID())
        date = r.value(.date, or: Date())
        author = r.maybe(.author)
        parent = r.maybe(.parent)
        likes = max(0, r.value(.likes, or: 0))
        isLiked = r.value(.isLiked, or: false)
        isShared = r.value(.isShared, or: false)
    }
}

enum CommentOrder: String, CaseIterable, Identifiable {
    case newest, time
    var id: Self { self }
    var label: String { self == .newest ? "Newest" : "By Time" }
}

/// A comment and its replies, the oldest reply first.
struct CommentThread: Identifiable, Equatable {
    var top: SongComment
    var replies: [SongComment]
    var id: UUID { top.id }

    static func threads(_ all: [SongComment], _ order: CommentOrder) -> [CommentThread] {
        let answers = Dictionary(grouping: all.filter { $0.parent != nil }) { $0.parent }
        let tops = all.filter { $0.parent == nil }.sorted { a, b in
            order == .time && a.at != b.at ? a.at < b.at : a.date > b.date
        }
        return tops.map { top in CommentThread(top: top, replies: (answers[top.id] ?? []).sorted { $0.date < $1.date }) }
    }
}

/// Something the comment server still has to be told. Saved, so nothing is lost without a connection.
struct CommentTask: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case post, edit, delete, like, unlike, report }
    var id = UUID()
    var kind: Kind
    /// The song's ID in the library.
    var song: String
    var comment: UUID
    /// The new text of an edited comment.
    var text: String?

    /// Shows the change before the server has it.
    func apply(to all: inout [SongComment]) {
        switch kind {
        case .post: break
        case .edit:
            guard let text, let i = all.firstIndex(where: { $0.id == comment }) else { return }
            all[i].text = text
        case .delete, .report: all.removeAll { $0.id == comment || $0.parent == comment }
        case .like, .unlike:
            let likes = kind == .like
            guard let i = all.firstIndex(where: { $0.id == comment }), all[i].isLiked != likes else { return }
            all[i].isLiked = likes
            all[i].likes = max(0, all[i].likes + (likes ? 1 : -1))
        }
    }
}

enum Username {
    static let rule = "Use 2 to 20 letters, numbers, “_” or “.”"

    /// The name as it is saved, or nil when it isn't allowed. The server has the same rule.
    static func tidy(_ text: String) -> String? {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("@") { name.removeFirst() }
        guard (2...20).contains(name.count), name.allSatisfy({ isLetterOrDigit($0) || $0 == "_" || $0 == "." }), name.contains(where: isLetterOrDigit) else { return nil }
        return name
    }
    private static func isLetterOrDigit(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    /// The letter on the avatar.
    static func initial(_ name: String) -> String { (name.first { isLetterOrDigit($0) }).map { String($0).uppercased() } ?? "?" }
    /// The same name always gets the same colour. From 0 to 1.
    static func hue(_ name: String) -> Double {
        var h = 7
        for c in name.lowercased().unicodeScalars { h = (h * 31 + Int(c.value)) % 360 }
        return Double(h) / 360
    }
}

extension Song {
    /// The video everybody knows the song by. A music video the user switched to doesn't change it. Nil until one is found.
    var sharedID: String? { isFromElsewhere ? video : id }
}

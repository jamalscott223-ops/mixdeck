import Foundation

/// The play queue. Every change goes through here, so behaviour can be tested without a player.
struct PlayQueue: Codable, Equatable {
    private(set) var items: [QueueItem] = []
    private(set) var index: Int?
    var repeatMode: RepeatMode = .off

    enum CodingKeys: String, CodingKey { case items, index, repeatMode }

    var current: QueueItem? { index.flatMap { items.indices.contains($0) ? items[$0] : nil } }
    var upNext: [QueueItem] { index.map { Array(items.dropFirst($0 + 1)) } ?? items }

    mutating func play(_ songIDs: [String], startingAt start: Int = 0) {
        items = songIDs.map { QueueItem(songID: $0) }
        index = items.isEmpty ? nil : min(max(0, start), items.count - 1)
    }

    mutating func playNext(_ songIDs: [String]) { insertNext(songIDs.map { QueueItem(songID: $0) }) }

    mutating func insertNext(_ new: [QueueItem]) {
        items.insert(contentsOf: new, at: index.map { $0 + 1 } ?? 0)
        if index == nil, !items.isEmpty { index = 0 }
    }

    mutating func append(_ new: [QueueItem]) {
        items.append(contentsOf: new)
        if index == nil, !items.isEmpty { index = 0 }
    }

    mutating func append(songIDs: [String]) { append(songIDs.map { QueueItem(songID: $0) }) }

    /// Adds the user's own songs at the end, but ahead of what Auto DJ added there by itself. Planned sets keep their place.
    mutating func enqueue(_ new: [QueueItem]) {
        let first = index.map { $0 + 1 } ?? 0
        var place = items.count
        while place > first, items[place - 1].djSection == DJMix.mark { place -= 1 }
        items.insert(contentsOf: new, at: place)
        if index == nil, !items.isEmpty { index = 0 }
    }

    /// Moves on. `automatic` is true when a song finished by itself, which is when repeat-one applies.
    @discardableResult
    mutating func advance(automatic: Bool) -> QueueItem? {
        guard let i = index else { return nil }
        if automatic, repeatMode == .one { return current }
        if i + 1 < items.count { index = i + 1 }
        else if repeatMode == .all, !items.isEmpty { index = 0 }
        else { return nil }
        return current
    }

    @discardableResult
    mutating func goBack() -> QueueItem? {
        guard let i = index, i > 0 else { return nil }
        index = i - 1
        return current
    }

    @discardableResult
    mutating func jump(to id: UUID) -> QueueItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        index = i
        return current
    }

    /// Removes upcoming items. The current item stays.
    mutating func remove(_ ids: Set<UUID>) {
        let now = current?.id
        items.removeAll { ids.contains($0.id) && $0.id != now }
        index = now.flatMap { id in items.firstIndex { $0.id == id } }
    }

    /// Offsets are positions within `upNext`.
    mutating func moveUpNext(from source: IndexSet, to destination: Int) {
        let base = index.map { $0 + 1 } ?? 0
        var next = upNext
        next.moveItems(from: source, to: destination)
        items = Array(items.prefix(base)) + next
    }

    mutating func replaceUpNext(_ new: [QueueItem]) { items = Array(items.prefix(index.map { $0 + 1 } ?? 0)) + new }

    mutating func clearUpNext() { items = Array(items.prefix(index.map { $0 + 1 } ?? 0)) }

    /// Removes only what Auto DJ added and has not played yet.
    mutating func clearUpcomingDJ() { remove(Set(upNext.filter { $0.djSection != nil }.map(\.id))) }

    mutating func drop(songID: String) { remove(Set(upNext.filter { $0.songID == songID }.map(\.id))) }
}

extension PlayQueue {
    /// Tolerant, like the other saved types. The position is kept inside the list.
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        items = r.list(.items) ?? []
        let saved: Int = r.value(.index, or: 0)
        index = items.isEmpty ? nil : min(max(0, saved), items.count - 1)
        repeatMode = r.value(.repeatMode, or: .off)
    }
}

extension Array {
    /// Same behaviour as SwiftUI's `move(fromOffsets:toOffset:)`, without needing SwiftUI.
    mutating func moveItems(from source: IndexSet, to destination: Int) {
        let valid = source.filter { indices.contains($0) }
        let moved = valid.map { self[$0] }
        let before = valid.filter { $0 < destination }.count
        for i in valid.sorted(by: >) { remove(at: i) }
        insert(contentsOf: moved, at: Swift.min(Swift.max(0, destination - before), count))
    }
}

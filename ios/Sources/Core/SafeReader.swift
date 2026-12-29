import Foundation

/// Counts what could not be read, so the original file can be kept.
final class DamageLog: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "app.mixdeck.damage")!
    var count = 0
}

/// Reads saved fields one at a time. A missing field gets its default, and a damaged one never takes the rest of the library with it.
struct SafeReader<Key: CodingKey> {
    private let fields: KeyedDecodingContainer<Key>
    private let log: DamageLog?

    init(_ decoder: Decoder, _ keys: Key.Type) throws {
        fields = try decoder.container(keyedBy: keys)
        log = decoder.userInfo[DamageLog.key] as? DamageLog
    }

    func has(_ key: Key) -> Bool { fields.contains(key) }

    /// For the few fields that nothing makes sense without.
    func need<T: Decodable>(_ key: Key) throws -> T { try fields.decode(T.self, forKey: key) }

    func maybe<T: Decodable>(_ key: Key) -> T? {
        do { return try fields.decodeIfPresent(T.self, forKey: key) } catch {
            log?.count += 1
            return nil
        }
    }

    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        let saved: T? = maybe(key)
        return saved ?? fallback
    }

    /// Leaves out damaged entries. Nil when the field is missing.
    func list<T: Decodable>(_ key: Key) -> [T]? {
        let entries: [Entry<T>]? = maybe(key)
        return entries?.compactMap { $0.value }
    }

    func table<T: Decodable>(_ key: Key) -> [String: T] {
        let entries: [String: Entry<T>]? = maybe(key)
        return (entries ?? [:]).compactMapValues { $0.value }
    }
}

/// One entry of a list, which may turn out to be damaged.
private struct Entry<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(T.self)
        if value == nil { (decoder.userInfo[DamageLog.key] as? DamageLog)?.count += 1 }
    }
}

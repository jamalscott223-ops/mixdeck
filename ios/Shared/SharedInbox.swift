import Foundation

/// Passes a link from the share button to the app through a shared App Group.
enum SharedInbox {
    private static let key = "pendingLink"

    /// AltStore renames App Groups when it signs an app and lists the new names in Info.plist.
    private static var store: UserDefaults? {
        let names = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]
        let name = names?.first { $0.contains("group.app.mixdeck.player") } ?? "group.app.mixdeck.player"
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) != nil else { return nil }
        return UserDefaults(suiteName: name)
    }

    /// False when the shared space is missing, so the share sheet can say so.
    static func put(_ link: String) -> Bool {
        guard let store else { return false }
        store.set(link, forKey: key)
        return true
    }

    static func take() -> String? {
        guard let store, let link = store.string(forKey: key) else { return nil }
        store.removeObject(forKey: key)
        return link
    }
}

import AppIntents
import UIKit

struct StartAutoDJ: AppIntent {
    static let title: LocalizedStringResource = "Start Auto DJ"
    static let description = IntentDescription("Opens Mixdeck, plans a set from your sections and starts playing.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.startDJNow()
        return .result()
    }
}

struct PlayLikedSongs: AppIntent {
    static let title: LocalizedStringResource = "Play Liked Songs"
    static let description = IntentDescription("Opens Mixdeck and shuffles the songs you liked.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.run(.liked)
        return .result()
    }
}

struct ShuffleLibrary: AppIntent {
    static let title: LocalizedStringResource = "Shuffle My Library"
    static let description = IntentDescription("Opens Mixdeck and shuffles all your songs.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.run(.shuffle)
        return .result()
    }
}

struct PlayAVibe: AppIntent {
    static let title: LocalizedStringResource = "Play a Mood"
    static let description = IntentDescription("Opens Mixdeck and plays music that fits your words.")
    static let openAppWhenRun = true

    @Parameter(title: "Mood", requestValueDialog: "What do you feel like hearing?")
    var words: String

    @MainActor
    func perform() async throws -> some IntentResult {
        let wish = words
        Task { await AppModel.shared.playVibe(wish) }   // finding songs can take longer than Siri waits
        return .result()
    }
}

struct SkipSong: AppIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Skips to the next song in Mixdeck.")

    @MainActor
    func perform() async throws -> some IntentResult {
        if AppModel.shared.currentSong != nil { AppModel.shared.skip() }
        return .result()
    }
}

struct StartSleepTimer: AppIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Stops the music in Mixdeck after some minutes.")

    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 720))
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.setSleep(.at(Date().addingTimeInterval(Double(minutes) * 60)))
        return .result()
    }
}

struct MixdeckShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartAutoDJ(), phrases: ["Start Auto DJ in \(.applicationName)", "Start \(.applicationName)", "Start a \(.applicationName) set"],
                    shortTitle: "Start Auto DJ", systemImageName: "dial.medium")
        AppShortcut(intent: PlayLikedSongs(), phrases: ["Play my liked songs in \(.applicationName)", "Play my \(.applicationName) likes"],
                    shortTitle: "Play Liked", systemImageName: "heart")
        AppShortcut(intent: ShuffleLibrary(), phrases: ["Shuffle my music in \(.applicationName)", "Shuffle \(.applicationName)"],
                    shortTitle: "Shuffle Library", systemImageName: "shuffle")
        AppShortcut(intent: PlayAVibe(), phrases: ["Play a mood in \(.applicationName)", "Play something in \(.applicationName)"],
                    shortTitle: "Play a Mood", systemImageName: "sparkles")
        AppShortcut(intent: SkipSong(), phrases: ["Next song in \(.applicationName)", "Skip this song in \(.applicationName)"],
                    shortTitle: "Next Song", systemImageName: "forward")
        AppShortcut(intent: StartSleepTimer(), phrases: ["Set a sleep timer in \(.applicationName)"],
                    shortTitle: "Sleep Timer", systemImageName: "moon.zzz")
    }
}

/// What the app icon offers when it is held down. The names are also in project.yml.
enum QuickAction: String { case liked, shuffle, dj, search }

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        if let item = options.shortcutItem { SceneDelegate.run(item) }
        return config
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(Self.run(item))
    }

    @discardableResult
    static func run(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = QuickAction(rawValue: item.type) else { return false }
        AppModel.shared.run(action)
        return true
    }
}

import AppIntents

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

struct MixdeckShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartAutoDJ(), phrases: ["Start Auto DJ in \(.applicationName)", "Start \(.applicationName)", "Start a \(.applicationName) set"],
                    shortTitle: "Start Auto DJ", systemImageName: "dial.medium")
    }
}

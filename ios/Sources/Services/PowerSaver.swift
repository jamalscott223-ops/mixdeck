import Foundation
import Observation

/// Whether the iPhone wants to save power: Low Power Mode is on, or it is getting too hot. Things that move all the time then rest.
/// iOS itself picks the frame rate of everything else: up to 120 a second on screens that can, 60 on others, and at most 60 in
/// Low Power Mode. An app can't hold all of its screens at 30, so this leaves out the endless movement instead.
@MainActor @Observable
final class PowerSaver {
    static let shared = PowerSaver()
    private(set) var isOn = false

    private init() {
        refresh()
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            // Lives as long as the app, so the observers are never removed.
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
    }

    private func refresh() {
        let info = ProcessInfo.processInfo
        let now = Self.isNeeded(lowPower: info.isLowPowerModeEnabled, heat: info.thermalState)
        if now != isOn { isOn = now }
    }

    nonisolated static func isNeeded(lowPower: Bool, heat: ProcessInfo.ThermalState) -> Bool {
        lowPower || heat == .serious || heat == .critical
    }
}

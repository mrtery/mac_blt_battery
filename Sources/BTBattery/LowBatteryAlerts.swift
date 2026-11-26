import Foundation
import UserNotifications
import os

struct LowBatteryAlert: Equatable {
    let deviceName: String
    let level: BatteryLevel
    /// True for multi-part devices (AirPods), so the message names the part.
    var showsLabel = false
}

/// User-selectable alert threshold, saved in UserDefaults.
enum AlertThreshold {
    static let options = [10, 20, 30]
    static let defaultValue = 20
    static let defaultsKey = "lowBatteryThreshold"
    /// Keys already alerted, saved so a relaunch does not repeat alerts for devices still low.
    static let alertedKeysDefaultsKey = "lowBatteryAlertedKeys"

    /// Unknown or missing saved values (UserDefaults returns 0) fall back to the default.
    static func validated(_ value: Int) -> Int { options.contains(value) ? value : defaultValue }
}

enum LowBatteryAlerts {
    /// Returns alerts for levels newly at/below `threshold`, plus the keys still low.
    /// A key leaves the set once it recovers, starts charging, or disconnects, so it can alert again later.
    static func check(
        _ devices: [BluetoothDevice], alreadyAlerted: Set<String>, threshold: Int
    ) -> (alerts: [LowBatteryAlert], lowKeys: Set<String>) {
        let low = devices.filter { !$0.isCharging }.flatMap { device in
            device.levels
                .filter { $0.percent <= threshold }
                .map { level in
                    let alert = LowBatteryAlert(deviceName: device.name, level: level, showsLabel: device.levels.count > 1)
                    return (key: "\(device.id)|\(level.label)", alert: alert)
                }
        }
        let alerts = low.filter { !alreadyAlerted.contains($0.key) }.map(\.alert)
        return (alerts, Set(low.map(\.key)))
    }

    static func message(for alert: LowBatteryAlert) -> String {
        let part = alert.showsLabel ? " \(alert.level.label)" : ""
        return "\(alert.deviceName)\(part) 배터리가 \(alert.level.percent)% 남았습니다."
    }
}

/// Posts macOS notifications. Inert when not running from an .app bundle (UNUserNotificationCenter crashes there).
@MainActor
final class Notifier {
    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()

    func requestAuthorization() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { Logger.app.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func post(title: String, body: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            if let error { Logger.app.error("Notification failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}

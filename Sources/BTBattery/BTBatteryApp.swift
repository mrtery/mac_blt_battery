import SwiftUI
import os

extension Logger {
    static let app = Logger(subsystem: "local.btbattery", category: "app")
}

@main
struct BTBatteryApp: App {
    @StateObject private var store = BatteryStore()
    @StateObject private var launchAtLogin = LaunchAtLogin()

    init() {
        // Menu bar only: no Dock icon even when run as a bare executable.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            DeviceListView(store: store, launchAtLogin: launchAtLogin)
        } label: {
            MenuBarLabel(percent: store.lowestPercent)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    let percent: Int?

    var body: some View {
        if let percent {
            Image(systemName: BatteryStyle.symbol(for: percent))
            Text("\(percent)%")
        } else {
            Image(systemName: "battery.0percent")
        }
    }
}

enum BatteryStyle {
    static let lowThreshold = 20
    static let mediumThreshold = 50

    static func color(for percent: Int) -> Color {
        if percent <= lowThreshold { return .red }
        if percent <= mediumThreshold { return .orange }
        return .green
    }

    static func symbol(for percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

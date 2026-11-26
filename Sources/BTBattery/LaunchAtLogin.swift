import Foundation
import ServiceManagement
import os

/// Opt-in "launch at login" backed by SMAppService (macOS 13+). Off until the user turns it on.
@MainActor
final class LaunchAtLogin: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var message: String?

    private let service = SMAppService.mainApp

    init() { refresh() }

    /// Re-reads the system state; the user can also change it in System Settings → Login Items.
    func refresh() {
        apply(service.status)
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try service.register() } else { try service.unregister() }
            apply(service.status)
        } catch {
            Logger.app.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            apply(service.status)
            message = "자동 실행 설정 실패: \(error.localizedDescription)"
        }
    }

    private func apply(_ status: SMAppService.Status) {
        let state = Self.state(for: status)
        isEnabled = state.isEnabled
        message = state.message
    }

    /// Maps the system status to what the toggle shows. `requiresApproval` counts as on, pending user approval.
    nonisolated static func state(for status: SMAppService.Status) -> (isEnabled: Bool, message: String?) {
        switch status {
        case .enabled: return (true, nil)
        case .requiresApproval: return (true, "시스템 설정 → 일반 → 로그인 항목에서 허용해 주세요.")
        case .notRegistered, .notFound: return (false, nil)
        @unknown default: return (false, nil)
        }
    }
}

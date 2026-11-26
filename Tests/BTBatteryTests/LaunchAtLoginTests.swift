import ServiceManagement
import Testing
@testable import BTBattery

@Test("Toggle reflects system login-item status")
func launchAtLoginState() {
    #expect(LaunchAtLogin.state(for: .enabled) == (true, nil))
    #expect(LaunchAtLogin.state(for: .notRegistered) == (false, nil))
    #expect(LaunchAtLogin.state(for: .notFound) == (false, nil))

    let pending = LaunchAtLogin.state(for: .requiresApproval)
    #expect(pending.isEnabled)
    #expect(pending.message?.contains("로그인 항목") == true)
}

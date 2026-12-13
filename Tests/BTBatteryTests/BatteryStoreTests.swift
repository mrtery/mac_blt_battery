import Foundation
import Testing
@testable import BTBattery

/// Fake system_profiler and HID++ reader; tests change the answers between refreshes.
private final class FakeIO: @unchecked Sendable {
    private let lock = NSLock()
    private var _profiler: Result<Data, Error> = .success(Data())
    private var _hidpp = HIDPPBatteryReader.Result()
    private var _hidppCalls: [[String]] = []

    var profiler: Result<Data, Error> {
        get { lock.withLock { _profiler } }
        set { lock.withLock { _profiler = newValue } }
    }
    var hidpp: HIDPPBatteryReader.Result {
        get { lock.withLock { _hidpp } }
        set { lock.withLock { _hidpp = newValue } }
    }
    /// Device names asked for, per HID++ read.
    var hidppCalls: [[String]] { lock.withLock { _hidppCalls } }

    func readHIDPP(_ wanted: [BluetoothDevice]) -> HIDPPBatteryReader.Result {
        lock.withLock {
            _hidppCalls.append(wanted.map(\.name))
            return _hidpp
        }
    }
}

private struct ProfilerFailed: LocalizedError {
    var errorDescription: String? { "profiler failed" }
}

private func profilerJSON(_ devices: String) -> Data {
    Data(#"{"SPBluetoothDataType":[{"device_connected":[\#(devices)]}]}"#.utf8)
}

private let keyboardJSON = #"{"MX KEYS S":{"device_address":"D4:8E","device_batteryLevelMain":"100%","device_minorType":"Keyboard"}}"#
private let mouseJSON = #"{"MX Master 3S":{"device_address":"D3:6F","device_minorType":"Mouse"}}"#
private let lowMouseJSON = #"{"MX Master 3S":{"device_address":"D3:6F","device_batteryLevelMain":"10%","device_minorType":"Mouse"}}"#
private let mouseAddress = BluetoothDevice.normalizedAddress("D3:6F")

@MainActor
private final class Harness {
    let io = FakeIO()
    var notifications: [String] = []
    let defaults: UserDefaults

    init() {
        let suite = "BTBatteryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func makeStore() -> BatteryStore {
        let io = io
        return BatteryStore(dependencies: .init(
            readProfiler: { try io.profiler.get() },
            readHIDPP: { wanted, _ in io.readHIDPP(wanted) },
            notify: { [weak self] _, body in self?.notifications.append(body) },
            defaults: defaults,
            startsTimers: false))
    }
}

/// Waits for the store's background work; fails the test instead of hanging.
@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<400 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("timed out waiting for the store")
}

@MainActor
private func refreshed(_ store: BatteryStore) async {
    store.refresh()
    await waitUntil { !store.isLoading }
}

@Test("Refresh shows macOS devices with HID++ levels and charging merged in, lowest first")
@MainActor
func refreshMergesHIDPP() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON("\(keyboardJSON),\(mouseJSON)"))
    harness.io.hidpp.readings = [HIDPPReading(address: mouseAddress, name: "MX Master 3S", percent: 60, isCharging: true)]

    let store = harness.makeStore()
    await waitUntil { !store.isLoading }

    #expect(store.devices.map(\.name) == ["MX Master 3S", "MX KEYS S"])
    #expect(store.devices[0].lowestPercent == 60)
    #expect(store.devices[0].isCharging)
    #expect(store.lowestPercent == 60)
    #expect(store.errorMessage == nil)
    #expect(store.lastUpdated != nil)
}

@Test("A failing system_profiler shows its error and keeps no stale error after recovery")
@MainActor
func refreshError() async {
    let harness = Harness()
    harness.io.profiler = .failure(ProfilerFailed())
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(store.errorMessage == "profiler failed")

    harness.io.profiler = .success(profilerJSON(keyboardJSON))
    await refreshed(store)
    #expect(store.errorMessage == nil)
    #expect(store.devices.map(\.name) == ["MX KEYS S"])
}

@Test("No connected devices skips the HID++ read")
@MainActor
func emptySkipsHIDPP() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON(""))
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(store.devices.isEmpty)
    #expect(harness.io.hidppCalls.isEmpty)
}

@Test("Devices macOS would not open are published for the permission hint")
@MainActor
func deniedDevicesPublished() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON(keyboardJSON))
    harness.io.hidpp.deniedDevices = ["MX KEYS S"]
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(store.hidppDeniedDevices == ["MX KEYS S"])
}

@Test("Low battery notifies once, again only after recovering; the alerted set survives a relaunch")
@MainActor
func lowBatteryNotifiesOnce() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON(lowMouseJSON))
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(harness.notifications == ["MX Master 3S 배터리가 10% 남았습니다."])

    await refreshed(store)
    #expect(harness.notifications.count == 1)

    // A relaunch reads the saved set, so it does not repeat the alert.
    let relaunched = harness.makeStore()
    await waitUntil { !relaunched.isLoading }
    #expect(harness.notifications.count == 1)

    harness.io.profiler = .success(profilerJSON(mouseJSON))
    await refreshed(store)
    harness.io.profiler = .success(profilerJSON(lowMouseJSON))
    await refreshed(store)
    #expect(harness.notifications.count == 2)
}

@Test("Threshold is validated, saved, and applied right away")
@MainActor
func thresholdChange() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON(#"{"MX Master 3S":{"device_address":"D3:6F","device_batteryLevelMain":"25%"}}"#))
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(store.alertThreshold == AlertThreshold.defaultValue)
    #expect(harness.notifications.isEmpty)

    store.alertThreshold = 30
    #expect(harness.defaults.integer(forKey: AlertThreshold.defaultsKey) == 30)
    #expect(harness.notifications.count == 1)

    store.alertThreshold = 15
    #expect(store.alertThreshold == AlertThreshold.defaultValue)
}

@Test("Charging poll re-reads only devices that answered HID++ and updates the badge")
@MainActor
func chargingPoll() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON("\(keyboardJSON),\(mouseJSON)"))
    harness.io.hidpp.readings = [HIDPPReading(address: mouseAddress, name: "MX Master 3S", percent: 60)]
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    #expect(store.devices.first { $0.name == "MX Master 3S" }?.isCharging == false)

    harness.io.hidpp.readings = [HIDPPReading(address: mouseAddress, name: "MX Master 3S", percent: 60, isCharging: true)]
    store.pollCharging()
    await waitUntil { store.devices.first { $0.name == "MX Master 3S" }?.isCharging == true }
    #expect(harness.io.hidppCalls.last == ["MX Master 3S"])
}

@Test("Charging poll does nothing before any device answered HID++")
@MainActor
func chargingPollWithoutTargets() async {
    let harness = Harness()
    harness.io.profiler = .success(profilerJSON(keyboardJSON))
    let store = harness.makeStore()
    await waitUntil { !store.isLoading }
    let calls = harness.io.hidppCalls.count

    store.pollCharging()
    try? await Task.sleep(for: .milliseconds(20))
    #expect(harness.io.hidppCalls.count == calls)
}

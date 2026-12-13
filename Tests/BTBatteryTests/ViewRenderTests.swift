import AppKit
import SwiftUI
import Testing
@testable import BTBattery

/// Lays a view out in a real hosting view, which runs every `body` on the way; returns its fitting size.
@MainActor
private func render(_ view: some View) -> CGSize {
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
}

/// A store whose system_profiler and HID++ answers are fixed; no timers, no notifications.
@MainActor
private func store(profiler: Result<Data, Error>, hidpp: HIDPPBatteryReader.Result = .init()) async -> BatteryStore {
    let suite = "BTBatteryViewTests.\(UUID().uuidString)"
    let store = BatteryStore(dependencies: .init(
        readProfiler: { try profiler.get() },
        readHIDPP: { _, _ in hidpp },
        notify: { _, _ in },
        defaults: UserDefaults(suiteName: suite)!,
        startsTimers: false))
    for _ in 0..<400 where store.isLoading { try? await Task.sleep(for: .milliseconds(5)) }
    return store
}

private struct Failure: LocalizedError {
    var errorDescription: String? { "system_profiler 실행 실패" }
}

private let devicesJSON = Data(#"""
{"SPBluetoothDataType":[{"device_connected":[
  {"AirPods Pro":{"device_address":"AA:BB","device_batteryLevelLeft":"80%","device_batteryLevelRight":"15%","device_minorType":"Headphones"}},
  {"MX Master 3S":{"device_address":"D3:6F","device_minorType":"Mouse"}},
  {"Speaker":{"device_address":"CC:DD"}}
]}]}
"""#.utf8)

@Test("Device list renders devices, charging badge, multi-part bars, no-battery rows and the permission hint")
@MainActor
func deviceListWithDevices() async {
    let charging = HIDPPReading(address: BluetoothDevice.normalizedAddress("D3:6F"), name: "MX Master 3S", percent: 40, isCharging: true)
    let store = await store(
        profiler: .success(devicesJSON),
        hidpp: .init(readings: [charging], deniedDevices: ["MX KEYS S"]))
    #expect(store.devices.count == 3)
    #expect(store.hidppDeniedDevices == ["MX KEYS S"])

    let size = render(DeviceListView(store: store, launchAtLogin: LaunchAtLogin()))
    #expect(size.width == 320)
    #expect(size.height > 200)
}

@Test("Device list renders the error and the empty state")
@MainActor
func deviceListErrorAndEmpty() async {
    let failing = await store(profiler: .failure(Failure()))
    #expect(failing.errorMessage == "system_profiler 실행 실패")
    #expect(render(DeviceListView(store: failing, launchAtLogin: LaunchAtLogin())).height > 0)

    let empty = await store(profiler: .success(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)))
    #expect(empty.devices.isEmpty)
    #expect(render(DeviceListView(store: empty, launchAtLogin: LaunchAtLogin())).height > 0)
}

@Test("Rows and bars render for every battery color band, charging or not")
@MainActor
func rowsAndBars() {
    for percent in [5, 30, 90] {
        for isCharging in [false, true] {
            let level = BatteryLevel(label: "본체", percent: percent)
            var device = BluetoothDevice(name: "Mouse", address: "AA:BB", kind: "Mouse", levels: [level])
            device.isCharging = isCharging
            #expect(render(DeviceRow(device: device)).height > 0)
            #expect(render(BatteryBar(level: level, showsLabel: true, isCharging: isCharging)).height > 0)
        }
    }
    #expect(render(ChargingBadge()).width > 0)
}

@Test("Menu bar label renders with and without a percent")
@MainActor
func menuBarLabel() {
    #expect(render(MenuBarLabel(percent: 42)).width > render(MenuBarLabel(percent: nil)).width)
}

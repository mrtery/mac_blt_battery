import Testing
@testable import BTBattery

private func device(_ name: String, _ levels: [(String, Int)]) -> BluetoothDevice {
    BluetoothDevice(name: name, address: name, kind: "", levels: levels.map { BatteryLevel(label: $0.0, percent: $0.1) })
}

@Test("Alerts once per low level, re-alerts after recovery")
func alertsOncePerLowLevel() {
    let low = [device("Keys", [("본체", 15)]), device("Pods", [("왼쪽", 50), ("케이스", 20)])]

    let first = LowBatteryAlerts.check(low, alreadyAlerted: [], threshold: 20)
    #expect(first.alerts.map(\.deviceName) == ["Keys", "Pods"])
    #expect(first.alerts.map(\.level.label) == ["본체", "케이스"])

    let second = LowBatteryAlerts.check(low, alreadyAlerted: first.lowKeys, threshold: 20)
    #expect(second.alerts.isEmpty)

    let recovered = LowBatteryAlerts.check([device("Keys", [("본체", 90)])], alreadyAlerted: second.lowKeys, threshold: 20)
    #expect(recovered.alerts.isEmpty && recovered.lowKeys.isEmpty)

    let lowAgain = LowBatteryAlerts.check([device("Keys", [("본체", 10)])], alreadyAlerted: recovered.lowKeys, threshold: 20)
    #expect(lowAgain.alerts.count == 1)
}

@Test("Message includes part label only for multi-part devices")
func messageFormatting() {
    let alert = LowBatteryAlert(deviceName: "AirPods", level: BatteryLevel(label: "왼쪽", percent: 8))
    let multiPart = LowBatteryAlert(deviceName: "AirPods", level: alert.level, showsLabel: true)
    #expect(LowBatteryAlerts.message(for: multiPart) == "AirPods 왼쪽 배터리가 8% 남았습니다.")
    #expect(LowBatteryAlerts.message(for: alert) == "AirPods 배터리가 8% 남았습니다.")
}

@Test("No low-battery alert while the device is charging")
func noAlertWhileCharging() {
    let charging = BluetoothDevice(name: "Mouse", address: "M", kind: "", levels: [BatteryLevel(label: "본체", percent: 5)], isCharging: true)
    let result = LowBatteryAlerts.check([charging], alreadyAlerted: [], threshold: 20)
    #expect(result.alerts.isEmpty && result.lowKeys.isEmpty)
}

@Test("Alert threshold falls back to default for unknown saved values", arguments: [(10, 10), (30, 30), (0, 20), (25, 20)])
func alertThresholdValidation(saved: Int, expected: Int) {
    #expect(AlertThreshold.validated(saved) == expected)
}

@Test("Raising the threshold alerts for a level that was not low before")
func thresholdChangeAlerts() {
    let mouse = device("Mouse", [("본체", 25)])
    let at20 = LowBatteryAlerts.check([mouse], alreadyAlerted: [], threshold: 20)
    #expect(at20.alerts.isEmpty)
    let at30 = LowBatteryAlerts.check([mouse], alreadyAlerted: at20.lowKeys, threshold: 30)
    #expect(at30.alerts.count == 1)
}

@Test("Part label comes from each device, even when two devices share a name")
func showsLabelPerDevice() {
    let pods = BluetoothDevice(name: "Same", address: "A", kind: "",
                               levels: [BatteryLevel(label: "왼쪽", percent: 5), BatteryLevel(label: "오른쪽", percent: 50)])
    let mouse = BluetoothDevice(name: "Same", address: "B", kind: "", levels: [BatteryLevel(label: "본체", percent: 5)])
    let alerts = LowBatteryAlerts.check([mouse, pods], alreadyAlerted: [], threshold: 20).alerts
    #expect(alerts.map(\.showsLabel) == [false, true])
}

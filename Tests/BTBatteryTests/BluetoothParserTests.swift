import Foundation
import Testing
@testable import BTBattery

@Test("Parses connected devices with main and earbud levels, ignores disconnected")
func parsesConnectedDevices() throws {
    // Arrange
    let json = Data("""
    {"SPBluetoothDataType":[{
      "controller_properties":{},
      "device_connected":[
        {"MX KEYS S":{"device_address":"D4:8E","device_batteryLevelMain":"100%","device_minorType":"Keyboard"}},
        {"AirPods Pro":{"device_address":"AA:BB","device_batteryLevelLeft":"80%","device_batteryLevelRight":"75%","device_batteryLevelCase":"40%","device_minorType":"Headphones"}},
        {"MX Master 3S":{"device_address":"D3:6F","device_minorType":"Mouse"}}
      ],
      "device_not_connected":[{"Old":{"device_address":"00:11","device_batteryLevelMain":"5%"}}]
    }]}
    """.utf8)

    // Act
    let devices = try BluetoothParser.parse(json)

    // Assert
    #expect(devices.map(\.name) == ["MX KEYS S", "AirPods Pro", "MX Master 3S"])
    #expect(devices[0].levels == [BatteryLevel(label: "본체", percent: 100)])
    #expect(devices[1].levels.map(\.label) == ["왼쪽", "오른쪽", "케이스"])
    #expect(devices[1].lowestPercent == 40)
    #expect(devices[2].levels.isEmpty)
    #expect(devices[2].lowestPercent == nil)
}

@Test("Rejects unexpected top-level format")
func rejectsUnexpectedFormat() {
    #expect(throws: BluetoothParser.ParseError.self) { try BluetoothParser.parse(Data("[]".utf8)) }
}

@Test("Missing device list yields empty result")
func missingDeviceListYieldsEmpty() throws {
    #expect(try BluetoothParser.parse(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)).isEmpty)
}

@Test("Percent parsing", arguments: [(" 85% ", 85), ("150%", nil), ("n/a", nil), ("0%", 0)] as [(String, Int?)])
func percentParsing(raw: String, expected: Int?) {
    #expect(BluetoothParser.percent(raw) == expected)
}

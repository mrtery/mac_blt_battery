import SwiftUI
import Testing
@testable import BTBattery

private let keyboard = BluetoothDevice(name: "MX KEYS S", address: "AA:BB:CC:DD:EE:01", kind: "Keyboard", levels: [])
private let mouse = BluetoothDevice(name: "MX Master 3S", address: "AA:BB:CC:DD:EE:02", kind: "Mouse", levels: [])
private let keyboardCharging = HIDPPReading(address: "aa:bb:cc:dd:ee:01", name: "MX KEYS S", percent: 80, isCharging: true)

@Test("A device that misses replies keeps its reading for maxMisses refreshes, then drops it")
func heldReadingExpires() {
    // Arrange
    var held = HeldReadings().updated(with: [keyboardCharging], connected: [keyboard])

    // Act / Assert: still held while within the miss budget
    for _ in 0..<HeldReadings.maxMisses {
        held = held.updated(with: [], connected: [keyboard])
        #expect(held.readings == [keyboardCharging])
    }
    held = held.updated(with: [], connected: [keyboard])
    #expect(held.readings.isEmpty)
}

@Test("A fresh reading replaces the held one and resets the miss count")
func freshReadingResetsMisses() {
    let unplugged = HIDPPReading(address: "aa:bb:cc:dd:ee:01", name: "MX KEYS S", percent: 81, isCharging: false)
    var held = HeldReadings().updated(with: [keyboardCharging], connected: [keyboard])
    held = held.updated(with: [], connected: [keyboard])

    held = held.updated(with: [unplugged], connected: [keyboard])
    #expect(held.readings == [unplugged])

    for _ in 0..<HeldReadings.maxMisses { held = held.updated(with: [], connected: [keyboard]) }
    #expect(held.readings == [unplugged])
}

@Test("Two readings with the same address (two HID interfaces) do not crash and expire together")
func duplicateKeysDoNotCrash() {
    var held = HeldReadings().updated(with: [keyboardCharging, keyboardCharging], connected: [keyboard])
    held = held.updated(with: [], connected: [keyboard])
    #expect(held.readings.count == 2)
    for _ in 0..<HeldReadings.maxMisses { held = held.updated(with: [], connected: [keyboard]) }
    #expect(held.readings.isEmpty)
}

@Test("A disconnected device's held reading is dropped right away")
func disconnectedDeviceDropsReading() {
    let held = HeldReadings()
        .updated(with: [keyboardCharging], connected: [keyboard])
        .updated(with: [], connected: [mouse])
    #expect(held.readings.isEmpty)
}

@Test("Devices sort lowest battery first, devices without a level last, ties by name")
func lowestFirstOrder() {
    let low = BluetoothDevice(name: "B", address: "1", kind: "", levels: [BatteryLevel(label: "본체", percent: 10)])
    let tieA = BluetoothDevice(name: "A", address: "2", kind: "", levels: [BatteryLevel(label: "본체", percent: 50)])
    let tieC = BluetoothDevice(name: "C", address: "3", kind: "", levels: [BatteryLevel(label: "본체", percent: 50)])
    let none = BluetoothDevice(name: "0", address: "4", kind: "", levels: [])

    let sorted = [none, tieC, low, tieA].sorted(by: BatteryStore.lowestFirst)

    #expect(sorted.map(\.name) == ["B", "A", "C", "0"])
}

@Test("Address-less devices sharing a name get distinct ids; addressed devices keep theirs")
func uniqueIDsForAddresslessDuplicates() {
    let twin = BluetoothDevice(name: "Speaker", address: "", kind: "", levels: [])
    let devices = BluetoothParser.withUniqueIDs([twin, twin, keyboard, twin])

    #expect(devices.map(\.id) == ["Speaker", "Speaker#2", "AA:BB:CC:DD:EE:01", "Speaker#3"])
    #expect(devices[1].merging([]).id == "Speaker#2")
}

@Test("Battery color and menu bar symbol follow the thresholds",
      arguments: [(20, "battery.25percent"), (21, "battery.25percent"), (50, "battery.50percent"),
                  (5, "battery.0percent"), (75, "battery.75percent"), (100, "battery.100percent")])
func batteryStyle(percent: Int, symbol: String) {
    #expect(BatteryStyle.symbol(for: percent) == symbol)
    let expected = percent <= BatteryStyle.lowThreshold ? .red
        : percent <= BatteryStyle.mediumThreshold ? .orange : Color.green
    #expect(BatteryStyle.color(for: percent) == expected)
}

@Test("Error messages are user-facing Korean text")
func errorMessages() {
    #expect(BatteryStore.ProfilerError.timedOut.errorDescription?.contains("10초") == true)
    #expect(BatteryStore.ProfilerError.failed(3).errorDescription?.contains("3") == true)
    #expect(BluetoothParser.ParseError.unexpectedFormat.errorDescription?.isEmpty == false)
}

@Test("Charging poll applies fresh readings, keeps others, and does not count misses")
func pollRefreshesWithoutMisses() {
    let unplugged = HIDPPReading(address: "aa:bb:cc:dd:ee:01", name: "MX KEYS S", percent: 80, isCharging: false)
    let mouseReading = HIDPPReading(address: "aa:bb:cc:dd:ee:02", name: "MX Master 3S", percent: 50)
    var held = HeldReadings().updated(with: [keyboardCharging, mouseReading], connected: [keyboard, mouse])

    held = held.refreshed(with: [unplugged])
    #expect(held.readings == [unplugged, mouseReading])

    // Many empty polls (sleeping devices) drop nothing.
    for _ in 0..<5 { held = held.refreshed(with: []) }
    #expect(held.readings == [unplugged, mouseReading])
}

@Test("Charging poll targets only connected devices that answered HID++ before")
func pollTargets() {
    let targets = BatteryStore.pollTargets([keyboard, mouse], readings: [keyboardCharging])
    #expect(targets == [keyboard])
}

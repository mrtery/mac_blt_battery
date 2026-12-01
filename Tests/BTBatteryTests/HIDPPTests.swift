import Testing
@testable import BTBattery

private func report(_ bytes: [UInt8]) -> [UInt8] { bytes + Array(repeating: 0, count: 20 - bytes.count) }

@Test("Feature lookup request is a 20-byte long report to the direct device")
func featureLookupRequest() {
    #expect(HIDPP.featureLookup(0x1004) == report([0x11, 0xFF, 0x00, 0x01, 0x10, 0x04]))
}

@Test("Parses real MX Master 3S replies: feature index 8, battery 100%")
func parsesRealReplies() {
    // Arrange: bytes captured from an MX Master 3S over Bluetooth
    let lookup = HIDPP.featureLookup(0x1004)
    let lookupReply = report([0x11, 0xFF, 0x00, 0x01, 0x08, 0x00, 0x03])
    let status = HIDPP.request(featureIndex: 8, function: 1)
    let statusReply = report([0x11, 0xFF, 0x08, 0x11, 0x64, 0x08])

    // Act / Assert
    #expect(HIDPP.isResponse(lookupReply, to: lookup))
    #expect(HIDPP.featureIndex(from: lookupReply) == 8)
    #expect(HIDPP.isResponse(statusReply, to: status))
    #expect(HIDPP.batteryStatus(from: statusReply, feature: .unified)?.percent == 100)
}

@Test("Unsupported feature (index 0) yields nil")
func unsupportedFeature() {
    #expect(HIDPP.featureIndex(from: report([0x11, 0xFF, 0x00, 0x01, 0x00])) == nil)
}

@Test("Recognizes HID++ 2.0 error replies and ignores unrelated reports")
func errorAndUnrelatedReports() {
    let status = HIDPP.request(featureIndex: 8, function: 1)
    let error = report([0x11, 0xFF, 0xFF, 0x08, 0x11, 0x05])
    #expect(HIDPP.isError(error, for: status))
    #expect(!HIDPP.isResponse(error, to: status))
    #expect(!HIDPP.isResponse([0x02, 0x00, 0x01], to: status))
}

@Test("Out-of-range charge is rejected")
func batteryPercentRange() {
    #expect(HIDPP.batteryStatus(from: report([0x11, 0xFF, 0x08, 0x11, 0xC8, 0x08]), feature: .unified) == nil)
}

@Test("Level-only UnifiedBattery reply (charge 0) uses level flags instead of 0%")
func levelOnlyReply() {
    #expect(HIDPP.batteryStatus(from: report([0x11, 0xFF, 0x08, 0x11, 0x00, 0x04, 0x00]), feature: .unified)! == (50, false))
    #expect(HIDPP.batteryStatus(from: report([0x11, 0xFF, 0x08, 0x11, 0x00, 0x01, 0x00]), feature: .unified)! == (5, false))
    #expect(HIDPP.batteryStatus(from: report([0x11, 0xFF, 0x08, 0x11, 0x00, 0x00, 0x00]), feature: .unified) == nil)
}

@Test("BatteryStatus charge 0 means unknown")
func legacyZeroIsUnknown() {
    #expect(HIDPP.batteryStatus(from: report([0x11, 0xFF, 0x05, 0x01, 0x00, 0x00, 0x00]), feature: .legacy) == nil)
}

@Test("Approximate percent picks the highest level flag")
func approximatePercent() {
    #expect(HIDPP.approximatePercent(levelFlags: 0x0C) == 100)
    #expect(HIDPP.approximatePercent(levelFlags: 0x02) == 15)
    #expect(HIDPP.approximatePercent(levelFlags: 0x00) == nil)
}

@Test("Fills a missing level from a HID++ reading matched by Bluetooth address")
func fillsMissingLevelByAddress() {
    let mouse = BluetoothDevice(name: "내 마우스", address: "D3:6F:E1:AF:73:8F", kind: "Mouse", levels: [])
    let keys = BluetoothDevice(name: "MX KEYS S", address: "D4:8E:55:EA:4C:54", kind: "Keyboard",
                               levels: [BatteryLevel(label: "본체", percent: 90)])
    let readings = [
        HIDPPReading(address: "d3:6f:e1:af:73:8f", name: "MX Master 3S", percent: 55),
        HIDPPReading(address: "d4:8e:55:ea:4c:54", name: "MX KEYS S", percent: 10),
    ]

    // Renamed mouse still matches by address; macOS-reported levels are kept.
    #expect(mouse.merging(readings).levels == [BatteryLevel(label: "본체", percent: 55)])
    #expect(keys.merging(readings).levels == keys.levels)
    #expect(mouse.merging([]) == mouse)
}

@Test("Same-name devices with different addresses do not share a reading")
func sameNameDifferentAddress() {
    let second = BluetoothDevice(name: "MX Master 3S", address: "AA:BB:CC:DD:EE:FF", kind: "Mouse", levels: [])
    let reading = HIDPPReading(address: "d3:6f:e1:af:73:8f", name: "MX Master 3S", percent: 55)
    #expect(!second.matches(reading))
}

@Test("Falls back to name when the HID device has no address")
func nameFallback() {
    let mouse = BluetoothDevice(name: "MX Master 3S", address: "D3:6F:E1:AF:73:8F", kind: "Mouse", levels: [])
    #expect(mouse.matches(HIDPPReading(address: nil, name: "MX Master 3S", percent: 1)))
    #expect(!mouse.matches(HIDPPReading(address: nil, name: "Other", percent: 1)))
}

@Test("Reads charging flag from UnifiedBattery and BatteryStatus replies")
func chargingFlag() {
    let unifiedCharging = report([0x11, 0xFF, 0x08, 0x11, 0x40, 0x04, 0x01])
    let unifiedFull = report([0x11, 0xFF, 0x08, 0x11, 0x64, 0x08, 0x03])
    let unifiedDischarging = report([0x11, 0xFF, 0x08, 0x11, 0x64, 0x08, 0x00])
    let statusAlmostFull = report([0x11, 0xFF, 0x05, 0x01, 0x5A, 0x00, 0x02])

    #expect(HIDPP.batteryStatus(from: unifiedCharging, feature: .unified)! == (64, true))
    #expect(HIDPP.batteryStatus(from: unifiedFull, feature: .unified)! == (100, true))  // full but still on the cable
    #expect(HIDPP.batteryStatus(from: unifiedDischarging, feature: .unified)! == (100, false))
    #expect(HIDPP.batteryStatus(from: statusAlmostFull, feature: .legacy)! == (90, true))
}

@Test("Charging state merges onto devices macOS already reports")
func chargingMergesOntoReportedDevice() {
    let keys = BluetoothDevice(name: "MX KEYS S", address: "D4:8E:55:EA:4C:54", kind: "Keyboard",
                               levels: [BatteryLevel(label: "본체", percent: 90)])
    let merged = keys.merging([HIDPPReading(address: "d4:8e:55:ea:4c:54", name: "MX KEYS S", percent: 88, isCharging: true)])
    #expect(merged.isCharging)
    #expect(merged.levels == keys.levels)  // macOS value kept
}

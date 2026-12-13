import Foundation
import Testing
@testable import BTBattery

/// A fake HID++ device: `features` maps feature IDs to indices; every battery feature answers
/// `charge`/`status`. Records requests so tests can count round trips.
private final class FakeDevice {
    let features: [UInt16: UInt8]
    let charge: UInt8
    let status: UInt8
    private(set) var requests: [[UInt8]] = []

    init(features: [UInt16: UInt8], charge: UInt8 = 80, status: UInt8 = 0) {
        self.features = features
        self.charge = charge
        self.status = status
    }

    func send(_ request: [UInt8]) -> [UInt8]? {
        requests.append(request)
        let header = Array(request.prefix(4))
        if request[2] == HIDPP.rootFeatureIndex {
            let id = UInt16(request[4]) << 8 | UInt16(request[5])
            return pad(header + [features[id] ?? 0])
        }
        guard let feature = features.first(where: { $0.value == request[2] }).flatMap({ BatteryFeature(rawValue: $0.key) }),
              request[3] >> 4 == feature.statusFunction
        else { return nil }
        return pad(header + [charge, 0x04, status])
    }

    private func pad(_ bytes: [UInt8]) -> [UInt8] { bytes + Array(repeating: 0, count: 20 - bytes.count) }
}

@Test("Looks up UnifiedBattery and returns its index for caching")
func looksUpUnified() throws {
    let device = FakeDevice(features: [0x1004: 8], charge: 95, status: 1)
    let status = try #require(HIDPPBatteryReader.batteryStatus(known: nil) { device.send($0) })
    #expect(status.percent == 95)
    #expect(status.isCharging)
    #expect(status.ref == FeatureRef(feature: .unified, index: 8))
}

@Test("A cached feature answers in one round trip")
func cachedFeatureSkipsLookup() throws {
    let device = FakeDevice(features: [0x1004: 8])
    let status = try #require(HIDPPBatteryReader.batteryStatus(known: FeatureRef(feature: .unified, index: 8)) { device.send($0) })
    #expect(status.percent == 80)
    #expect(device.requests.count == 1)
}

@Test("A stale cached index (firmware update) falls back to a fresh lookup")
func staleCacheFallsBack() throws {
    let device = FakeDevice(features: [0x1004: 9])
    let status = try #require(HIDPPBatteryReader.batteryStatus(known: FeatureRef(feature: .unified, index: 8)) { device.send($0) })
    #expect(status.ref == FeatureRef(feature: .unified, index: 9))
}

@Test("Devices without UnifiedBattery use BatteryStatus")
func fallsBackToLegacy() throws {
    let device = FakeDevice(features: [0x1000: 5], status: 3)
    let status = try #require(HIDPPBatteryReader.batteryStatus(known: nil) { device.send($0) })
    #expect(status.ref == FeatureRef(feature: .legacy, index: 5))
    #expect(status.isCharging)
}

@Test("No battery feature, or a device that never answers, yields nil")
func noBattery() {
    #expect(HIDPPBatteryReader.batteryStatus(known: nil) { FakeDevice(features: [:]).send($0) } == nil)
    #expect(HIDPPBatteryReader.batteryStatus(known: nil) { _ in nil } == nil)
}

@Test("Real system_profiler output parses (integration)", .timeLimit(.minutes(1)))
func realSystemProfiler() async throws {
    let data = try await BatteryStore.runSystemProfiler()
    _ = try BluetoothParser.parse(data)
}

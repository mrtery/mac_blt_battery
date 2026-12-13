import Foundation
import IOKit.hid
import os

/// Logitech HID++ 2.0 message format (long report, 20 bytes):
/// [0x11, deviceIndex, featureIndex, function<<4 | softwareID, params...]
enum HIDPP {
    static let logitechVendorID = 0x046D
    static let longReportID: UInt8 = 0x11
    static let longReportLength = 20
    /// Bluetooth devices talk directly to the host, not through a receiver slot.
    static let directDeviceIndex: UInt8 = 0xFF
    static let softwareID: UInt8 = 0x1
    static let errorFeatureIndex: UInt8 = 0xFF

    static let rootFeatureIndex: UInt8 = 0x00

    static func request(featureIndex: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8] {
        let header = [longReportID, directDeviceIndex, featureIndex, (function << 4) | softwareID]
        let body = params.prefix(longReportLength - header.count)
        return header + body + Array(repeating: 0, count: longReportLength - header.count - body.count)
    }

    /// True when `report` answers `request` (same feature index and function/software ID).
    static func isResponse(_ report: [UInt8], to request: [UInt8]) -> Bool {
        report.count >= 4 && report[0] == longReportID && report[1] == request[1]
            && report[2] == request[2] && report[3] == request[3]
    }

    /// True when `report` is a HID++ 2.0 error for `request`.
    static func isError(_ report: [UInt8], for request: [UInt8]) -> Bool {
        report.count >= 5 && report[0] == longReportID && report[2] == errorFeatureIndex
            && report[3] == request[2] && report[4] == request[3]
    }

    static func featureLookup(_ feature: UInt16) -> [UInt8] {
        request(featureIndex: rootFeatureIndex, function: 0, params: [UInt8(feature >> 8), UInt8(feature & 0xFF)])
    }

    /// Root.getFeature response → feature index, nil when the device lacks the feature (index 0).
    static func featureIndex(from response: [UInt8]) -> UInt8? {
        guard response.count > 4, response[4] != 0 else { return nil }
        return response[4]
    }

    /// Percent and charging flag from a battery reply: params[0] charge, params[1] level flags, params[2] status.
    static func batteryStatus(from response: [UInt8], feature: BatteryFeature) -> (percent: Int, isCharging: Bool)? {
        guard response.count > 6 else { return nil }
        let isCharging = feature.chargingCodes.contains(response[6])
        let charge = Int(response[4])
        if charge != 0 { return BluetoothParser.validPercent(charge).map { ($0, isCharging) } }
        // 0 is "unknown" for BatteryStatus; UnifiedBattery devices without state-of-charge report only level flags.
        guard feature == .unified, let approx = approximatePercent(levelFlags: response[5]) else { return nil }
        return (approx, isCharging)
    }

    /// UnifiedBattery level flags → representative percent (highest set level wins).
    /// shortcut: shows an estimate as a plain percent; add an "approximate" flag to the UI if it misleads.
    static func approximatePercent(levelFlags: UInt8) -> Int? {
        if levelFlags & 0x08 != 0 { return 100 }  // full
        if levelFlags & 0x04 != 0 { return 50 }   // good
        if levelFlags & 0x02 != 0 { return 15 }   // low
        if levelFlags & 0x01 != 0 { return 5 }    // critical
        return nil
    }
}

/// HID++ battery features, in preference order.
enum BatteryFeature: UInt16, CaseIterable {
    case unified = 0x1004  // UnifiedBattery
    case legacy = 0x1000   // BatteryStatus

    var statusFunction: UInt8 { self == .unified ? 1 : 0 }

    /// Status codes meaning "on the charger": UnifiedBattery 1 charging, 2 slow, 3 full (4 error);
    /// BatteryStatus 1 recharging, 2 almost full, 3 full, 4 slow recharge.
    /// "Full" still means plugged in: a keyboard left on the cable at 100% reports 3, not 1.
    var chargingCodes: Set<UInt8> { self == .unified ? [1, 2, 3] : [1, 2, 3, 4] }
}

/// Where a device's battery feature lives; cached so later reads skip the lookup round trip.
struct FeatureRef: Equatable {
    let feature: BatteryFeature
    let index: UInt8
}

/// One battery value read over HID++. `address` is normalized (see `BluetoothDevice.normalizedAddress`).
struct HIDPPReading: Equatable {
    let address: String?
    let name: String
    let percent: Int
    var isCharging = false
}

/// Reads battery level and charging state from Logitech Bluetooth devices (macOS reports neither for some).
enum HIDPPBatteryReader {
    /// Short on purpose: a sleeping mouse should not hold up the refresh.
    static let responseTimeout: TimeInterval = 0.5
    private static let runLoopSlice: CFTimeInterval = 0.05
    /// Undocumented IOHIDDevice property holding the Bluetooth MAC as "d3-6f-e1-af-73-8f".
    private static let deviceAddressKey = "DeviceAddress"

    /// Readings, names of devices macOS refused to open (Input Monitoring not granted),
    /// and battery feature locations to pass back in on the next read.
    struct Result: Equatable {
        var readings: [HIDPPReading] = []
        var deniedDevices: [String] = []
        var features: [String: FeatureRef] = [:]
    }

    /// Reads only the devices in `wanted` (matched by address, else by name). Blocks the calling thread.
    /// Devices are opened one by one so one failure does not hide the rest; all need Input Monitoring.
    /// `knownFeatures` (keyed by address, else name) skips the feature lookup for devices seen before.
    /// shortcut: Bluetooth-direct devices only (device index 0xFF); add receiver slots 1...6 for Unifying/Bolt dongles.
    static func read(wanted: [BluetoothDevice], knownFeatures: [String: FeatureRef] = [:]) -> Result {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: HIDPP.logitechVendorID] as CFDictionary)
        guard let runLoop = CFRunLoopGetCurrent() else { return Result() }

        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        return devices.filter(supportsLongReports).reduce(into: Result()) { result, device in
            let name = property(device, kIOHIDProductKey) as? String ?? ""
            let address = (property(device, deviceAddressKey) as? String).map(BluetoothDevice.normalizedAddress)
            guard wanted.contains(where: { $0.matches(HIDPPReading(address: address, name: name, percent: 0)) })
            else { return }

            let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard openResult == kIOReturnSuccess else {
                Logger.app.notice("HID++: cannot open \(name, privacy: .private(mask: .hash)) (\(openResult, privacy: .public))")
                if openResult == kIOReturnNotPermitted { result.deniedDevices.append(name) }
                return
            }
            IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            defer {
                IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
                IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            let cacheKey = address ?? name
            guard let status = DeviceSession(device: device).batteryStatus(known: knownFeatures[cacheKey]) else {
                Logger.app.notice("HID++: no battery reply from \(name, privacy: .private(mask: .hash))")
                return
            }
            Logger.app.debug("HID++: \(name, privacy: .private(mask: .hash)) battery \(status.percent)% charging=\(status.isCharging)")
            result.features[cacheKey] = status.ref
            result.readings.append(
                HIDPPReading(address: address, name: name, percent: status.percent, isCharging: status.isCharging))
        }
    }

    /// Shows the macOS Input Monitoring prompt (only the first time) so blocked devices can be read.
    static func requestInputMonitoringAccess() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    private static func supportsLongReports(_ device: IOHIDDevice) -> Bool {
        let transport = property(device, kIOHIDTransportKey) as? String ?? ""
        let maxOutput = property(device, kIOHIDMaxOutputReportSizeKey) as? Int ?? 0
        return transport.localizedCaseInsensitiveContains("Bluetooth") && maxOutput >= HIDPP.longReportLength
    }

    private static func property(_ device: IOHIDDevice, _ key: String) -> Any? {
        IOHIDDeviceGetProperty(device, key as CFString)
    }

    /// Tries the cached feature first (indices can change after a firmware update), then looks features up
    /// in preference order. `send` is one request/reply round trip, nil on error or timeout.
    static func batteryStatus(
        known: FeatureRef?, send: ([UInt8]) -> [UInt8]?
    ) -> (percent: Int, isCharging: Bool, ref: FeatureRef)? {
        func query(_ ref: FeatureRef) -> (percent: Int, isCharging: Bool, ref: FeatureRef)? {
            send(HIDPP.request(featureIndex: ref.index, function: ref.feature.statusFunction))
                .flatMap { HIDPP.batteryStatus(from: $0, feature: ref.feature) }
                .map { ($0.percent, $0.isCharging, ref) }
        }
        if let known, let status = query(known) { return status }
        for feature in BatteryFeature.allCases {
            guard let index = send(HIDPP.featureLookup(feature.rawValue)).flatMap(HIDPP.featureIndex)
            else { continue }
            if let status = query(FeatureRef(feature: feature, index: index)) { return status }
        }
        return nil
    }

    /// One request/response conversation with a device; the matching input report lands in `reply`.
    private final class DeviceSession {
        private let device: IOHIDDevice
        private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        private var pending: [UInt8]?
        private var reply: [UInt8]?

        init(device: IOHIDDevice) { self.device = device }

        deinit {
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, nil, nil)
            buffer.deallocate()
        }

        func batteryStatus(known: FeatureRef?) -> (percent: Int, isCharging: Bool, ref: FeatureRef)? {
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, _, report, length in
                guard let context else { return }
                let session = Unmanaged<DeviceSession>.fromOpaque(context).takeUnretainedValue()
                session.receive(Array(UnsafeBufferPointer(start: report, count: length)))
            }, context)
            return HIDPPBatteryReader.batteryStatus(known: known, send: send)
        }

        private func receive(_ report: [UInt8]) {
            guard let pending, reply == nil else { return }
            if HIDPP.isResponse(report, to: pending) || HIDPP.isError(report, for: pending) { reply = report }
        }

        /// Sends one request and pumps the run loop until its reply or the timeout. Errors map to nil.
        private func send(_ request: [UInt8]) -> [UInt8]? {
            pending = request
            reply = nil
            defer { pending = nil }
            let result = IOHIDDeviceSetReport(
                device, kIOHIDReportTypeOutput, CFIndex(HIDPP.longReportID), request, request.count)
            guard result == kIOReturnSuccess else { return nil }

            let deadline = Date().addingTimeInterval(HIDPPBatteryReader.responseTimeout)
            while reply == nil, Date() < deadline {
                CFRunLoopRunInMode(.defaultMode, HIDPPBatteryReader.runLoopSlice, true)
            }
            guard let reply, !HIDPP.isError(reply, for: request) else { return nil }
            return reply
        }
    }
}

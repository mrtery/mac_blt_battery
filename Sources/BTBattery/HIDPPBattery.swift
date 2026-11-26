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
    static let unifiedBatteryFeature: UInt16 = 0x1004
    static let batteryStatusFeature: UInt16 = 0x1000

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

    /// Both UnifiedBattery.get_status (fn 1) and BatteryStatus.get_level (fn 0) put the percent in params[0].
    static func batteryPercent(from response: [UInt8]) -> Int? {
        guard response.count > 4 else { return nil }
        return BluetoothParser.validPercent(Int(response[4]))
    }

    /// UnifiedBattery (0x1004) charging_status in params[2]: 1 charging, 2 slow charging (3 = full, 4 = error).
    static let unifiedBatteryChargingCodes: Set<UInt8> = [1, 2]
    /// BatteryStatus (0x1000) status in params[2]: 1 recharging, 2 almost full, 4 slow recharge (3 = full).
    static let batteryStatusChargingCodes: Set<UInt8> = [1, 2, 4]

    static func isCharging(from response: [UInt8], chargingCodes: Set<UInt8>) -> Bool {
        response.count > 6 && chargingCodes.contains(response[6])
    }

    /// Percent plus charging flag from a battery reply; nil when the percent is invalid.
    static func batteryStatus(from response: [UInt8], chargingCodes: Set<UInt8>) -> (percent: Int, isCharging: Bool)? {
        batteryPercent(from: response).map { ($0, isCharging(from: response, chargingCodes: chargingCodes)) }
    }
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

    /// Readings plus names of devices macOS refused to open (Input Monitoring not granted).
    struct Result: Equatable {
        var readings: [HIDPPReading] = []
        var deniedDevices: [String] = []
    }

    /// Reads only the devices in `wanted` (matched by address, else by name). Blocks the calling thread.
    /// Devices are opened one by one: macOS gates keyboards behind Input Monitoring but not mice.
    /// shortcut: Bluetooth-direct devices only (device index 0xFF); add receiver slots 1...6 for Unifying/Bolt dongles.
    static func read(wanted: [BluetoothDevice]) -> Result {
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
                Logger.app.notice("HID++: cannot open \(name, privacy: .public) (\(openResult, privacy: .public))")
                if openResult == kIOReturnNotPermitted { result.deniedDevices.append(name) }
                return
            }
            IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            defer {
                IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
                IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            guard let status = DeviceSession(device: device).batteryStatus() else {
                Logger.app.notice("HID++: no battery reply from \(name, privacy: .public)")
                return
            }
            Logger.app.notice("HID++: \(name, privacy: .public) battery \(status.percent)% charging=\(status.isCharging)")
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

        func batteryStatus() -> (percent: Int, isCharging: Bool)? {
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, _, report, length in
                guard let context else { return }
                let session = Unmanaged<DeviceSession>.fromOpaque(context).takeUnretainedValue()
                session.receive(Array(UnsafeBufferPointer(start: report, count: length)))
            }, context)

            if let index = lookup(HIDPP.unifiedBatteryFeature),
               let reply = send(HIDPP.request(featureIndex: index, function: 1)),
               let status = HIDPP.batteryStatus(from: reply, chargingCodes: HIDPP.unifiedBatteryChargingCodes) {
                return status
            }
            if let index = lookup(HIDPP.batteryStatusFeature),
               let reply = send(HIDPP.request(featureIndex: index, function: 0)) {
                return HIDPP.batteryStatus(from: reply, chargingCodes: HIDPP.batteryStatusChargingCodes)
            }
            return nil
        }

        private func lookup(_ feature: UInt16) -> UInt8? {
            send(HIDPP.featureLookup(feature)).flatMap(HIDPP.featureIndex)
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

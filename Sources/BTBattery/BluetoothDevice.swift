import Foundation

struct BatteryLevel: Equatable, Identifiable {
    let label: String
    let percent: Int
    var id: String { label }
}

struct BluetoothDevice: Equatable, Identifiable {
    let name: String
    let address: String
    let kind: String
    let levels: [BatteryLevel]
    var isCharging = false
    /// Set by the parser on address-less devices that share a name, so list ids and alert keys stay unique.
    var idSuffix = ""
    var id: String { address.isEmpty ? name + idSuffix : address }

    var lowestPercent: Int? { levels.map(\.percent).min() }

    /// "D3:6F:E1:AF:73:8F" and "d3-6f-e1-af-73-8f" → "d3:6f:e1:af:73:8f".
    static func normalizedAddress(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: "-", with: ":")
    }

    /// Same device by Bluetooth address; by name only when either side has no address.
    func matches(_ reading: HIDPPReading) -> Bool {
        if let readingAddress = reading.address, !address.isEmpty {
            return Self.normalizedAddress(address) == readingAddress
        }
        return name == reading.name
    }

    /// Copy merged with a matching HID++ reading: charging state always, level only when macOS reported none.
    func merging(_ readings: [HIDPPReading]) -> BluetoothDevice {
        guard let reading = readings.first(where: matches) else { return self }
        let mergedLevels = levels.isEmpty
            ? [BatteryLevel(label: BluetoothParser.mainLabel, percent: reading.percent)]
            : levels
        return BluetoothDevice(name: name, address: address, kind: kind,
                               levels: mergedLevels, isCharging: reading.isCharging, idSuffix: idSuffix)
    }

    var symbolName: String {
        switch kind.lowercased() {
        case "keyboard": return "keyboard"
        case "mouse": return "computermouse"
        case "trackpad": return "rectangle.and.hand.point.up.left"
        case "headphones", "headset": return "headphones"
        case "speaker": return "hifispeaker"
        case "gamepad": return "gamecontroller"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}

enum BluetoothParser {
    static let mainLabel = "본체"

    /// system_profiler key suffix → label shown in UI, in display order.
    static let batteryKeys: [(key: String, label: String)] = [
        ("device_batteryLevelMain", mainLabel),
        ("device_batteryLevel", mainLabel),
        ("device_batteryLevelLeft", "왼쪽"),
        ("device_batteryLevelRight", "오른쪽"),
        ("device_batteryLevelCase", "케이스"),
    ]

    /// Parses `system_profiler SPBluetoothDataType -json` output into connected devices.
    static func parse(_ data: Data) throws -> [BluetoothDevice] {
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let controllers = root["SPBluetoothDataType"] as? [[String: Any]]
        else { throw ParseError.unexpectedFormat }

        let devices = controllers
            .flatMap { ($0["device_connected"] as? [[String: Any]]) ?? [] }
            .flatMap { entry in entry.compactMap { device(name: $0.key, info: $0.value) } }
        return withUniqueIDs(devices)
    }

    /// Second and later address-less devices with the same name get "#2", "#3"… appended to their id.
    static func withUniqueIDs(_ devices: [BluetoothDevice]) -> [BluetoothDevice] {
        var seen: [String: Int] = [:]
        return devices.map { device in
            guard device.address.isEmpty else { return device }
            let count = seen[device.name, default: 0] + 1
            seen[device.name] = count
            guard count > 1 else { return device }
            var copy = device
            copy.idSuffix = "#\(count)"
            return copy
        }
    }

    private static func device(name: String, info: Any) -> BluetoothDevice? {
        guard let info = info as? [String: Any] else { return nil }
        var seenLabels = Set<String>()
        let levels = batteryKeys.compactMap { key, label -> BatteryLevel? in
            guard let raw = info[key] as? String, let pct = percent(raw), seenLabels.insert(label).inserted
            else { return nil }
            return BatteryLevel(label: label, percent: pct)
        }
        return BluetoothDevice(
            name: name,
            address: info["device_address"] as? String ?? "",
            kind: info["device_minorType"] as? String ?? "",
            levels: levels
        )
    }

    /// "85%" → 85; rejects anything outside 0...100.
    static func percent(_ raw: String) -> Int? {
        let digits = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
        return Int(digits).flatMap(validPercent)
    }

    /// Shared range check for every battery source.
    static func validPercent(_ value: Int) -> Int? {
        (0...100).contains(value) ? value : nil
    }

    enum ParseError: LocalizedError {
        case unexpectedFormat
        var errorDescription: String? { "블루투스 정보 형식을 읽을 수 없습니다." }
    }
}

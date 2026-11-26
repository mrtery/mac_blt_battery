import Foundation

@MainActor
final class BatteryStore: ObservableObject {
    static let refreshInterval: TimeInterval = 60

    @Published private(set) var devices: [BluetoothDevice] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    /// Devices macOS would not let us open for HID++ (needs Input Monitoring).
    @Published private(set) var hidppDeniedDevices: [String] = []
    /// Low-battery notification threshold in percent; saved and applied right away.
    @Published var alertThreshold = AlertThreshold.validated(
        UserDefaults.standard.integer(forKey: AlertThreshold.defaultsKey)
    ) {
        didSet {
            let valid = AlertThreshold.validated(alertThreshold)
            guard valid == alertThreshold else { alertThreshold = valid; return }
            UserDefaults.standard.set(valid, forKey: AlertThreshold.defaultsKey)
            notifyLowBattery()
        }
    }

    private var timer: Timer?
    private let notifier = Notifier()
    private var lowAlertedKeys: Set<String> = []
    private var hidppReadings: [HIDPPReading] = []

    init() {
        notifier.requestAuthorization()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Lowest battery among all devices, for the menu bar label.
    var lowestPercent: Int? { devices.compactMap(\.lowestPercent).min() }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let parsed = try BluetoothParser.parse(await Self.runSystemProfiler())
                // Show macOS's values right away (with the last HID++ values), then fill in fresh HID++ ones.
                // HID++ runs for every device: it is the only source of charging state. Non-Logitech devices are skipped by the reader.
                publish(parsed)
                errorMessage = nil
                lastUpdated = Date()
                if !parsed.isEmpty {
                    let result = await Self.readHIDPPBatteries(wanted: parsed)
                    hidppReadings = result.readings
                    hidppDeniedDevices = result.deniedDevices
                    publish(parsed)
                }
                notifyLowBattery()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Asks macOS for Input Monitoring, then re-reads. macOS may need the app relaunched after granting.
    func requestHIDPPAccess() {
        HIDPPBatteryReader.requestInputMonitoringAccess()
        refresh()
    }

    private func publish(_ parsed: [BluetoothDevice]) {
        devices = parsed
            .map { $0.merging(hidppReadings) }
            .sorted { ($0.lowestPercent ?? 101, $0.name) < ($1.lowestPercent ?? 101, $1.name) }
    }

    private func notifyLowBattery() {
        let result = LowBatteryAlerts.check(devices, alreadyAlerted: lowAlertedKeys, threshold: alertThreshold)
        lowAlertedKeys = result.lowKeys
        for alert in result.alerts {
            let showsLabel = devices.first { $0.name == alert.deviceName }.map { $0.levels.count > 1 } ?? false
            notifier.post(title: "배터리 부족", body: LowBatteryAlerts.message(for: alert, showsLabel: showsLabel))
        }
    }

    /// shortcut: blocks a pool thread (≤0.5s per request) while pumping its run loop; move to a dedicated Thread if devices multiply.
    private static func readHIDPPBatteries(wanted: [BluetoothDevice]) async -> HIDPPBatteryReader.Result {
        await Task.detached { HIDPPBatteryReader.read(wanted: wanted) }.value
    }

    private static func runSystemProfiler() async throws -> Data {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPBluetoothDataType", "-json"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ProfilerError.failed(process.terminationStatus) }
            return data
        }.value
    }

    enum ProfilerError: LocalizedError {
        case failed(Int32)
        var errorDescription: String? {
            if case .failed(let code) = self { return "system_profiler 실행 실패 (코드 \(code))" }
            return nil
        }
    }
}

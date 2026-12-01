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
    private var lowAlertedKeys = Set(
        UserDefaults.standard.stringArray(forKey: AlertThreshold.alertedKeysDefaultsKey) ?? []
    ) {
        didSet {
            guard lowAlertedKeys != oldValue else { return }
            UserDefaults.standard.set(lowAlertedKeys.sorted(), forKey: AlertThreshold.alertedKeysDefaultsKey)
        }
    }
    private var hidppReadings: [HIDPPReading] = []
    private var hidppFeatures: [String: FeatureRef] = [:]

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
                    let result = await Self.readHIDPPBatteries(wanted: parsed, knownFeatures: hidppFeatures)
                    hidppFeatures.merge(result.features) { $1 }
                    // A device that misses one 0.5 s reply keeps its last reading instead of flickering off.
                    let missed = hidppReadings.filter { old in
                        parsed.contains { $0.matches(old) } && !result.readings.contains { ($0.address ?? $0.name) == (old.address ?? old.name) }
                    }
                    hidppReadings = result.readings + missed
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
            notifier.post(title: "배터리 부족", body: LowBatteryAlerts.message(for: alert))
        }
    }

    /// shortcut: blocks a pool thread (≤0.5s per request) while pumping its run loop; move to a dedicated Thread if devices multiply.
    private static func readHIDPPBatteries(
        wanted: [BluetoothDevice], knownFeatures: [String: FeatureRef]
    ) async -> HIDPPBatteryReader.Result {
        await Task.detached { HIDPPBatteryReader.read(wanted: wanted, knownFeatures: knownFeatures) }.value
    }

    /// Kills a hung system_profiler so `isLoading` is always released and later refreshes still run.
    nonisolated static let profilerTimeout: TimeInterval = 10

    private static func runSystemProfiler() async throws -> Data {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPBluetoothDataType", "-json"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + profilerTimeout) {
                if process.isRunning { process.terminate() }
            }
            // Returns at EOF, i.e. when the process exits or is terminated above.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationReason == .uncaughtSignal { throw ProfilerError.timedOut }
            guard process.terminationStatus == 0 else { throw ProfilerError.failed(process.terminationStatus) }
            return data
        }.value
    }

    enum ProfilerError: LocalizedError {
        case failed(Int32)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .failed(let code): return "system_profiler 실행 실패 (코드 \(code))"
            case .timedOut: return "블루투스 정보 조회 시간 초과 (\(Int(BatteryStore.profilerTimeout))초)"
            }
        }
    }
}

import Foundation

@MainActor
final class BatteryStore: ObservableObject {
    /// What the store reads from and writes to; `live` in the app, fakes in tests.
    struct Dependencies {
        var readProfiler: @Sendable () async throws -> Data
        var readHIDPP: @Sendable ([BluetoothDevice], [String: FeatureRef]) async -> HIDPPBatteryReader.Result
        var notify: @MainActor (_ title: String, _ body: String) -> Void
        var defaults: UserDefaults
        var startsTimers: Bool

        @MainActor static var live: Dependencies {
            let notifier = Notifier()
            notifier.requestAuthorization()
            return Dependencies(
                readProfiler: { try await BatteryStore.runSystemProfiler() },
                readHIDPP: { await BatteryStore.readHIDPPBatteries(wanted: $0, knownFeatures: $1) },
                notify: notifier.post,
                defaults: .standard,
                startsTimers: true)
        }
    }

    static let refreshInterval: TimeInterval = 60
    /// Charging state is re-read this often over HID++ alone: the devices send no event when the cable goes in or out.
    static let chargingPollInterval: TimeInterval = 5

    @Published private(set) var devices: [BluetoothDevice] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    /// Devices macOS would not let us open for HID++ (needs Input Monitoring).
    @Published private(set) var hidppDeniedDevices: [String] = []
    /// Low-battery notification threshold in percent; saved and applied right away.
    @Published var alertThreshold: Int {
        didSet {
            let valid = AlertThreshold.validated(alertThreshold)
            guard valid == alertThreshold else { alertThreshold = valid; return }
            deps.defaults.set(valid, forKey: AlertThreshold.defaultsKey)
            notifyLowBattery()
        }
    }

    private var timer: Timer?
    private var chargingTimer: Timer?
    private var isPolling = false
    /// Last system_profiler result, reused by the charging poll.
    private var connected: [BluetoothDevice] = []
    private let deps: Dependencies
    private var lowAlertedKeys: Set<String> {
        didSet {
            guard lowAlertedKeys != oldValue else { return }
            deps.defaults.set(lowAlertedKeys.sorted(), forKey: AlertThreshold.alertedKeysDefaultsKey)
        }
    }
    private var hidppReadings = HeldReadings()
    private var hidppFeatures: [String: FeatureRef] = [:]

    init(dependencies: Dependencies = .live) {
        deps = dependencies
        alertThreshold = AlertThreshold.validated(deps.defaults.integer(forKey: AlertThreshold.defaultsKey))
        lowAlertedKeys = Set(deps.defaults.stringArray(forKey: AlertThreshold.alertedKeysDefaultsKey) ?? [])
        refresh()
        guard deps.startsTimers else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        chargingTimer = Timer.scheduledTimer(withTimeInterval: Self.chargingPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollCharging() }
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
                let parsed = try BluetoothParser.parse(await deps.readProfiler())
                // Show macOS's values right away (with the last HID++ values), then fill in fresh HID++ ones.
                // HID++ runs for every device: it is the only source of charging state. Non-Logitech devices are skipped by the reader.
                connected = parsed
                publish(parsed)
                errorMessage = nil
                lastUpdated = Date()
                if !parsed.isEmpty {
                    let result = await deps.readHIDPP(parsed, hidppFeatures)
                    hidppFeatures.merge(result.features) { $1 }
                    hidppReadings = hidppReadings.updated(with: result.readings, connected: parsed)
                    hidppDeniedDevices = result.deniedDevices
                    publish(parsed)
                }
                notifyLowBattery()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Re-reads only devices that already answered HID++, so devices macOS will not open are not retried every few seconds.
    func pollCharging() {
        let targets = Self.pollTargets(connected, readings: hidppReadings.readings)
        guard !isLoading, !isPolling, !targets.isEmpty else { return }
        isPolling = true
        Task {
            defer { isPolling = false }
            let result = await deps.readHIDPP(targets, hidppFeatures)
            hidppReadings = hidppReadings.refreshed(with: result.readings)
            let before = devices
            publish(connected)
            if devices != before { notifyLowBattery() }
        }
    }

    nonisolated static func pollTargets(_ connected: [BluetoothDevice], readings: [HIDPPReading]) -> [BluetoothDevice] {
        connected.filter { device in readings.contains(where: device.matches) }
    }

    /// Asks macOS for Input Monitoring, then re-reads. macOS may need the app relaunched after granting.
    func requestHIDPPAccess() {
        HIDPPBatteryReader.requestInputMonitoringAccess()
        refresh()
    }

    private func publish(_ parsed: [BluetoothDevice]) {
        devices = parsed
            .map { $0.merging(hidppReadings.readings) }
            .sorted(by: Self.lowestFirst)
    }

    /// Lowest battery first; devices without a level go last, ties by name.
    nonisolated static func lowestFirst(_ a: BluetoothDevice, _ b: BluetoothDevice) -> Bool {
        (a.lowestPercent ?? 101, a.name) < (b.lowestPercent ?? 101, b.name)
    }

    private func notifyLowBattery() {
        let result = LowBatteryAlerts.check(devices, alreadyAlerted: lowAlertedKeys, threshold: alertThreshold)
        lowAlertedKeys = result.lowKeys
        for alert in result.alerts {
            deps.notify("배터리 부족", LowBatteryAlerts.message(for: alert))
        }
    }

    /// Runs on its own thread: the reader blocks while pumping that thread's run loop (≤0.5 s per request),
    /// which must not tie up a Swift concurrency pool thread.
    private static func readHIDPPBatteries(
        wanted: [BluetoothDevice], knownFeatures: [String: FeatureRef]
    ) async -> HIDPPBatteryReader.Result {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: HIDPPBatteryReader.read(wanted: wanted, knownFeatures: knownFeatures))
            }
            thread.name = "HID++ battery reader"
            thread.start()
        }
    }

    /// Kills a hung system_profiler so `isLoading` is always released and later refreshes still run.
    nonisolated static let profilerTimeout: TimeInterval = 10

    static func runSystemProfiler() async throws -> Data {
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

/// HID++ readings kept between refreshes. A connected device that misses a reply (the 0.5 s timeout,
/// a sleeping keyboard) keeps its last reading for `maxMisses` refreshes, then drops it, so a stale
/// "charging" state cannot hide low-battery alerts for long.
struct HeldReadings: Equatable {
    static let maxMisses = 2

    private(set) var readings: [HIDPPReading] = []
    private var misses: [String: Int] = [:]

    func updated(with fresh: [HIDPPReading], connected: [BluetoothDevice]) -> HeldReadings {
        let freshKeys = Set(fresh.map(Self.key))
        let kept = readings.filter { old in
            !freshKeys.contains(Self.key(old)) && connected.contains { $0.matches(old) }
                && misses[Self.key(old), default: 0] < Self.maxMisses
        }
        var next = HeldReadings()
        next.readings = fresh + kept
        // uniquingKeysWith: one device can expose two HID interfaces, giving two readings with the same key.
        next.misses = Dictionary(kept.map { (Self.key($0), misses[Self.key($0), default: 0] + 1) }, uniquingKeysWith: max)
        return next
    }

    /// Applies fresh readings from the charging poll; a missed poll reply is not counted as a miss,
    /// so a keyboard asleep between keystrokes keeps its reading until the next full refresh.
    func refreshed(with fresh: [HIDPPReading]) -> HeldReadings {
        let freshKeys = Set(fresh.map(Self.key))
        var next = self
        next.readings = fresh + readings.filter { !freshKeys.contains(Self.key($0)) }
        next.misses = misses.filter { !freshKeys.contains($0.key) }
        return next
    }

    private static func key(_ reading: HIDPPReading) -> String { reading.address ?? reading.name }
}

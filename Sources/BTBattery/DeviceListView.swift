import SwiftUI

struct DeviceListView: View {
    static let inputMonitoringSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
    @ObservedObject var store: BatteryStore
    @ObservedObject var launchAtLogin: LaunchAtLogin

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
                .padding(.vertical, 6)
            Divider()
            settings
            Divider()
            footer
        }
        .frame(width: 320)
        .onAppear(perform: launchAtLogin.refresh)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("배터리 부족 알림")
                Spacer()
                Picker("배터리 부족 알림", selection: $store.alertThreshold) {
                    ForEach(AlertThreshold.options, id: \.self) { Text("\($0)% 이하").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .controlSize(.small)
            Toggle("로그인 시 자동 실행", isOn: Binding(
                get: { launchAtLogin.isEnabled },
                set: { launchAtLogin.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            if let message = launchAtLogin.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var header: some View {
        HStack {
            Text("블루투스 배터리").font(.headline)
            Spacer()
            if store.isLoading { ProgressView().controlSize(.small) }
            Button(action: store.refresh) { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("새로고침")
                .accessibilityLabel("새로고침")
                .disabled(store.isLoading)
        }
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        if let error = store.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .padding(12)
        } else if store.devices.isEmpty {
            Text(store.lastUpdated == nil ? "불러오는 중…" : "연결된 블루투스 장치가 없습니다.")
                .foregroundStyle(.secondary)
                .padding(12)
        } else {
            ForEach(store.devices) { DeviceRow(device: $0) }
            if !store.hidppDeniedDevices.isEmpty { permissionHint }
        }
    }

    private var permissionHint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(store.hidppDeniedDevices.joined(separator: ", "))의 충전 상태를 읽으려면 '입력 모니터링' 권한이 필요합니다. 허용 후 앱을 다시 실행해 주세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("권한 요청", action: store.requestHIDPPAccess)
                Button("설정 열기") { NSWorkspace.shared.open(Self.inputMonitoringSettingsURL) }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack {
            if let updated = store.lastUpdated {
                Text("업데이트 \(updated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("종료") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .keyboardShortcut("q")
        }
        .padding(12)
    }
}

struct DeviceRow: View {
    let device: BluetoothDevice

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: device.symbolName)
                .font(.title2)
                .frame(width: 30)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(device.name).font(.body.weight(.medium)).lineLimit(1)
                    if device.isCharging { ChargingBadge() }
                }
                if device.levels.isEmpty {
                    Text("배터리 정보 없음").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(device.levels) {
                        BatteryBar(level: $0, showsLabel: device.levels.count > 1, isCharging: device.isCharging)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct BatteryBar: View {
    let level: BatteryLevel
    let showsLabel: Bool
    var isCharging = false

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel {
                Text(level.label).font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            }
            ProgressView(value: Double(level.percent), total: 100)
                .tint(isCharging ? .green : BatteryStyle.color(for: level.percent))
            Text("\(level.percent)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(level.percent <= BatteryStyle.lowThreshold ? .red : .primary)
                .frame(width: 36, alignment: .trailing)
        }
    }
}

/// High-contrast "charging" pill: white on green reads in light and dark mode.
struct ChargingBadge: View {
    var body: some View {
        Label("충전 중", systemImage: "bolt.fill")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.green))
            .fixedSize()
    }
}

import SwiftUI
import AppKit
import MechrevoKit

struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue
    @AppStorage("showMenuBarTemp") private var showMenuBarTemp = true
    @State private var customLimitSlider: Double = 80
    @State private var copiedDiag = false

    private var appearance: Binding<PanelAppearance> {
        Binding(
            get: { PanelAppearance(rawValue: appearanceRaw) ?? .auto },
            set: { appearanceRaw = $0.rawValue }
        )
    }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            batteryTab
                .tabItem { Label("Battery", systemImage: "battery.75percent") }
            hardwareTab
                .tabItem { Label("Hardware", systemImage: "cpu") }
        }
        .frame(width: 500, height: 420)
        .onAppear {
            model.refresh()
            customLimitSlider = Double(model.state.chargeLimitPercent)
        }
        .onChange(of: model.state.chargeLimitPercent) { newVal in
            customLimitSlider = Double(newVal)
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.launchAtLogin = $0 }
                ))
                Toggle("Show CPU temperature in menu bar", isOn: $showMenuBarTemp)
                Toggle("Show on-screen HUD for hardware hotkeys", isOn: $model.showHUD)
                Toggle("Restore performance mode, fan & Fn lock after sleep", isOn: $model.restoreAfterWake)
            }

            Section("Appearance") {
                Picker("Menu bar panel appearance", selection: appearance) {
                    ForEach(PanelAppearance.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Fan Tachometer Compatibility") {
                Picker("GPU fan RPM low-byte register", selection: $model.gpuLowByteMode) {
                    ForEach(GpuFanLowByteMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Text("Different Tongfang BIOS versions store the secondary fan's low byte at 0x046B or 0x046D. Keep on Auto-detect unless GPU RPM reads inaccurately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Battery & Power

    private var batteryTab: some View {
        Form {
            Section("Hardware Charge Limit") {
                HStack(spacing: 8) {
                    chargePresetButton("Station (60%)", percent: 60)
                    chargePresetButton("Balanced (80%)", percent: 80)
                    chargePresetButton("Full (100%)", percent: 100)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Custom upper limit")
                        Spacer()
                        Text(Int(customLimitSlider) >= 100 ? L("Off (100%)") : "\(Int(customLimitSlider))%")
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    }
                    HStack {
                        Slider(value: $customLimitSlider, in: 40...100, step: 5)
                        Button("Apply") {
                            model.setBatteryChargeLimit(Int(customLimitSlider))
                        }
                        .glassButtonStyle()
                        .disabled(!model.driverConnected)
                    }
                }

                Toggle(isOn: $model.persistBatteryWithPulse) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Persist limit in EC firmware (2.5 s pulse)")
                        Text("Briefly opens EC gate 0x07C3 so the charge cap survives reboots on Tongfang models that require it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Charging & Power Switches") {
                Toggle("Always-on USB charging while off", isOn: Binding(
                    get: { model.state.usbAlwaysOn },
                    set: { model.setUsbAlwaysOn($0) }
                ))
                .disabled(!model.driverConnected)

                Toggle("Power on automatically when AC is connected", isOn: Binding(
                    get: { model.state.acAutoBoot },
                    set: { model.setAcAutoBoot($0) }
                ))
                .disabled(!model.driverConnected)
            }

            if let b = model.battery {
                Section("Battery Status (AppleSmartBattery)") {
                    LabeledContent("Charge", value: b.percent.map { "\($0)%" } ?? "—")
                    if let h = b.healthPercent {
                        LabeledContent("Health", value: "\(h)% (\(b.maxCapacity ?? 0) / \(b.designCapacity ?? 0) mAh)")
                    }
                    if let c = b.cycleCount {
                        LabeledContent("Cycle count", value: "\(c)")
                    }
                    if let w = b.watts {
                        LabeledContent("Power draw", value: String(format: "%.1f W", w))
                    }
                    if let t = b.temperatureC {
                        LabeledContent("Battery temperature", value: String(format: "%.1f °C", t))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chargePresetButton(_ title: LocalizedStringKey, percent: Int) -> some View {
        let active = model.state.chargeLimitPercent == percent
        return Button(title) {
            customLimitSlider = Double(percent)
            model.setBatteryChargeLimit(percent)
        }
        .glassButtonStyle(prominent: active)
        .disabled(!model.driverConnected)
    }

    // MARK: - Hardware & Diagnostics

    private var hardwareTab: some View {
        Form {
            Section("Hardware Switches") {
                Toggle("Fn Lock (media & shortcuts without Fn)", isOn: Binding(
                    get: { model.state.fnLock },
                    set: { model.setFnLock($0) }
                ))
                .disabled(!model.driverConnected)

                Toggle("Lock Windows / Command key", isOn: Binding(
                    get: { model.state.winKeyLocked },
                    set: { model.setWinKeyLock($0) }
                ))
                .disabled(!model.driverConnected)

                Toggle("Built-in Camera Power", isOn: Binding(
                    get: { model.state.cameraEnabled },
                    set: { model.setCameraEnabled($0) }
                ))
                .disabled(!model.driverConnected)
            }

            Section("Driver & System Info") {
                LabeledContent("Model", value: model.machine.model)
                if let cpu = model.machine.cpuBrand {
                    LabeledContent("Processor", value: cpu)
                }
                if let oc = model.machine.opencoreVersion {
                    LabeledContent("OpenCore", value: oc)
                }
                LabeledContent(
                    "MechrevoEC.kext",
                    value: model.driverConnected
                        ? "v\(model.capabilities.driverVersion) · \(model.capabilities.driverCaps.summary)"
                        : L("Not loaded")
                )
                if model.driverConnected {
                    LabeledContent(
                        "Uniwill Project ID",
                        value: String(format: "0x%02X (%d)", model.capabilities.projectID, model.capabilities.projectID)
                    )
                    LabeledContent("Keyboard Backlight", value: model.capabilities.keyboardBackend.rawValue)
                }

                HStack {
                    Button("Reconnect Driver") { model.connectAndStart() }
                        .glassButtonStyle()
                    Spacer()
                    Button(copiedDiag ? "Copied!" : "Copy Diagnostics") {
                        let report = model.buildDiagnosticsReport()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        copiedDiag = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedDiag = false }
                    }
                    .glassButtonStyle(prominent: copiedDiag)
                }
            }
        }
        .formStyle(.grouped)
    }
}

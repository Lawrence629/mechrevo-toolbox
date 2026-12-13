import SwiftUI
import AppKit
import MechrevoKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if args.contains("--demo-hud") {
            HUD.shared.show(.performance(.turbo), seconds: 4)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { NSApp.terminate(nil) }
        }
    }
}

enum MenuBarFanFormat: String, CaseIterable, Identifiable {
    case compact, rpm, duty
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .compact: return "Compact (2.2k/2.3k)"
        case .rpm:     return "Full RPM (2200/2286)"
        case .duty:    return "Duty (40%/40%)"
        }
    }
}

@main
struct MechrevoToolboxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ToolboxModel()

    @AppStorage("mbShowMode") private var mbShowMode = true
    @AppStorage("mbShowCPU") private var mbShowCPU = true
    @AppStorage("mbShowGPU") private var mbShowGPU = true
    @AppStorage("mbShowFans") private var mbShowFans = true
    @AppStorage("mbFanFormat") private var mbFanFormatRaw = MenuBarFanFormat.compact.rawValue

    private var fanFormat: MenuBarFanFormat {
        MenuBarFanFormat(rawValue: mbFanFormatRaw) ?? .compact
    }

    var body: some Scene {
        MenuBarExtra {
            ToolboxView()
                .environmentObject(model)
        } label: {
            menuBarLabel
        }
        .menuBarExtraStyle(.window)

        Window("Fan & Power Control", id: "tuning") {
            FanControlWindow()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }

    private var menuBarLabel: some View {
        let symbol: String = {
            if !model.driverConnected { return "laptopcomputer" }
            if model.state.fanBoost { return "wind" }
            return model.state.performanceMode.symbol
        }()
        let summary = buildMenuBarSummary()
        return HStack(spacing: 4) {
            Image(systemName: symbol)
            if !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
            }
        }
        .accessibilityLabel("Mechrevo Toolbox, \(model.state.performanceMode.title)")
    }

    private func buildMenuBarSummary() -> String {
        guard model.driverConnected else { return "" }
        var parts: [String] = []

        if mbShowMode {
            if model.state.fanBoost {
                parts.append(L("ModeShort.boost"))
            } else {
                switch model.state.performanceMode {
                case .office:   parts.append(L("ModeShort.office"))
                case .balanced: parts.append(L("ModeShort.balanced"))
                case .turbo:    parts.append(L("ModeShort.turbo"))
                case .custom:   parts.append(L("ModeShort.custom"))
                }
            }
        }

        let s = model.state.sensors
        var tempParts: [String] = []
        if mbShowCPU, let cpu = s.cpuTempC {
            let prefix = (mbShowGPU && (s.gpuTempC ?? 0) > 0) || mbShowMode || mbShowFans ? "C " : ""
            tempParts.append("\(prefix)\(cpu)°")
        }
        if mbShowGPU, let gpu = s.gpuTempC, gpu > 0 {
            tempParts.append("G \(gpu)°")
        }
        if !tempParts.isEmpty {
            parts.append(tempParts.joined(separator: " "))
        }

        if mbShowFans {
            if let fanText = formatMenuBarFans(s) {
                parts.append(fanText)
            }
        }

        return parts.joined(separator: "  ")
    }

    private func formatMenuBarFans(_ s: Sensors) -> String? {
        switch fanFormat {
        case .compact:
            guard let f1 = s.cpuFanRPM else { return nil }
            let s1 = f1 == 0 ? "0" : String(format: "%.1fk", Double(f1) / 1000.0)
            if let f2 = s.gpuFanRPM {
                let s2 = f2 == 0 ? "0" : String(format: "%.1fk", Double(f2) / 1000.0)
                return "\(s1)/\(s2)"
            }
            return s1
        case .rpm:
            guard let f1 = s.cpuFanRPM else { return nil }
            if let f2 = s.gpuFanRPM { return "\(f1)/\(f2)" }
            return "\(f1)"
        case .duty:
            guard let d1 = s.cpuFanDutyPercent else { return nil }
            if let d2 = s.gpuFanDutyPercent { return "\(d1)%/\(d2)%" }
            return "\(d1)%"
        }
    }
}

/// Primary menu bar control island in macOS 26 Tahoe Liquid Glass style.
struct ToolboxView: View {
    @EnvironmentObject var model: ToolboxModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue

    private var appearance: PanelAppearance { PanelAppearance(rawValue: appearanceRaw) ?? .auto }
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let err = model.driverError {
                driverWarningCard(err)
            }
            performanceCard
            fanControlCard
            keyboardCard
            if let err = model.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            footer
        }
        .padding(14)
        .frame(width: 368)
        .background(PanelGlassBackground(cornerRadius: panelCornerRadius, appearance: appearance))
        .panelAppearance(appearance)
        .onAppear { model.refresh() }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Mechrevo Toolbox").font(.headline)
            Spacer()
            if model.driverConnected {
                Text(verbatim: "v" + appVersion)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Driver Offline")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 4)
    }

    private func driverWarningCard(_ message: String) -> some View {
        PanelCard {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Add MechrevoEC.kext to EFI/OC/Kexts and reboot.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { model.connectAndStart() }
                    .buttonStyle(PanelPillButtonStyle())
            }
        }
    }

    // MARK: - Performance Mode & Live Sensors Card

    private var performanceCard: some View {
        PanelCard {
            PanelRow(title: "Performance Mode", symbol: "gauge.with.dots.needle.67percent", color: .orange)
            ModeButtonRow(
                items: PerformanceMode.allCases,
                selected: model.driverConnected ? model.state.performanceMode : nil,
                symbol: { $0.symbol },
                title: { $0.title },
                accent: { modeAccent($0) },
                minHeight: 40
            ) { mode in
                model.setPerformanceMode(mode, showFeedbackHUD: true)
            }
            .disabled(!model.driverConnected)

            if model.driverConnected {
                PanelDivider()
                PanelRow(title: "Temperature", symbol: "thermometer.medium", color: .red, bold: false) {
                    Text(verbatim: tempSummary)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                PanelRow(title: "Fans", symbol: "fan.fill", color: .teal, bold: false) {
                    Text(verbatim: fanSummary)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Fan Control Card

    private var fanControlCard: some View {
        PanelCard {
            PanelRow(title: "Fan Control", symbol: "wind", color: .cyan) {
                Button {
                    openTuningWindow()
                } label: {
                    Label("Curve & TDP", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(PanelPillButtonStyle())
            }

            ModeButtonRow(
                items: FanControlMode.allCases,
                selected: model.driverConnected ? model.state.fanControlMode : nil,
                symbol: { $0.symbol },
                title: { $0.title },
                accent: { fanAccent($0) },
                minHeight: 38
            ) { mode in
                model.setFanMode(mode)
            }
            .disabled(!model.driverConnected)

            if model.driverConnected && model.state.fanControlMode == .manual {
                PanelDivider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Manual Speed").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(model.manualCpuPercent)%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(model.manualCpuPercent) },
                                set: { v in
                                    let pct = Int(v.rounded())
                                    model.manualCpuPercent = pct
                                    if model.linkManualFans { model.manualGpuPercent = pct }
                                }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        Button("Set") { model.applyManualFanSpeed() }
                            .buttonStyle(PanelPillButtonStyle(active: true, tint: .cyan))
                    }
                }
            }
        }
    }

    // MARK: - Keyboard Backlight & Quick Switches Card

    private var keyboardCard: some View {
        PanelCard {
            PanelRow(
                title: "Fn Lock",
                subtitle: "Use media & hotkey shortcuts without holding Fn",
                symbol: "keyboard.fill",
                color: .blue
            ) {
                Toggle("", isOn: Binding(
                    get: { model.state.fnLock },
                    set: { model.setFnLock($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!model.driverConnected)
            }

            if model.driverConnected && model.capabilities.keyboardBackend != .none {
                PanelDivider()
                PanelRow(title: "Keyboard Backlight", symbol: "light.max", color: .indigo, bold: false) {
                    Picker("", selection: Binding(
                        get: { model.kbdLevel },
                        set: { lvl in
                            model.applyKeyboardLighting(
                                effect: lvl == 0 ? .off : (model.kbdEffect == .off ? .staticColor : model.kbdEffect),
                                level: lvl,
                                showFeedbackHUD: true
                            )
                        }
                    )) {
                        Text("Off").tag(0)
                        Text("1").tag(1)
                        Text("2").tag(2)
                        Text("3").tag(3)
                        Text("4").tag(4)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 155)
                }

                if model.capabilities.keyboardBackend == .iteFourZoneHID || model.capabilities.keyboardBackend == .ecSingleZoneRGB {
                    HStack(spacing: 7) {
                        colorDot(.white, display: .white)
                        colorDot(.cyan, display: .cyan)
                        colorDot(.blue, display: .blue)
                        colorDot(.green, display: .green)
                        colorDot(.orange, display: .orange)
                        colorDot(.purple, display: .purple)
                        colorDot(.red, display: .red)
                        Spacer()
                        Button("Rainbow") {
                            let lvl = max(1, model.kbdLevel)
                            model.applyKeyboardLighting(effect: .rainbow, level: lvl)
                        }
                        .buttonStyle(PanelPillButtonStyle(
                            active: model.kbdEffect == .rainbow && model.kbdLevel > 0,
                            tint: .purple
                        ))
                    }
                }
            }
        }
    }

    private func colorDot(_ rgb: LEDColor, display: Color) -> some View {
        let selected = model.kbdEffect == .staticColor && model.kbdColor == rgb && model.kbdLevel > 0
        return Button {
            let lvl = max(1, model.kbdLevel)
            model.applyKeyboardLighting(effect: .staticColor, level: lvl, color: rgb)
        } label: {
            Circle()
                .fill(display)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(selected ? Color.white : Color.primary.opacity(0.25), lineWidth: selected ? 2 : 0.7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openTuningWindow()
            } label: {
                Label("Fan & Power", systemImage: "slider.horizontal.3").fixedSize()
            }
            .buttonStyle(PanelCapsuleButtonStyle())

            if model.driverConnected {
                Button {
                    let next = model.state.chargeLimitPercent < 100 ? 100 : 80
                    model.setBatteryChargeLimit(next)
                } label: {
                    Label(
                        model.state.chargeLimitPercent < 100 ? "\(model.state.chargeLimitPercent)%" : "100%",
                        systemImage: model.state.chargeLimitPercent < 100 ? "battery.75percent" : "battery.100percent"
                    )
                    .fixedSize()
                }
                .buttonStyle(PanelCapsuleButtonStyle())
                .help(L("Toggle 80% battery conservation limit"))
            }

            Spacer(minLength: 6)

            Group {
                OpenSettingsButton()
                Button { NSApplication.shared.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .help(L("Quit"))
                .accessibilityLabel(Text("Quit"))
            }
            .buttonStyle(PanelCircleButtonStyle())
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private func openTuningWindow() {
        NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
        openWindow(id: "tuning")
        NSApp.activate(ignoringOtherApps: true)
    }

    private var tempSummary: String {
        let cpu = model.state.sensors.cpuTempC.map { "CPU \($0)°C" } ?? "CPU —"
        if let gpu = model.state.sensors.gpuTempC, gpu > 0 {
            return "\(cpu) · GPU \(gpu)°C"
        }
        return cpu
    }

    private var fanSummary: String {
        let f1 = formatRpm(model.state.sensors.cpuFanRPM)
        let f2 = formatRpm(model.state.sensors.gpuFanRPM)
        if let d1 = model.state.sensors.cpuFanDutyPercent {
            return "\(f1) · \(f2) (\(d1)%)"
        }
        return "\(f1) · \(f2)"
    }

    private func formatRpm(_ rpm: Int?) -> String {
        guard let rpm else { return "—" }
        return rpm == 0 ? L("Off") : rpm.formatted(.number.grouping(.automatic)) + " rpm"
    }

    private func modeAccent(_ mode: PerformanceMode) -> Color {
        switch mode {
        case .office:   return .green
        case .balanced: return .blue
        case .turbo:    return .orange
        case .custom:   return .purple
        }
    }

    private func fanAccent(_ mode: FanControlMode) -> Color {
        switch mode {
        case .auto:   return .blue
        case .boost:  return .red
        case .manual: return .cyan
        case .curve:  return .teal
        }
    }
}

import Foundation
import SwiftUI
import AppKit
import ServiceManagement
import WidgetKit
import MechrevoKit

/// Central `@MainActor` state store driving MechrevoToolbox's menu bar panel, Fan & Power tuning
/// window, Settings, WMI hardware hotkey HUD, sleep/wake restoration, and WidgetKit snapshots.
@MainActor
final class ToolboxModel: ObservableObject {
    // MARK: - Live Hardware State
    @Published var state = ToolboxState()
    @Published var capabilities = HardwareCapabilities()
    @Published var battery: BatteryInfo?
    @Published var machine = MachineInfo.read()
    @Published var driverConnected = false
    @Published var driverError: String?
    @Published var lastError: String?
    @Published var lastStatusMessage: String?

    // MARK: - Editable Tuning State (Persisted in UserDefaults)
    @Published var manualCpuPercent: Int = 45
    @Published var manualGpuPercent: Int = 45
    @Published var linkManualFans: Bool = true
    @Published var cpuCurve: [FanCurvePoint] = FanTableData.defaultBalancedCurve
    @Published var gpuCurve: [FanCurvePoint] = FanTableData.defaultBalancedCurve
    @Published var linkCurveToCPU: Bool = true
    @Published var customProfile: CustomPowerProfile = CustomPowerProfile()

    @Published var kbdEffect: KeyboardLightingEffect = .staticColor
    @Published var kbdLevel: Int = 2
    @Published var kbdColor: LEDColor = .cyan

    @Published var showHUD: Bool = true {
        didSet { UserDefaults.standard.set(showHUD, forKey: Keys.showHUD) }
    }
    @Published var persistBatteryWithPulse: Bool = false {
        didSet { UserDefaults.standard.set(persistBatteryWithPulse, forKey: Keys.persistBatteryPulse) }
    }
    @Published var restoreAfterWake: Bool = true {
        didSet { UserDefaults.standard.set(restoreAfterWake, forKey: Keys.restoreAfterWake) }
    }
    @Published var gpuLowByteMode: GpuFanLowByteMode = .auto {
        didSet {
            UserDefaults.standard.set(gpuLowByteMode.rawValue, forKey: Keys.gpuLowByteMode)
            refresh()
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
                objectWillChange.send()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Private Internals
    private var device: MechrevoDevice?
    private var wmiListener: WMIEventListener?
    private var pollTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var lastWMIEventTime: Date = .distantPast
    private var lastWMIEventCode: UInt32 = 0
    private var fanBoostCooldownUntil: Date = .distantPast
    private var perfModeCooldownUntil: Date = .distantPast
    private var kbdBacklightCooldownUntil: Date = .distantPast
    private var lastWidgetSnapshot: WidgetSnapshot?
    private var isBusyBatteryPulse = false

    private enum Keys {
        static let manualCpu           = "manualCpuPercent"
        static let manualGpu           = "manualGpuPercent"
        static let linkManual          = "linkManualFans"
        static let cpuCurve            = "cpuFanCurveJSON"
        static let gpuCurve            = "gpuFanCurveJSON"
        static let linkCurve           = "linkCurveToCPU"
        static let customProfile       = "customPowerProfileJSON"
        static let kbdEffect           = "kbdEffect"
        static let kbdLevel            = "kbdLevel"
        static let kbdColor            = "kbdColorHex"
        static let showHUD             = "showHotkeyHUD"
        static let persistBatteryPulse = "persistBatteryWithPulse"
        static let restoreAfterWake    = "restoreAfterWake"
        static let gpuLowByteMode      = "gpuFanLowByteMode"
        static let savedFnLock         = "savedFnLock"
        static let savedPerfMode       = "savedPerfMode"
        static let savedFanMode        = "savedFanMode"
    }

    init() {
        loadPreferences()
        connectAndStart()
        observeSleepWake()
    }

    deinit {
        pollTimer?.invalidate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Connection & Lifecycle

    func connectAndStart() {
        do {
            let dev = try MechrevoDevice()
            self.device = dev
            self.capabilities = dev.capabilities
            self.driverConnected = true
            self.driverError = nil
            self.lastError = nil

            // Re-apply volatile Fn Lock if user had it enabled previously.
            if UserDefaults.standard.bool(forKey: Keys.savedFnLock) {
                _ = try? dev.setFnLock(true)
            }

            // Subscribe to hardware WMI hotkey notifications (Q-Key, Fn+1, Fn+F6/F7, Camera).
            self.wmiListener = WMIEventListener { [weak self] code in
                Task { @MainActor in
                    self?.handleHardwareWMIEvent(code)
                }
            }
        } catch {
            self.device = nil
            self.driverConnected = false
            self.driverError = error.localizedDescription
        }

        refresh()
        startPolling()
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    private func observeSleepWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Give ACPI EC 1.5 s after resume to finish initializing before restoring state.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.restoreStateAfterWake()
            }
        }
    }

    private func restoreStateAfterWake() {
        guard restoreAfterWake else { refresh(); return }
        if device == nil { connectAndStart() }
        guard let dev = device else { return }

        if UserDefaults.standard.bool(forKey: Keys.savedFnLock) {
            _ = try? dev.setFnLock(true)
        }
        if let modeRaw = UserDefaults.standard.string(forKey: Keys.savedPerfMode),
           let savedMode = PerformanceMode(rawValue: modeRaw) {
            _ = try? dev.setPerformanceMode(savedMode, customProfile: savedMode == .custom ? customProfile : nil)
        }
        if let fanRaw = UserDefaults.standard.string(forKey: Keys.savedFanMode),
           let savedFan = FanControlMode(rawValue: fanRaw) {
            switch savedFan {
            case .auto:   break
            case .boost:  _ = try? dev.setFanBoost(true)
            case .manual: _ = try? dev.setManualFanSpeed(cpuPercent: manualCpuPercent, gpuPercent: linkManualFans ? manualCpuPercent : manualGpuPercent)
            case .curve:  _ = try? dev.setFanCurve(cpuPoints: cpuCurve, gpuPoints: gpuCurve, linkGpuToCpu: linkCurveToCPU)
            }
        }
        refresh()
    }

    // MARK: - Polling & Widget Snapshot

    func refresh() {
        battery = BatteryInfo.read()
        guard let dev = device else {
            publishWidgetSnapshot()
            return
        }
        do {
            let latest = try dev.readState(gpuLowByteMode: gpuLowByteMode)
            self.state = latest
            self.driverConnected = true
            self.driverError = nil
        } catch {
            self.lastError = error.localizedDescription
        }
        publishWidgetSnapshot()
    }

    private func publishWidgetSnapshot() {
        var snap = WidgetSnapshot()
        if driverConnected {
            snap.performanceMode = state.performanceMode.rawValue
            snap.fanMode = state.fanControlMode.rawValue
            snap.fanBoost = state.fanBoost
            snap.chargeLimitPercent = state.chargeLimitPercent
            snap.cpuTempC = state.sensors.cpuTempC
            snap.gpuTempC = state.sensors.gpuTempC
            snap.cpuFanRPM = state.sensors.cpuFanRPM
            snap.gpuFanRPM = state.sensors.gpuFanRPM
            snap.cpuFanDutyPercent = state.sensors.cpuFanDutyPercent
            snap.gpuFanDutyPercent = state.sensors.gpuFanDutyPercent
        }
        // Only reload WidgetKit timelines when meaningful fields changed (ignores timestamp churn).
        var comparableNew = snap; comparableNew.updatedAt = .distantPast
        var comparableOld = lastWidgetSnapshot; comparableOld?.updatedAt = .distantPast
        if comparableOld != comparableNew {
            snap.write()
            lastWidgetSnapshot = snap
            WidgetCenter.shared.reloadTimelines(ofKind: "MechrevoStatus")
        }
    }

    // MARK: - Actions: Performance Mode & Custom Power

    func setPerformanceMode(_ mode: PerformanceMode, showFeedbackHUD: Bool = false) {
        guard let dev = device else { return }
        perfModeCooldownUntil = Date().addingTimeInterval(1.5)
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.setPerformanceMode(mode, customProfile: mode == .custom ? customProfile : nil)
            UserDefaults.standard.set(mode.rawValue, forKey: Keys.savedPerfMode)
            lastError = nil
            refresh()
            if showFeedbackHUD && showHUD {
                HUD.shared.show(.performance(mode))
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyCustomPowerProfile() {
        guard let dev = device else { return }
        let safe = customProfile.validated()
        customProfile = safe
        savePreferences()
        perfModeCooldownUntil = Date().addingTimeInterval(1.5)
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.applyCustomPowerProfile(safe)
            UserDefaults.standard.set(PerformanceMode.custom.rawValue, forKey: Keys.savedPerfMode)
            lastError = nil
            lastStatusMessage = L("Applied PL1 %dW · PL2 %dW · PL4 %dW", safe.pl1Watts, safe.pl2Watts, safe.pl4Watts)
            refresh()
            if showHUD { HUD.shared.show(.performance(.custom)) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Actions: Fan Control

    func setFanMode(_ mode: FanControlMode) {
        switch mode {
        case .auto:   setFanAuto()
        case .boost:  setFanBoost(true)
        case .manual: applyManualFanSpeed()
        case .curve:  applyFanCurve()
        }
    }

    func setFanAuto(showFeedbackHUD: Bool = false) {
        guard let dev = device else { return }
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.setFanAuto()
            UserDefaults.standard.set(FanControlMode.auto.rawValue, forKey: Keys.savedFanMode)
            lastError = nil
            lastStatusMessage = L("Restored automatic EC fan control")
            refresh()
            if showFeedbackHUD && showHUD { HUD.shared.show(.fanMode(.auto)) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setFanBoost(_ on: Bool, showFeedbackHUD: Bool = false) {
        guard let dev = device else { return }
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.setFanBoost(on)
            UserDefaults.standard.set((on ? FanControlMode.boost : FanControlMode.auto).rawValue, forKey: Keys.savedFanMode)
            lastError = nil
            refresh()
            if showFeedbackHUD && showHUD { HUD.shared.show(.fanBoost(on)) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyManualFanSpeed() {
        guard let dev = device else { return }
        let cpu = min(100, max(0, manualCpuPercent))
        let gpu = linkManualFans ? cpu : min(100, max(0, manualGpuPercent))
        manualCpuPercent = cpu
        manualGpuPercent = gpu
        savePreferences()
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.setManualFanSpeed(cpuPercent: cpu, gpuPercent: gpu)
            UserDefaults.standard.set(FanControlMode.manual.rawValue, forKey: Keys.savedFanMode)
            lastError = nil
            lastStatusMessage = L("Manual fan speed applied: CPU %d%% · GPU %d%%", cpu, gpu)
            refresh()
            if showHUD {
                HUD.shared.show(.fanMode(.manual, detail: "CPU \(cpu)% · GPU \(gpu)%"))
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func applyFanCurve() {
        guard let dev = device else { return }
        savePreferences()
        fanBoostCooldownUntil = Date().addingTimeInterval(2.5)
        do {
            try dev.setFanCurve(cpuPoints: cpuCurve, gpuPoints: gpuCurve, linkGpuToCpu: linkCurveToCPU)
            UserDefaults.standard.set(FanControlMode.curve.rawValue, forKey: Keys.savedFanMode)
            lastError = nil
            lastStatusMessage = L("Custom 16-step fan curve written to EC")
            refresh()
            if showHUD { HUD.shared.show(.fanMode(.curve)) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadCurvePreset(_ preset: String) {
        switch preset {
        case "quiet":
            cpuCurve = FanTableData.defaultQuietCurve
            gpuCurve = FanTableData.defaultQuietCurve
        case "aggressive":
            cpuCurve = FanTableData.defaultAggressiveCurve
            gpuCurve = FanTableData.defaultAggressiveCurve
        default:
            cpuCurve = FanTableData.defaultBalancedCurve
            gpuCurve = FanTableData.defaultBalancedCurve
        }
        savePreferences()
    }

    // MARK: - Actions: Battery Charge Limit

    func setBatteryChargeLimit(_ percent: Int) {
        guard let dev = device, !isBusyBatteryPulse else { return }
        let pulse = persistBatteryWithPulse
        if pulse {
            isBusyBatteryPulse = true
            lastStatusMessage = L("Persisting charge limit to EC firmware (2.5 s)…")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try dev.setBatteryChargeLimit(percent, persistWithPulse: true) }
                Task { @MainActor in
                    guard let self else { return }
                    self.isBusyBatteryPulse = false
                    switch result {
                    case .success:
                        self.lastError = nil
                        self.lastStatusMessage = percent >= 100
                            ? L("Battery charge limit disabled (100%)")
                            : L("Battery charge limit set to %d%%", percent)
                    case .failure(let err):
                        self.lastError = err.localizedDescription
                    }
                    self.refresh()
                }
            }
        } else {
            do {
                try dev.setBatteryChargeLimit(percent, persistWithPulse: false)
                lastError = nil
                refresh()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Actions: Quick Switches & Keyboard Lighting

    func setFnLock(_ on: Bool) {
        guard let dev = device else { return }
        do {
            try dev.setFnLock(on)
            UserDefaults.standard.set(on, forKey: Keys.savedFnLock)
            lastError = nil
            refresh()
            if showHUD { HUD.shared.show(.fnLock(on)) }
        } catch { lastError = error.localizedDescription }
    }

    func setWinKeyLock(_ on: Bool) {
        guard let dev = device else { return }
        do {
            try dev.setWinKeyLock(on)
            lastError = nil
            refresh()
        } catch { lastError = error.localizedDescription }
    }

    func setUsbAlwaysOn(_ on: Bool) {
        guard let dev = device else { return }
        do {
            try dev.setUsbAlwaysOn(on)
            lastError = nil
            refresh()
        } catch { lastError = error.localizedDescription }
    }

    func setAcAutoBoot(_ on: Bool) {
        guard let dev = device else { return }
        do {
            try dev.setAcAutoBoot(on)
            lastError = nil
            refresh()
        } catch { lastError = error.localizedDescription }
    }

    func setCameraEnabled(_ on: Bool) {
        guard let dev = device else { return }
        do {
            try dev.setCameraEnabled(on)
            lastError = nil
            refresh()
            if showHUD { HUD.shared.show(.camera(on)) }
        } catch { lastError = error.localizedDescription }
    }

    func applyKeyboardLighting(effect: KeyboardLightingEffect? = nil, level: Int? = nil, color: LEDColor? = nil, showFeedbackHUD: Bool = false) {
        if let effect { kbdEffect = effect }
        if let level { kbdLevel = min(4, max(0, level)) }
        if let color { kbdColor = color }
        savePreferences()

        guard let dev = device else { return }
        kbdBacklightCooldownUntil = Date().addingTimeInterval(0.6)
        do {
            let eff = (kbdLevel == 0) ? .off : (kbdEffect == .off ? .staticColor : kbdEffect)
            try dev.setKeyboardLighting(effect: eff, brightnessLevel: kbdLevel, color: kbdColor)
            lastError = nil
            refresh()
            if showFeedbackHUD && showHUD {
                HUD.shared.show(.keyboardBacklight(level: eff == .off ? 0 : kbdLevel))
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - WMI Hardware Hotkey Dispatch

    private func handleHardwareWMIEvent(_ code: UInt32) {
        let now = Date()
        if code == lastWMIEventCode && now.timeIntervalSince(lastWMIEventTime) < 0.25 {
            return
        }
        lastWMIEventTime = now
        lastWMIEventCode = code

        guard let dev = device else { return }

        if UniwillWMIEvent.fanBoostCodes.contains(code) {
            // Tongfang EC emits 67 (0x43) / 167 (0xA7) echoes whenever 0x0751 bit 6 changes.
            // Swallow echoes during cooldown to guarantee a ping-pong loop can never occur.
            guard now >= fanBoostCooldownUntil else {
                refresh()
                return
            }
            fanBoostCooldownUntil = now.addingTimeInterval(2.5)

            // Read live 0x0751 first: if hardware (Fn+1) or external mrctl ALREADY flipped
            // Fan Boost, only sync UI + HUD without writing back to EC!
            let liveBoost: Bool
            if let r0751 = try? dev.connection.readEC(ECReg.fanBoostClamp) {
                liveBoost = (r0751 & ECMask.fanBoostClamp) != 0
            } else {
                liveBoost = state.fanBoost
            }

            if liveBoost != state.fanBoost {
                refresh()
                if showHUD { HUD.shared.show(.fanBoost(liveBoost)) }
            } else {
                setFanBoost(!liveBoost, showFeedbackHUD: true)
            }
        } else if UniwillWMIEvent.modeSwitchCodes.contains(code) {
            guard now >= perfModeCooldownUntil else {
                refresh()
                return
            }
            perfModeCooldownUntil = now.addingTimeInterval(1.5)

            let oldMode = state.performanceMode
            if let liveState = try? dev.readState(gpuLowByteMode: gpuLowByteMode),
               liveState.performanceMode != oldMode {
                // Firmware already switched performance mode autonomously.
                self.state = liveState
                publishWidgetSnapshot()
                if showHUD { HUD.shared.show(.performance(liveState.performanceMode)) }
            } else {
                setPerformanceMode(oldMode.nextCycle, showFeedbackHUD: true)
            }
        } else if code == UniwillWMIEvent.kbdBrightEcho {
            refresh()
            if showHUD { HUD.shared.show(.keyboardBacklight(level: state.kbdLevel)) }
        } else if code == UniwillWMIEvent.kbdBrightUp {
            guard now >= kbdBacklightCooldownUntil else { return }
            let nextLvl = min(4, kbdLevel + 1)
            applyKeyboardLighting(effect: kbdEffect == .off ? .staticColor : kbdEffect, level: nextLvl, showFeedbackHUD: true)
        } else if code == UniwillWMIEvent.kbdBrightDown {
            guard now >= kbdBacklightCooldownUntil else { return }
            let nextLvl = max(0, kbdLevel - 1)
            applyKeyboardLighting(effect: nextLvl == 0 ? .off : kbdEffect, level: nextLvl, showFeedbackHUD: true)
        } else if code == UniwillWMIEvent.kbdBrightCycle {
            guard now >= kbdBacklightCooldownUntil else { return }
            let nextLvl = (kbdLevel + 1) % 5
            applyKeyboardLighting(effect: nextLvl == 0 ? .off : (kbdEffect == .off ? .staticColor : kbdEffect), level: nextLvl, showFeedbackHUD: true)
        } else if UniwillWMIEvent.kbdBrightDirectRange.contains(code) {
            guard now >= kbdBacklightCooldownUntil else { return }
            let lvl = Int(code - 59)
            applyKeyboardLighting(effect: lvl == 0 ? .off : (kbdEffect == .off ? .staticColor : kbdEffect), level: lvl, showFeedbackHUD: true)
        } else if code == UniwillWMIEvent.cameraShutter {
            refresh()
            if showHUD { HUD.shared.show(.camera(state.cameraEnabled)) }
        }
    }

    // MARK: - Diagnostics Text

    func buildDiagnosticsReport() -> String {
        var lines: [String] = []
        lines.append("Mechrevo Toolbox Diagnostics")
        lines.append("Model: \(machine.model)")
        if let board = machine.board { lines.append("Board: \(board)") }
        if let cpu = machine.cpuBrand { lines.append("CPU: \(cpu)") }
        if let oc = machine.opencoreVersion { lines.append("OpenCore: \(oc)") }
        lines.append("Driver: \(driverConnected ? "Connected" : "Disconnected") (\(capabilities.serviceClass), v\(capabilities.driverVersion))")
        lines.append("Transports: \(capabilities.driverCaps.summary)")
        lines.append(String(format: "Uniwill ProjectID: 0x%02X (%d)", capabilities.projectID, capabilities.projectID))
        lines.append("Universal Fan Ctrl (0x078E bit 6): \(capabilities.supportsUniversalFanCtrl ? "Yes" : "No")")
        lines.append("Keyboard Backend: \(capabilities.keyboardBackend.rawValue)")
        if let resolved = state.sensors.resolvedGpuLowByte {
            lines.append(String(format: "GPU Fan Low Byte: 0x%04X (mode: %@)", resolved, gpuLowByteMode.rawValue))
        }
        if let dev = device {
            lines.append("")
            lines.append("EC Register Snapshot:")
            for item in dev.readDiagnosticSnapshot() {
                let hexVal = item.value.map { String(format: "0x%02X (%3d)", $0, $0) } ?? "ERR"
                let padded = item.name.padding(toLength: 24, withPad: " ", startingAt: 0)
                lines.append(String(format: "  0x%04X  %@  %@", item.addr, padded, hexVal))
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Persistence

    private func loadPreferences() {
        let d = UserDefaults.standard
        if d.object(forKey: Keys.manualCpu) != nil { manualCpuPercent = d.integer(forKey: Keys.manualCpu) }
        if d.object(forKey: Keys.manualGpu) != nil { manualGpuPercent = d.integer(forKey: Keys.manualGpu) }
        if d.object(forKey: Keys.linkManual) != nil { linkManualFans = d.bool(forKey: Keys.linkManual) }
        if d.object(forKey: Keys.linkCurve) != nil { linkCurveToCPU = d.bool(forKey: Keys.linkCurve) }
        if d.object(forKey: Keys.showHUD) != nil { showHUD = d.bool(forKey: Keys.showHUD) }
        if d.object(forKey: Keys.persistBatteryPulse) != nil { persistBatteryWithPulse = d.bool(forKey: Keys.persistBatteryPulse) }
        if d.object(forKey: Keys.restoreAfterWake) != nil { restoreAfterWake = d.bool(forKey: Keys.restoreAfterWake) }

        if let raw = d.string(forKey: Keys.gpuLowByteMode), let mode = GpuFanLowByteMode(rawValue: raw) {
            gpuLowByteMode = mode
        }
        if let raw = d.string(forKey: Keys.kbdEffect), let eff = KeyboardLightingEffect(rawValue: raw) {
            kbdEffect = eff
        }
        if d.object(forKey: Keys.kbdLevel) != nil { kbdLevel = d.integer(forKey: Keys.kbdLevel) }
        if let hex = d.string(forKey: Keys.kbdColor), let c = LEDColor(hex: hex) { kbdColor = c }

        if let data = d.data(forKey: Keys.cpuCurve),
           let decoded = try? JSONDecoder().decode([FanCurvePoint].self, from: data), decoded.count == 8 {
            cpuCurve = decoded
        }
        if let data = d.data(forKey: Keys.gpuCurve),
           let decoded = try? JSONDecoder().decode([FanCurvePoint].self, from: data), decoded.count == 8 {
            gpuCurve = decoded
        }
        if let data = d.data(forKey: Keys.customProfile),
           let decoded = try? JSONDecoder().decode(CustomPowerProfile.self, from: data) {
            customProfile = decoded.validated()
        }
    }

    func savePreferences() {
        let d = UserDefaults.standard
        d.set(manualCpuPercent, forKey: Keys.manualCpu)
        d.set(manualGpuPercent, forKey: Keys.manualGpu)
        d.set(linkManualFans, forKey: Keys.linkManual)
        d.set(linkCurveToCPU, forKey: Keys.linkCurve)
        d.set(kbdEffect.rawValue, forKey: Keys.kbdEffect)
        d.set(kbdLevel, forKey: Keys.kbdLevel)
        d.set(kbdColor.hexString, forKey: Keys.kbdColor)
        if let data = try? JSONEncoder().encode(cpuCurve) { d.set(data, forKey: Keys.cpuCurve) }
        if let data = try? JSONEncoder().encode(gpuCurve) { d.set(data, forKey: Keys.gpuCurve) }
        if let data = try? JSONEncoder().encode(customProfile) { d.set(data, forKey: Keys.customProfile) }
    }
}

import Foundation
import MechrevoKit

// mrctl — command-line controller for Mechrevo / Tongfang laptops on macOS.
// Talks to MechrevoEC.kext via MechrevoKit (requires admin privileges).

func usage() -> Never {
    print("""
    mrctl — Mechrevo Toolbox CLI for macOS (Tongfang / Uniwill EC)

    Usage:
      mrctl status                                  Show full hardware status & live sensors
      mrctl perf <office|balanced|turbo|custom>     Switch performance mode
      mrctl fan auto                                Restore automatic EC fan control
      mrctl fan boost <on|off>                      Toggle maximum Fan Boost (Fn+1)
      mrctl fan manual <cpu%> [gpu%]                Set fixed manual fan speed (0..100, 96°C fail-safe)
      mrctl fan curve <quiet|balanced|aggressive> [--independent]
                                                    Write 16-step RamFan1p5 curve to EC
      mrctl tdp <pl1> <pl2> <pl4> [tcc_target_c]    Apply Custom CPU power limits (W) & Intel TCC (°C)
      mrctl battery <40..100|off> [--pulse]         Set hardware battery charge cap (--pulse persists 2.5s)
      mrctl fnlock <on|off>                         Toggle Fn Lock
      mrctl winkey <on|off>                         Lock/unlock Windows/Command key
      mrctl usb <on|off>                            Toggle Always-on USB charging while off
      mrctl acboot <on|off>                         Toggle automatic power-on on AC attach
      mrctl camera <on|off>                         Enable/cut hardware power to built-in camera
      mrctl kbd off                                 Turn off keyboard backlight
      mrctl kbd level <0..4>                        Set keyboard backlight brightness level
      mrctl kbd color <RRGGBB> [level 1..4]         Set static RGB color (e.g. mrctl kbd color 00D2FF 3)
      mrctl kbd rainbow [level 1..4]                Set RGB rainbow/wave effect
      mrctl sensors [watch [seconds]] [--gpu-low auto|0x046B|0x046D]
                                                    Print or stream live temperatures & fan RPMs
      mrctl keys                                    Watch live Uniwill WMI hotkey events (Ctrl+C to stop)
      mrctl ec-dump                                 Dump safe diagnostic EC registers
      mrctl diag                                    Print complete machine + kext + EC diagnostic report
    """)
    exit(0)
}

func die(_ msg: String) -> Never {
    fputs("error: \(msg)\n", stderr)
    exit(1)
}

func parseOnOff(_ s: String) -> Bool {
    switch s.lowercased() {
    case "on", "1", "true", "yes":   return true
    case "off", "0", "false", "no":  return false
    default: die("expected 'on' or 'off', got '\(s)'")
    }
}

func parseGpuLowMode(_ args: [String]) -> GpuFanLowByteMode {
    if let i = args.firstIndex(of: "--gpu-low"), i + 1 < args.count {
        switch args[i + 1].lowercased() {
        case "0x046b", "046b", "a": return .reg046B
        case "0x046d", "046d", "b": return .reg046D
        default:                    return .auto
        }
    }
    return .auto
}

func formatRPM(_ rpm: Int?, duty: Int?) -> String {
    let base: String
    if let r = rpm {
        base = r == 0 ? "Off" : "\(r) RPM"
    } else {
        base = "—"
    }
    if let d = duty { return "\(base) (\(d)%)" }
    return base
}

func printStatus(_ dev: MechrevoDevice, gpuLow: GpuFanLowByteMode) throws {
    let st = try dev.readState(gpuLowByteMode: gpuLow)
    let bat = BatteryInfo.read()
    let m = MachineInfo.read()

    print("Machine:         \(m.model)" + (m.cpuBrand.map { " (\($0))" } ?? ""))
    print("Driver:          \(dev.capabilities.serviceClass) v\(dev.capabilities.driverVersion) [\(dev.capabilities.driverCaps.summary)]")
    print(String(format: "Project ID:      0x%02X (%d) · Universal Fan Ctrl: %@",
                 dev.capabilities.projectID, dev.capabilities.projectID,
                 dev.capabilities.supportsUniversalFanCtrl ? "Yes" : "No"))
    print("Keyboard:        \(dev.capabilities.keyboardBackend.rawValue)")
    print("")
    print("Performance:     \(st.performanceMode.rawValue)")
    print("Fan Mode:        \(st.fanControlMode.rawValue) (Boost: \(st.fanBoost ? "ON" : "off"), TableLatch: \(st.fanTableLatched ? "ON" : "off"), Isolated: \(st.fanIsolated ? "yes" : "linked"))")
    print("CPU Temp:        \(st.sensors.cpuTempC.map { "\($0) °C" } ?? "—")")
    print("GPU Temp:        \((st.sensors.gpuTempC ?? 0) > 0 ? "\(st.sensors.gpuTempC!) °C" : "Idle / Off (0 °C)")")
    print("CPU Fan:         \(formatRPM(st.sensors.cpuFanRPM, duty: st.sensors.cpuFanDutyPercent))")
    let lowTag = st.sensors.resolvedGpuLowByte.map { String(format: " [low: 0x%04X]", $0) } ?? ""
    print("GPU Fan:         \(formatRPM(st.sensors.gpuFanRPM, duty: st.sensors.gpuFanDutyPercent))\(lowTag)")
    print("AC Adapter:      \(st.sensors.acAdapterPlugged == true ? "Plugged in" : "Battery")")
    print("Charge Limit:    \(st.chargeLimitPercent >= 100 ? "Off (100%)" : "\(st.chargeLimitPercent)%") (Gate: \(st.batteryGateActive ? "active" : "idle"))")
    if let b = bat {
        let pct = b.percent.map { "\($0)%" } ?? "—"
        let hlth = b.healthPercent.map { " · health \($0)%" } ?? ""
        let cyc = b.cycleCount.map { " · \($0) cycles" } ?? ""
        let pwr = b.watts.map { String(format: " · %.1f W", $0) } ?? ""
        print("Battery (OS):    \(pct)\(hlth)\(cyc)\(pwr)")
    }
    print("")
    print("Custom Limits:   PL1=\(st.customPL1)W · PL2=\(st.customPL2)W · PL4=\(st.customPL4)W · TCC=0x\(String(format: "%02X", st.customTCCRaw))")
    print("Fn Lock:         \(st.fnLock ? "on" : "off")")
    print("Win Key Lock:    \(st.winKeyLocked ? "locked" : "unlocked")")
    print("USB Always-On:   \(st.usbAlwaysOn ? "on" : "off")")
    print("AC Auto-Boot:    \(st.acAutoBoot ? "on" : "off")")
    print("Camera Power:    \(st.cameraEnabled ? "on" : "cutoff")")
    print("Kbd Backlight:   level \(st.kbdLevel)/4\(st.kbdRainbow ? " (rainbow)" : "")")
}

// MARK: - Main Entry

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args[0] == "-h" || args[0] == "--help" || args[0] == "help" {
    usage()
}

let cmd = args[0].lowercased()
let gpuLowMode = parseGpuLowMode(args)

do {
    if cmd == "keys" {
        print("Listening for Uniwill WMI hotkey events from local_mechrevo_WMI (Ctrl+C to stop)...")
        fflush(stdout)
        guard let listener = WMIEventListener(handler: { code in
            let name: String
            if UniwillWMIEvent.modeSwitchCodes.contains(code) { name = "Q-Key / Performance Mode" }
            else if code == 168 { name = "Mode State Echo" }
            else if code == 50 { name = "Mode Indicator Echo" }
            else if UniwillWMIEvent.fanBoostCodes.contains(code) { name = "Fn+1 / Fan Boost" }
            else if code == UniwillWMIEvent.kbdBrightUp { name = "Fn+F7 / Backlight Up" }
            else if code == UniwillWMIEvent.kbdBrightDown { name = "Fn+F6 / Backlight Down" }
            else if code == UniwillWMIEvent.kbdBrightCycle { name = "Backlight Cycle" }
            else if code == UniwillWMIEvent.cameraShutter { name = "Camera E-Shutter" }
            else if UniwillWMIEvent.airplaneCodes.contains(code) { name = "Airplane / Wi-Fi Toggle" }
            else { name = "Unknown" }
            print(String(format: "WMI event: %u (0x%04X) — %@", code, code, name))
            fflush(stdout)
        }) else {
            die("local_mechrevo_WMI is not loaded or no Uniwill WMI event GUID was found.")
        }
        withExtendedLifetime(listener) {
            RunLoop.main.run()
        }
        exit(0)
    }

    let dev = try MechrevoDevice()

    switch cmd {
    case "status":
        try printStatus(dev, gpuLow: gpuLowMode)

    case "perf", "mode":
        guard args.count >= 2 else { die("usage: mrctl perf <office|balanced|turbo|custom>") }
        guard let mode = PerformanceMode(rawValue: args[1].lowercased()) else {
            die("unknown mode '\(args[1])' (expected office, balanced, turbo, or custom)")
        }
        try dev.setPerformanceMode(mode, customProfile: mode == .custom ? CustomPowerProfile() : nil)
        print("Performance mode set to: \(mode.rawValue)")

    case "fan":
        guard args.count >= 2 else { die("usage: mrctl fan <auto|boost|manual|curve> ...") }
        switch args[1].lowercased() {
        case "auto":
            try dev.setFanAuto()
            print("Fan control restored to Auto.")
        case "boost":
            guard args.count >= 3 else { die("usage: mrctl fan boost <on|off>") }
            let on = parseOnOff(args[2])
            try dev.setFanBoost(on)
            print("Fan Boost: \(on ? "ON" : "off")")
        case "manual":
            guard args.count >= 3, let cpu = Int(args[2]) else { die("usage: mrctl fan manual <cpu%> [gpu%]") }
            let gpu = (args.count >= 4 ? Int(args[3]) : nil) ?? cpu
            try dev.setManualFanSpeed(cpuPercent: cpu, gpuPercent: gpu)
            print("Manual fan speed applied: CPU=\(min(100, max(0, cpu)))% GPU=\(min(100, max(0, gpu)))% (96°C hardware fail-safe armed)")
        case "curve":
            let preset = args.count >= 3 ? args[2].lowercased() : "balanced"
            let independent = args.contains("--independent")
            let pts: [FanCurvePoint]
            switch preset {
            case "quiet":      pts = FanTableData.defaultQuietCurve
            case "aggressive": pts = FanTableData.defaultAggressiveCurve
            case "balanced":   pts = FanTableData.defaultBalancedCurve
            default: die("unknown curve preset '\(preset)' (expected quiet, balanced, or aggressive)")
            }
            try dev.setFanCurve(cpuPoints: pts, gpuPoints: pts, linkGpuToCpu: !independent)
            print("16-step RamFan1p5 curve '\(preset)' written to EC (GPU fan \(independent ? "independent" : "linked to CPU temp")).")
        default:
            die("unknown fan subcommand '\(args[1])'")
        }

    case "tdp", "power":
        guard args.count >= 4,
              let pl1 = Int(args[1]),
              let pl2 = Int(args[2]),
              let pl4 = Int(args[3]) else {
            die("usage: mrctl tdp <pl1> <pl2> <pl4> [tcc_target_c]")
        }
        let tcc = args.count >= 5 ? Int(args[4]) : nil
        let profile = CustomPowerProfile(
            pl1Watts: pl1,
            pl2Watts: pl2,
            pl4Watts: pl4,
            tccEnabled: tcc != nil,
            tccTargetC: tcc ?? 92
        ).validated()
        try dev.applyCustomPowerProfile(profile)
        print("Custom power profile applied: PL1=\(profile.pl1Watts)W PL2=\(profile.pl2Watts)W PL4=\(profile.pl4Watts)W"
              + (profile.tccEnabled ? " TCC=\(profile.tccTargetC)°C" : " TCC=factory"))

    case "battery", "charge":
        guard args.count >= 2 else { die("usage: mrctl battery <40..100|off> [--pulse]") }
        let pulse = args.contains("--pulse")
        let pct: Int
        if args[1].lowercased() == "off" {
            pct = 100
        } else if let n = Int(args[1]), (40...100).contains(n) {
            pct = n
        } else {
            die("expected percentage 40..100 or 'off'")
        }
        if pulse {
            print("Writing charge limit \(pct)% and pulsing 0x07C3 for 2.5 s to persist into EC...")
            fflush(stdout)
        }
        try dev.setBatteryChargeLimit(pct, persistWithPulse: pulse)
        print("Battery charge limit set to: \(pct >= 100 ? "Off (100%)" : "\(pct)%")")

    case "fnlock":
        guard args.count >= 2 else { die("usage: mrctl fnlock <on|off>") }
        let on = parseOnOff(args[1])
        try dev.setFnLock(on)
        print("Fn Lock: \(on ? "on" : "off")")

    case "winkey":
        guard args.count >= 2 else { die("usage: mrctl winkey <on|off>") }
        let on = parseOnOff(args[1])
        try dev.setWinKeyLock(on)
        print("Win Key Lock: \(on ? "locked" : "unlocked")")

    case "usb":
        guard args.count >= 2 else { die("usage: mrctl usb <on|off>") }
        let on = parseOnOff(args[1])
        try dev.setUsbAlwaysOn(on)
        print("Always-on USB: \(on ? "on" : "off")")

    case "acboot":
        guard args.count >= 2 else { die("usage: mrctl acboot <on|off>") }
        let on = parseOnOff(args[1])
        try dev.setAcAutoBoot(on)
        print("AC Auto-Boot: \(on ? "on" : "off")")

    case "camera":
        guard args.count >= 2 else { die("usage: mrctl camera <on|off>") }
        let on = parseOnOff(args[1])
        try dev.setCameraEnabled(on)
        print("Camera hardware power: \(on ? "enabled" : "cut off")")

    case "kbd":
        guard args.count >= 2 else { die("usage: mrctl kbd <off|level|color|rainbow> ...") }
        switch args[1].lowercased() {
        case "off":
            try dev.setKeyboardLighting(effect: .off, brightnessLevel: 0)
            print("Keyboard backlight turned off.")
        case "level":
            guard args.count >= 3, let lvl = Int(args[2]), (0...4).contains(lvl) else {
                die("usage: mrctl kbd level <0..4>")
            }
            try dev.setKeyboardLighting(effect: lvl == 0 ? .off : .staticColor, brightnessLevel: lvl, color: .white)
            print("Keyboard backlight level set to \(lvl)/4.")
        case "color":
            guard args.count >= 3, let rgb = LEDColor(hex: args[2]) else {
                die("usage: mrctl kbd color <RRGGBB> [level 1..4]")
            }
            let lvl = args.count >= 4 ? (Int(args[3]) ?? 3) : 3
            try dev.setKeyboardLighting(effect: .staticColor, brightnessLevel: lvl, color: rgb)
            print("Keyboard backlight set to \(rgb.hexString) (level \(lvl)/4).")
        case "rainbow":
            let lvl = args.count >= 3 ? (Int(args[2]) ?? 3) : 3
            try dev.setKeyboardLighting(effect: .rainbow, brightnessLevel: lvl)
            print("Keyboard backlight set to rainbow (level \(lvl)/4).")
        default:
            die("unknown kbd subcommand '\(args[1])'")
        }

    case "sensors":
        let watch = args.contains("watch")
        var interval = 1.0
        if let wi = args.firstIndex(of: "watch"), wi + 1 < args.count, let secs = Double(args[wi + 1]), secs > 0.2 {
            interval = secs
        }
        repeat {
            let s = Sensors.read(from: dev.connection, caps: dev.capabilities.driverCaps, gpuLowByteMode: gpuLowMode)
            let cpuT = s.cpuTempC.map { "\($0)°C" } ?? "—"
            let gpuT = (s.gpuTempC ?? 0) > 0 ? "\(s.gpuTempC!)°C" : "Off"
            let f1 = formatRPM(s.cpuFanRPM, duty: s.cpuFanDutyPercent)
            let f2 = formatRPM(s.gpuFanRPM, duty: s.gpuFanDutyPercent)
            print("CPU: \(cpuT)  |  GPU: \(gpuT)  |  Fan1: \(f1)  |  Fan2: \(f2)")
            fflush(stdout)
            if watch { Thread.sleep(forTimeInterval: interval) }
        } while watch

    case "ec-dump":
        for item in dev.readDiagnosticSnapshot() {
            let padded = item.name.padding(toLength: 24, withPad: " ", startingAt: 0)
            let valStr = item.value.map { String(format: "0x%02X (%3d)", $0, $0) } ?? "ERR"
            print(String(format: "0x%04X  %@  %@", item.addr, padded, valStr))
        }

    case "diag":
        try printStatus(dev, gpuLow: gpuLowMode)
        print("\n--- EC Register Snapshot ---")
        for item in dev.readDiagnosticSnapshot() {
            let padded = item.name.padding(toLength: 24, withPad: " ", startingAt: 0)
            let valStr = item.value.map { String(format: "0x%02X (%3d)", $0, $0) } ?? "ERR"
            print(String(format: "0x%04X  %@  %@", item.addr, padded, valStr))
        }

    default:
        die("unknown command '\(cmd)' (run 'mrctl --help')")
    }
} catch {
    die(error.localizedDescription)
}

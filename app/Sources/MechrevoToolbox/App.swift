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

enum MenuBarLayoutStyle: String, CaseIterable, Identifiable {
    case stacked, singleRow
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .stacked:   return "Stacked (2 rows)"
        case .singleRow: return "Single row"
        }
    }
}

@main
struct MechrevoToolboxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ToolboxModel()

    @AppStorage("mbLayout") private var mbLayoutRaw = MenuBarLayoutStyle.stacked.rawValue
    @AppStorage("mbShowModeText") private var mbShowModeText = false
    @AppStorage("mbShowCPU") private var mbShowCPU = true
    @AppStorage("mbShowGPU") private var mbShowGPU = true
    @AppStorage("mbShowFans") private var mbShowFans = true
    @AppStorage("mbFanFormat") private var mbFanFormatRaw = MenuBarFanFormat.compact.rawValue

    private var fanFormat: MenuBarFanFormat {
        MenuBarFanFormat(rawValue: mbFanFormatRaw) ?? .compact
    }

    private var layoutStyle: MenuBarLayoutStyle {
        MenuBarLayoutStyle(rawValue: mbLayoutRaw) ?? .stacked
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

    @ViewBuilder
    private var menuBarLabel: some View {
        let spec = buildMenuBarSpec()
        if let img = MenuBarRenderer.render(spec: spec) {
            Image(nsImage: img)
                .accessibilityLabel("Mechrevo Toolbox, \(model.state.performanceMode.title)")
        } else {
            Image(systemName: model.driverConnected ? model.state.performanceMode.symbol : "laptopcomputer")
                .accessibilityLabel("Mechrevo Toolbox, \(model.state.performanceMode.title)")
        }
    }

    private func buildMenuBarSpec() -> MenuBarSpec {
        guard model.driverConnected else {
            return MenuBarSpec(
                layout: layoutStyle,
                modeSymbol: "laptopcomputer",
                modeText: nil,
                boostActive: false,
                cpuTemp: nil,
                gpuTemp: nil,
                fan1Text: nil,
                fan2Text: nil
            )
        }

        let s = model.state.sensors
        let cpuText = mbShowCPU ? s.cpuTempC.map { "\($0)°" } : nil
        let gpuText = (mbShowGPU && (s.gpuTempC ?? 0) > 0) ? s.gpuTempC.map { "\($0)°" } : nil
        let (f1, f2): (String?, String?) = mbShowFans ? formatFanPair(s) : (nil, nil)

        return MenuBarSpec(
            layout: layoutStyle,
            modeSymbol: model.state.fanBoost ? "wind" : model.state.performanceMode.symbol,
            modeText: mbShowModeText ? shortModeTitle() : nil,
            boostActive: model.state.fanBoost,
            cpuTemp: cpuText,
            gpuTemp: gpuText,
            fan1Text: f1,
            fan2Text: f2
        )
    }

    private func shortModeTitle() -> String {
        if model.state.fanBoost { return L("ModeShort.boost") }
        switch model.state.performanceMode {
        case .office:   return L("ModeShort.office")
        case .balanced: return L("ModeShort.balanced")
        case .turbo:    return L("ModeShort.turbo")
        case .custom:   return L("ModeShort.custom")
        }
    }

    private func formatFanPair(_ s: Sensors) -> (String?, String?) {
        switch fanFormat {
        case .compact:
            let a = s.cpuFanRPM.map { $0 == 0 ? "0" : String(format: "%.1fk", Double($0) / 1000.0) }
            let b = s.gpuFanRPM.map { $0 == 0 ? "0" : String(format: "%.1fk", Double($0) / 1000.0) }
            return (a, b)
        case .rpm:
            let a = s.cpuFanRPM.map { "\($0)" }
            let b = s.gpuFanRPM.map { "\($0)" }
            return (a, b)
        case .duty:
            let a = s.cpuFanDutyPercent.map { "\($0)%" }
            let b = s.gpuFanDutyPercent.map { "\($0)%" }
            return (a, b)
        }
    }
}

private struct MenuBarSpec {
    let layout: MenuBarLayoutStyle
    let modeSymbol: String
    let modeText: String?
    let boostActive: Bool
    let cpuTemp: String?
    let gpuTemp: String?
    let fan1Text: String?
    let fan2Text: String?
}

/// Renders an iStat Menus / Stats-inspired compact template NSImage (`isTemplate = true`) for the
/// macOS menu bar. Adapts natively to light/dark menu bars, wallpapers, and active highlights.
private enum MenuBarRenderer {
    private static let height: CGFloat = 22

    static func render(spec: MenuBarSpec) -> NSImage? {
        switch spec.layout {
        case .stacked:   return renderStacked(spec)
        case .singleRow: return renderSingleRow(spec)
        }
    }

    // MARK: - Compact 2-Row Stacked Style (Default)
    // Layout: [ModeBadge]  C 59°  |  [fan] 2.0k
    //                      G 49°  |        2.1k
    private static func renderStacked(_ spec: MenuBarSpec) -> NSImage? {
        let badgeSize: CGFloat = 16.5
        let modeGlyphCfg = NSImage.SymbolConfiguration(pointSize: 10.0, weight: .semibold)
        let fanIconCfg   = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)

        let modeIcon = (NSImage(systemSymbolName: spec.modeSymbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "gauge", accessibilityDescription: nil))?
            .withSymbolConfiguration(modeGlyphCfg)
        let fanIcon = (NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil))?
            .withSymbolConfiguration(fanIconCfg)

        let modeTextFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        let tagFont      = NSFont.systemFont(ofSize: 8.0, weight: .bold)
        let valFont      = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let singleFont   = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: valFont, .foregroundColor: NSColor.black
        ]
        let singleAttrs: [NSAttributedString.Key: Any] = [
            .font: singleFont, .foregroundColor: NSColor.black
        ]
        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: tagFont, .foregroundColor: NSColor.black.withAlphaComponent(0.62)
        ]
        let modeTextAttrs: [NSAttributedString.Key: Any] = [
            .font: modeTextFont, .foregroundColor: NSColor.black
        ]

        let modeAttr = spec.modeText.map { NSAttributedString(string: $0, attributes: modeTextAttrs) }
        let hasTemp = (spec.cpuTemp != nil || spec.gpuTemp != nil)
        let hasBothTemps = (spec.cpuTemp != nil && spec.gpuTemp != nil)
        let hasFans = (spec.fan1Text != nil || spec.fan2Text != nil)
        let hasBothFans = (spec.fan1Text != nil && spec.fan2Text != nil)

        // Measure temperature block
        let cTag = NSAttributedString(string: "C", attributes: tagAttrs)
        let gTag = NSAttributedString(string: "G", attributes: tagAttrs)
        let tagColW = ceil(max(cTag.size().width, gTag.size().width))

        let cpuValAttr = spec.cpuTemp.map { NSAttributedString(string: $0, attributes: hasBothTemps ? primaryAttrs : singleAttrs) }
        let gpuValAttr = spec.gpuTemp.map { NSAttributedString(string: $0, attributes: hasBothTemps ? primaryAttrs : singleAttrs) }
        let tempValW: CGFloat = {
            if hasBothTemps {
                // Keep a stable minimum width for 2-digit temps ("88°") to eliminate menu bar jitter.
                let minW = ceil(NSAttributedString(string: "88°", attributes: primaryAttrs).size().width)
                return max(minW, ceil(cpuValAttr?.size().width ?? 0), ceil(gpuValAttr?.size().width ?? 0))
            }
            return ceil(max(cpuValAttr?.size().width ?? 0, gpuValAttr?.size().width ?? 0))
        }()
        let tempBlockW: CGFloat = hasTemp ? (hasBothTemps ? (tagColW + 2.5 + tempValW) : tempValW) : 0

        // Measure fan block
        let f1Attr = spec.fan1Text.map { NSAttributedString(string: $0, attributes: hasBothFans ? primaryAttrs : singleAttrs) }
        let f2Attr = spec.fan2Text.map { NSAttributedString(string: $0, attributes: hasBothFans ? primaryAttrs : singleAttrs) }
        let fanIconW = fanIcon?.size.width ?? 0
        let fanValW: CGFloat = {
            if hasBothFans {
                let sample = (spec.fan1Text?.count ?? 0) >= 4 ? "8.8k" : "88%"
                let minW = ceil(NSAttributedString(string: sample, attributes: primaryAttrs).size().width)
                return max(minW, ceil(f1Attr?.size().width ?? 0), ceil(f2Attr?.size().width ?? 0))
            }
            return ceil(max(f1Attr?.size().width ?? 0, f2Attr?.size().width ?? 0))
        }()
        let fanBlockW: CGFloat = hasFans ? (fanIconW + 2.5 + fanValW) : 0

        // Compute total width
        var totalW: CGFloat = 1 + badgeSize
        if let m = modeAttr { totalW += 3.5 + ceil(m.size().width) }
        if hasTemp { totalW += 5.5 + tempBlockW }
        if hasTemp && hasFans { totalW += 6.5 } // subtle hairline separator + breathing room
        else if hasFans { totalW += 5.5 }
        if hasFans { totalW += fanBlockW }
        totalW = max(20, ceil(totalW) + 1.5)

        let image = NSImage(size: NSSize(width: totalW, height: height), flipped: false) { _ in
            var x: CGFloat = 1

            // 1. Refined rounded-square Performance Mode badge
            let badgeRect = NSRect(x: x, y: (height - badgeSize) / 2.0, width: badgeSize, height: badgeSize)
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 4.5, yRadius: 4.5)
            let fitBadgeIcon: (NSImage) -> NSRect = { icon in
                let maxSide: CGFloat = 11.8
                let scale = min(1.0, maxSide / max(icon.size.width, icon.size.height, 1.0))
                let w = icon.size.width * scale
                let h = icon.size.height * scale
                return NSRect(x: badgeRect.midX - w / 2.0, y: badgeRect.midY - h / 2.0, width: w, height: h)
            }
            if spec.boostActive {
                // Solid inverted pill when Max Fan Boost is active
                NSColor.black.withAlphaComponent(0.92).setFill()
                badgePath.fill()
                if let icon = modeIcon {
                    icon.draw(in: fitBadgeIcon(icon), from: .zero, operation: .destinationOut, fraction: 1.0)
                }
            } else {
                NSColor.black.withAlphaComponent(0.11).setFill()
                badgePath.fill()
                NSColor.black.withAlphaComponent(0.55).setStroke()
                badgePath.lineWidth = 1.05
                badgePath.stroke()
                if let icon = modeIcon {
                    icon.draw(in: fitBadgeIcon(icon), from: .zero, operation: .sourceOver, fraction: 1.0)
                }
            }
            x += badgeSize

            if let m = modeAttr {
                x += 3.5
                m.draw(at: NSPoint(x: x, y: (height - m.size().height) / 2.0))
                x += ceil(m.size().width)
            }

            let topY: CGFloat = 10.3
            let botY: CGFloat = 0.5

            // 2. Temperature block (2 stacked rows: C top, G bottom)
            if hasTemp {
                x += 5.5
                if hasBothTemps, let cpu = cpuValAttr, let gpu = gpuValAttr {
                    cTag.draw(at: NSPoint(x: x, y: topY + 0.8))
                    gTag.draw(at: NSPoint(x: x, y: botY + 0.8))
                    let valRight = x + tagColW + 2.5 + tempValW
                    cpu.draw(at: NSPoint(x: valRight - cpu.size().width, y: topY))
                    gpu.draw(at: NSPoint(x: valRight - gpu.size().width, y: botY))
                } else if let solo = cpuValAttr ?? gpuValAttr {
                    solo.draw(at: NSPoint(x: x, y: (height - solo.size().height) / 2.0))
                }
                x += tempBlockW
            }

            // Subtle hairline divider between temperatures and fans
            if hasTemp && hasFans {
                x += 3.0
                NSColor.black.withAlphaComponent(0.28).setFill()
                NSRect(x: x, y: 4.5, width: 0.75, height: 13.0).fill()
                x += 3.5
            } else if hasFans {
                x += 5.5
            }

            // 3. Fan block (centered crisp fan icon + 2 stacked right-aligned fan speeds)
            if hasFans {
                if let icon = fanIcon {
                    let iy = (height - icon.size.height) / 2.0
                    icon.draw(in: NSRect(x: x, y: iy, width: icon.size.width, height: icon.size.height),
                              from: .zero, operation: .sourceOver, fraction: 0.92)
                    x += icon.size.width + 2.5
                }
                if hasBothFans, let f1 = f1Attr, let f2 = f2Attr {
                    let valRight = x + fanValW
                    f1.draw(at: NSPoint(x: valRight - f1.size().width, y: topY))
                    f2.draw(at: NSPoint(x: valRight - f2.size().width, y: botY))
                } else if let solo = f1Attr ?? f2Attr {
                    solo.draw(at: NSPoint(x: x, y: (height - solo.size().height) / 2.0))
                }
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Single-Row Alternative Style
    private static func renderSingleRow(_ spec: MenuBarSpec) -> NSImage? {
        let iconGap: CGFloat = 3
        let itemGap: CGFloat = 7
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let symConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)

        var entries: [(icon: NSImage?, text: NSAttributedString?)] = []
        let modeIcon = (NSImage(systemSymbolName: spec.modeSymbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "gauge", accessibilityDescription: nil))?
            .withSymbolConfiguration(symConfig)
        entries.append((modeIcon, spec.modeText.map { NSAttributedString(string: $0, attributes: attrs) }))

        if let c = spec.cpuTemp, let g = spec.gpuTemp {
            let ic = NSImage(systemSymbolName: "thermometer.medium", accessibilityDescription: nil)?.withSymbolConfiguration(symConfig)
            entries.append((ic, NSAttributedString(string: "\(c)/\(g)", attributes: attrs)))
        } else if let solo = spec.cpuTemp ?? spec.gpuTemp {
            let ic = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)?.withSymbolConfiguration(symConfig)
            entries.append((ic, NSAttributedString(string: solo, attributes: attrs)))
        }

        if let f1 = spec.fan1Text {
            let ic = (NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil))?
                .withSymbolConfiguration(symConfig)
            let txt = spec.fan2Text.map { "\(f1)/\($0)" } ?? f1
            entries.append((ic, NSAttributedString(string: txt, attributes: attrs)))
        }

        let contentW = entries.enumerated().reduce(CGFloat(0)) { acc, pair in
            let (i, e) = pair
            let iw = e.icon?.size.width ?? 0
            let tw = e.text.map { ceil($0.size().width) } ?? 0
            let gap = (e.icon != nil && e.text != nil) ? iconGap : 0
            return acc + (i > 0 ? itemGap : 0) + iw + gap + tw
        }
        let totalW = max(18, ceil(contentW) + 2)

        let image = NSImage(size: NSSize(width: totalW, height: height), flipped: false) { _ in
            var x: CGFloat = 1
            for (i, e) in entries.enumerated() {
                if i > 0 { x += itemGap }
                if let icon = e.icon {
                    let iy = (height - icon.size.height) / 2.0
                    icon.draw(in: NSRect(x: x, y: iy, width: icon.size.width, height: icon.size.height),
                              from: .zero, operation: .sourceOver, fraction: 1.0)
                    x += icon.size.width
                    if e.text != nil { x += iconGap }
                }
                if let t = e.text {
                    t.draw(at: NSPoint(x: x, y: (height - t.size().height) / 2.0))
                    x += ceil(t.size().width)
                }
            }
            return true
        }
        image.isTemplate = true
        return image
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
        return rpm == 0 ? L("FanOff") : rpm.formatted(.number.grouping(.automatic)) + " rpm"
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

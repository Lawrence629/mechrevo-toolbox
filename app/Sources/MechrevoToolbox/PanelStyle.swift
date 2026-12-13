import SwiftUI
import AppKit

/// Menu bar panel visual style inspired by macOS 26 Tahoe Liquid Glass and ThinkBook Toolbox:
/// - Progressive tint over the system panel's own Liquid Glass (solid at top, quintic smoothstep
///   into a translucent veil near the bottom), falling back cleanly to a crisp surface on macOS 13–15
///   or when Reduce Transparency is enabled.
/// - Translucent ink cards (16 pt continuous corners, hairline edge).
/// - Outlined option tiles with selection checkmark badges.
let panelCornerRadius: CGFloat = 24

enum PanelAppearance: String, CaseIterable, Identifiable {
    case auto, dark, light
    var id: String { rawValue }
    static let key = "panelAppearance"

    var title: LocalizedStringKey {
        switch self {
        case .auto:  return "Auto"
        case .dark:  return "Dark"
        case .light: return "Light"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .auto:  return nil
        case .dark:  return .dark
        case .light: return .light
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto:  return nil
        case .dark:  return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

extension View {
    @ViewBuilder
    func panelAppearance(_ a: PanelAppearance) -> some View {
        if let s = a.scheme { environment(\.colorScheme, s) } else { self }
    }
}

struct PanelInk {
    let scheme: ColorScheme
    var color: Color { scheme == .dark ? .white : .black }
    func callAsFunction(_ opacity: Double) -> Color { color.opacity(opacity) }
}

struct PanelGlassBackground: View {
    let cornerRadius: CGFloat
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // Fill the full container rectangle and let macOS's native MenuBarExtra popover
        // mask clip all four corners to the exact system radius (avoids corner mismatch
        // between 24 pt inner shapes and 10–12 pt compatibility popovers on macOS 26).
        ZStack {
            if #available(macOS 26.0, *), !reduceTransparency {
                Rectangle().fill(Self.gradient(scheme))
            } else {
                Rectangle().fill(scheme == .dark ? Color(white: 0.08).opacity(0.97) : Color(white: 0.96).opacity(0.97))
            }
        }
        .ignoresSafeArea()
        .background(WindowAppearance(appearance: appearance.nsAppearance))
    }

    static func gradient(_ scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        let tint: Color = dark ? .black : .white
        let top = dark ? 0.86 : 0.80
        let bottom = dark ? 0.16 : 0.28
        let start = 0.30, end = 0.85, steps = 24
        var stops: [Gradient.Stop] = [.init(color: tint.opacity(top), location: 0)]
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = t * t * t * (t * (t * 6 - 15) + 10)
            stops.append(.init(color: tint.opacity(top + (bottom - top) * e), location: start + (end - start) * t))
        }
        stops.append(.init(color: tint.opacity(bottom), location: 1))
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

private struct WindowAppearance: NSViewRepresentable {
    let appearance: NSAppearance?
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.appearanceToSet = appearance }

    final class Probe: NSView {
        var appearanceToSet: NSAppearance? { didSet { window?.appearance = appearanceToSet } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = appearanceToSet
        }
    }
}

struct PanelCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = PanelInk(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(scheme == .dark ? ink(0.075) : Color.white.opacity(0.55)))
            .overlay(shape.strokeBorder(ink(0.08), lineWidth: 0.5))
    }
}

struct PanelDivider: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(PanelInk(scheme: scheme)(0.08)).frame(height: 0.5)
    }
}

struct PanelRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    let symbol: String
    let color: Color
    var bold = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(bold ? .semibold : .regular)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension PanelRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, symbol: String, color: Color, bold: Bool = true) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, color: color, bold: bold) { EmptyView() }
    }
}

struct OptionButtonStyle: ButtonStyle {
    let selected: Bool
    var accentColor: Color? = nil
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fill: Color = dark
            ? (selected && accentColor != nil
               ? accentColor!.opacity(0.24)
               : ink(selected ? 0.20 : (configuration.isPressed ? 0.14 : hovered ? 0.10 : 0.05)))
            : (selected ? Color.white.opacity(0.95) : ink(configuration.isPressed ? 0.10 : hovered ? 0.07 : 0.04))
        let strokeColor: Color = selected
            ? (accentColor?.opacity(dark ? 0.70 : 0.55) ?? ink(dark ? 0.55 : 0.35))
            : ink(0.12)

        configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .foregroundStyle(ink(selected ? 1 : 0.85))
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(strokeColor, lineWidth: selected ? 1 : 0.5))
            .shadow(color: .black.opacity(!dark && selected ? 0.08 : 0), radius: 3, y: 1)
            .overlay(alignment: .topTrailing) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(selected ? (accentColor ?? ink(0.95)) : ink(0.32))
                    .padding(5)
                    .accessibilityHidden(true)
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

struct PanelCircleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.86))
            .frame(width: 28, height: 28)
            .background(Circle().fill(ink(configuration.isPressed ? 0.20 : hovered ? 0.14 : 0.08)))
            .overlay(Circle().strokeBorder(ink(0.10), lineWidth: 0.5))
            .contentShape(Circle())
            .onHover { hovered = $0 }
    }
}

struct PanelPillButtonStyle: ButtonStyle {
    var active: Bool = false
    var tint: Color = .accentColor
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.caption.weight(.medium))
            .foregroundStyle(active ? .white : ink(0.90))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(active ? tint.opacity(0.85) : ink(configuration.isPressed ? 0.20 : hovered ? 0.15 : 0.09)))
            .overlay(Capsule().strokeBorder(active ? tint : ink(0.12), lineWidth: 0.5))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

struct PanelCapsuleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(ink(0.88))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Capsule().fill(ink(configuration.isPressed ? 0.20 : hovered ? 0.14 : 0.08)))
            .overlay(Capsule().strokeBorder(ink(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

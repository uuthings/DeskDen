import AppKit
import LauncherCore
import SwiftUI

/// The saved artwork selects the color family; the system appearance selects
/// its light or dark default. Legacy theme and opacity settings stay decodable.
struct ThemePalette: Sendable {
    let theme: LauncherTheme
    let opacity: Double
    let light: Bool
    let appearance: LauncherAppearance

    private struct Swatch: Sendable {
        let accent, companion, onAccent, ink, paper, miniPanel, miniCard, onHeatThree: UInt32
    }
    private var swatch: Swatch { Self.swatch(for: appearance) }

    private static func swatch(for appearance: LauncherAppearance) -> Swatch {
        switch appearance {
        case .light, .system: return .init(accent: 0x12627B, companion: 0xB88342, onAccent: 0xFFFFFF, ink: 0x172D38, paper: 0xF8FBFC, miniPanel: 0xACDFEA, miniCard: 0xD9F1F5, onHeatThree: 0x101F24)
        case .mistJade: return .init(accent: 0x386451, companion: 0x84936A, onAccent: 0xFFFFFF, ink: 0x24372F, paper: 0xF8FBF7, miniPanel: 0xC3E2CA, miniCard: 0xE0F0E2, onHeatThree: 0x0E1D17)
        case .peachDune: return .init(accent: 0x97533E, companion: 0xB5846D, onAccent: 0xFFFFFF, ink: 0x3B2A26, paper: 0xFFF9F5, miniPanel: 0xF6CBB4, miniCard: 0xFBE6DB, onHeatThree: 0x29150D)
        case .dark: return .init(accent: 0xF0C580, companion: 0xAE8255, onAccent: 0x332619, ink: 0xF4EBDE, paper: 0x24201D, miniPanel: 0x413221, miniCard: 0x2E261D, onHeatThree: 0x172122)
        case .indigoTide: return .init(accent: 0xA6C8EF, companion: 0x7588B8, onAccent: 0x19273A, ink: 0xEDF2FB, paper: 0x1D2534, miniPanel: 0x273F68, miniCard: 0x1D2C46, onHeatThree: 0x172122)
        case .amethystNight: return .init(accent: 0xD8B5EA, companion: 0x9477AB, onAccent: 0x322238, ink: 0xF2EAF7, paper: 0x29212F, miniPanel: 0x49345D, miniCard: 0x31243F, onHeatThree: 0x172122)
        }
    }

    init(theme: LauncherTheme = .qingbiMist, opacity: Double = 0.70, light: Bool = false, appearance: LauncherAppearance = .system) {
        self.theme = theme
        self.opacity = opacity.isFinite ? min(0.90, max(0.50, opacity)) : 0.70
        self.light = appearance.fixedLight ?? light
        self.appearance = appearance == .system ? (light ? .light : .dark) : appearance
    }

    private func mixedWithPaper(_ hex: UInt32, amount: Double) -> NSColor {
        func channel(_ shift: Int) -> Double {
            let value = Double((hex >> shift) & 255) * amount
            return (value + Double((swatch.paper >> shift) & 255) * (1 - amount)) / 255
        }
        return NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    var nsText: NSColor { color(swatch.ink) }
    var nsSecondary: NSColor { mixedWithPaper(swatch.ink, amount: 0.82) }
    var nsMuted: NSColor { mixedWithPaper(swatch.ink, amount: 0.70) }
    var nsAccent: NSColor { color(swatch.accent) }
    var text: Color { Color(nsColor: nsText) }
    var secondary: Color { Color(nsColor: nsSecondary) }
    var muted: Color { Color(nsColor: nsMuted) }
    var accent: Color { Color(nsColor: nsAccent) }
    var accentText: Color { token(swatch.onAccent) }
    var download: Color { accent }
    var upload: Color { token(swatch.companion) }
    var cool: Color { token(light ? 0x655CA8 : 0xC4BEFF) }
    var success: Color { token(light ? 0x197460 : 0x8BEAD1) }
    var warning: Color { token(light ? 0x9E6113 : 0xFFDA93) }
    var critical: Color { token(light ? 0xBF3B37 : 0xF16C62) }
    var materialOpacity: Double { light ? 0.87 : 0.72 }
    var surface: Color { token(swatch.paper, materialOpacity) }
    var raised: Color { token(swatch.paper, light ? 0.95 : 0.85) }
    var border: Color { token(0xFFFFFF, light ? 0.69 : 0.23) }
    var line: Color { token(swatch.ink, 0.16) }
    var primary: Color { accent }
    var primaryText: Color { accentText }
    var calendarSelection: Color { accent }
    var calendarSelectionText: Color { accentText }
    var calendarToday: Color { accent }
    var overlay: Color { surface }
    var sidebar: Color { surface }
    var chrome: Color { token(swatch.paper, light ? 0.10 : 0.24) }
    var shell: Color { .clear }
    var navSelected: Color { accent.opacity(light ? 0.12 : 0.14) }
    var navBorder: Color { accent.opacity(light ? 0.24 : 0.32) }
    var soft: Color { accent.opacity(0.08) }
    var control: Color { light ? token(swatch.paper, 0.66) : token(swatch.ink, 0.07) }
    var controlBorder: Color { token(swatch.ink, light ? 0.24 : 0.22) }
    var progressTrack: Color { accent.opacity(light ? 0.12 : 0.13) }
    var note: Color { token(swatch.paper, light ? 0.77 : 0.78) }
    var noteBorder: Color { token(0xFFFFFF, light ? 0.62 : 0.14) }
    var shadow: Color { token(0x061014, light ? 0.04 : 0.12) }
    var highlight: Color { token(0xFFFFFF, light ? 0.16 : 0.08) }

    func activityFill(level: Int) -> Color {
        let fractions = [0.0, 0.18, 0.39, 0.70, 1.0]
        return Color(nsColor: mixedWithPaper(swatch.accent, amount: fractions[min(4, max(0, level))]))
    }

    func activityText(level: Int) -> Color {
        switch level {
        case 4...: accentText
        case 3: token(swatch.onHeatThree)
        default: text
        }
    }

    struct MiniColors {
        let panel: Color
        let card: Color
        let accent: Color
    }

    func miniColors(for appearance: LauncherAppearance) -> MiniColors {
        let colors = Self.swatch(for: appearance == .system ? self.appearance : appearance)
        return MiniColors(panel: token(colors.miniPanel), card: token(colors.miniCard), accent: token(colors.accent))
    }

    var surfaceGradient: LinearGradient {
        LinearGradient(stops: [
            .init(color: raised, location: 0),
            .init(color: surface, location: 0.70),
            .init(color: token(swatch.paper, materialOpacity), location: 1)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var navSelectedGradient: LinearGradient {
        LinearGradient(colors: [navSelected, accent.opacity(0.08)], startPoint: .leading, endPoint: .trailing)
    }

    private func token(_ hex: UInt32, _ alpha: Double = 1) -> Color { Color(nsColor: color(hex, alpha)) }
    private func color(_ hex: UInt32, _ alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }
}

private struct WorkbenchAppearanceKey: EnvironmentKey { static let defaultValue: LauncherAppearance = .system }
private struct WorkbenchThemeKey: EnvironmentKey { static let defaultValue: LauncherTheme = .qingbiMist }
private struct WorkbenchOpacityKey: EnvironmentKey { static let defaultValue = 0.70 }
private struct WorkbenchBackgroundMotionKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var workbenchAppearance: LauncherAppearance {
        get { self[WorkbenchAppearanceKey.self] }
        set { self[WorkbenchAppearanceKey.self] = newValue }
    }
    var workbenchTheme: LauncherTheme {
        get { self[WorkbenchThemeKey.self] }
        set { self[WorkbenchThemeKey.self] = newValue }
    }
    var workbenchOpacity: Double {
        get { self[WorkbenchOpacityKey.self] }
        set { self[WorkbenchOpacityKey.self] = newValue }
    }
    var workbenchBackgroundMotion: Bool {
        get { self[WorkbenchBackgroundMotionKey.self] }
        set { self[WorkbenchBackgroundMotionKey.self] = newValue }
    }
    var workbenchPalette: ThemePalette { ThemePalette(theme: workbenchTheme, opacity: workbenchOpacity, light: colorScheme == .light, appearance: workbenchAppearance) }
}

extension View {
    func workbenchThemeEnvironment(theme: LauncherTheme, opacity: Double, backgroundMotion: Bool = true, appearance: LauncherAppearance = .dark) -> some View {
        modifier(WorkbenchThemeEnvironmentModifier(theme: theme, opacity: opacity, backgroundMotion: backgroundMotion, appearance: appearance))
    }
}

private struct WorkbenchThemeEnvironmentModifier: ViewModifier {
    let theme: LauncherTheme
    let opacity: Double
    let backgroundMotion: Bool
    let appearance: LauncherAppearance
    @Environment(\.colorScheme) private var systemScheme
    func body(content: Content) -> some View {
        let light = appearance.fixedLight ?? (systemScheme == .light)
        content.environment(\.workbenchTheme, theme)
            .environment(\.workbenchAppearance, appearance)
            .environment(\.workbenchOpacity, ThemePalette(theme: theme, opacity: opacity).opacity)
            .environment(\.workbenchBackgroundMotion, backgroundMotion)
            // Independent AppKit hosting views do not inherit the presenting
            // SwiftUI tree. Keep the actual palette in sync with the preference.
            .environment(\.colorScheme, light ? .light : .dark)
            .preferredColorScheme(appearance == .system ? nil : light ? .light : .dark)
            .tint(ThemePalette(theme: theme, opacity: opacity, light: light, appearance: appearance).accent)
    }
}

/// A single reusable material for pages, navigation, popovers, and Mini. The
/// visual effect samples the app's own scene; the approved tint supplies the
/// readable 50–90% surface, independently from the foreground content.
struct WorkbenchMaterialSurface: View {
    enum Kind { case card, panel, chrome, sidebar, shell, control, selected, note }
    var kind: Kind = .card
    var radius: CGFloat = 15
    var behindWindow = false
    var tint: Color?
    @Environment(\.workbenchPalette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if kind == .card || kind == .panel || kind == .selected || kind == .note {
                // All surfaces share the scene material and tint. The modal
                // host softens the underlying page separately so translucent
                // panels do not expose competing, readable text.
                WorkbenchBackdropBlur(behindWindow: behindWindow)
                    .opacity(palette.light ? 0.35 : 0.14)
            }
            switch kind {
            case .card, .panel:
                if let tint { shape.fill(tint.opacity(palette.materialOpacity)) }
                else { shape.fill(palette.surfaceGradient) }
            case .chrome: shape.fill(palette.chrome)
            case .sidebar: shape.fill(palette.sidebar)
            case .shell: shape.fill(palette.shell)
            case .control: shape.fill(palette.control)
            case .selected: shape.fill(palette.navSelectedGradient)
            case .note: shape.fill(palette.note)
            }
        }
        .clipShape(shape)
        .overlay {
            if kind == .card || kind == .panel {
                shape.strokeBorder(palette.border, lineWidth: 1)
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.clear, palette.highlight, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(height: 1).padding(.horizontal, radius)
                    }
            } else if kind == .selected {
                shape.strokeBorder(palette.navBorder, lineWidth: 1)
            } else if kind == .note {
                shape.strokeBorder(palette.noteBorder, lineWidth: 1)
            }
        }
        .shadow(color: kind == .card || kind == .panel ? palette.shadow : .clear, radius: kind == .panel ? 16 : 4, x: 0, y: kind == .panel ? 8 : 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WorkbenchBackdropBlur: NSViewRepresentable {
    var behindWindow: Bool
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = WorkbenchPassthroughVisualEffectView()
        view.blendingMode = behindWindow ? .behindWindow : .withinWindow
        view.material = .underWindowBackground
        view.state = .active
        view.isEmphasized = false
        view.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.blendingMode = behindWindow ? .behindWindow : .withinWindow
        view.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
    }
}

private final class WorkbenchPassthroughVisualEffectView:NSVisualEffectView {
    override func hitTest(_ point:NSPoint)->NSView? {nil}
}

/// Compatibility entry for Mini and auxiliary windows; appearance chooses the
/// same artwork as the main window. There is no separate legacy scene effect.
struct WorkbenchSceneBackground: View {
    var theme: LauncherTheme = .qingbiMist
    var motionEnabled = false
    var active = true
    var body: some View { WorkbenchFluidBackground() }
}

@MainActor enum WorkbenchSceneAssets {
    private static var images: [LauncherTheme: NSImage] = [:]
    static func url(for theme: LauncherTheme) -> URL? {
        Bundle.main.url(forResource: theme.backgroundResource, withExtension: "jpg", subdirectory: "Workbench")
            ?? Bundle.main.url(forResource: theme.backgroundResource, withExtension: "jpg")
    }
    static func image(for theme: LauncherTheme) -> NSImage? {
        if let image = images[theme] { return image }
        guard let image = url(for: theme).flatMap(NSImage.init(contentsOf:)) else { return nil }
        images[theme] = image
        return image
    }
}

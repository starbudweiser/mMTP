import AppKit
import SwiftUI

enum AppTheme: String, CaseIterable, Codable, Identifiable {
    case dark = "dark"
    case light = "light"
    case auto = "auto"

    var id: String { rawValue }

    @MainActor func apply() {
        switch self {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .auto: NSApp.appearance = nil
        }
    }
}

enum AppPresence: String, CaseIterable, Codable, Identifiable {
    case dock = "dock"
    case menubar = "menubar"
    case both = "both"

    var id: String { rawValue }
}

/// Palette Flat Mat Design (Sombre #131316 + bleu #0a84ff, Clair sable #ece3d0 + orange sable #e78a4e)
enum Theme {
    private static func dyn(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? light : dark
        }
    }

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    // Surfaces
    static let chatNS = dyn(dark: hex(0x131316), light: hex(0xece3d0))
    static let winNS = dyn(dark: hex(0x1c1c1f), light: hex(0xf7f1e3))
    static let solidNS = dyn(dark: hex(0x232327), light: hex(0xf7f1e3))
    static let solid2NS = dyn(dark: hex(0x2c2c31), light: hex(0xfbf7ec))
    static let sepNS = dyn(dark: hex(0xffffff, alpha: 0.09), light: hex(0x2b2619, alpha: 0.13))
    static let fillNS = dyn(dark: hex(0xffffff, alpha: 0.08), light: hex(0xe1d6bd))
    static let fillHoverNS = dyn(dark: hex(0xffffff, alpha: 0.12), light: hex(0xd6c9ab))
    static let fillSelectedNS = dyn(dark: hex(0xffffff, alpha: 0.15), light: hex(0xdbcdae))

    // Textes
    static let textNS = dyn(dark: hex(0xf5f5f7), light: hex(0x2b2619))
    static let textSecondaryNS = dyn(dark: hex(0xebebf5, alpha: 0.62), light: hex(0x5c533d))
    static let textTertiaryNS = dyn(dark: hex(0xebebf5, alpha: 0.38), light: hex(0x2b2619, alpha: 0.42))

    // Accent : bleu en sombre, orange sable en clair
    static let accentNS = dyn(dark: hex(0x0a84ff), light: hex(0xe78a4e))
    static let onAccentNS = dyn(dark: hex(0xffffff), light: hex(0x1c180e))
    static let accentTextNS = dyn(dark: hex(0x0a84ff), light: hex(0xa8501c))
    static let switchOnNS = dyn(dark: hex(0x30d158), light: hex(0xe78a4e))

    // Couleur de marque (vert Android)
    static let brandNS = dyn(dark: hex(0x3ddc84), light: hex(0x188c4b))

    // Statuts
    static let greenNS = dyn(dark: hex(0x30d158), light: hex(0x188c4b))
    static let greenBgNS = dyn(dark: hex(0x30d158, alpha: 0.16), light: hex(0x188c4b, alpha: 0.14))
    static let orangeNS = dyn(dark: hex(0xff9f0a), light: hex(0x764b06))
    static let orangeBgNS = dyn(dark: hex(0xff9f0a, alpha: 0.16), light: hex(0xb45309, alpha: 0.14))
    static let redNS = dyn(dark: hex(0xff453a), light: hex(0xc92a2a))
    static let redBgNS = dyn(dark: hex(0xff453a, alpha: 0.16), light: hex(0xc92a2a, alpha: 0.13))

    // SwiftUI Colors
    static var chat: Color { Color(nsColor: chatNS) }
    static var win: Color { Color(nsColor: winNS) }
    static var solid: Color { Color(nsColor: solidNS) }
    static var solid2: Color { Color(nsColor: solid2NS) }
    static var sep: Color { Color(nsColor: sepNS) }
    static var fill: Color { Color(nsColor: fillNS) }
    static var fillHover: Color { Color(nsColor: fillHoverNS) }
    static var fillSelected: Color { Color(nsColor: fillSelectedNS) }

    static var text: Color { Color(nsColor: textNS) }
    static var textSecondary: Color { Color(nsColor: textSecondaryNS) }
    static var textTertiary: Color { Color(nsColor: textTertiaryNS) }

    static var accent: Color { Color(nsColor: accentNS) }
    static var onAccent: Color { Color(nsColor: onAccentNS) }
    static var accentText: Color { Color(nsColor: accentTextNS) }
    static var switchOn: Color { Color(nsColor: switchOnNS) }

    static var brand: Color { Color(nsColor: brandNS) }
    static var green: Color { Color(nsColor: greenNS) }
    static var greenBg: Color { Color(nsColor: greenBgNS) }
    static var orange: Color { Color(nsColor: orangeNS) }
    static var orangeBg: Color { Color(nsColor: orangeBgNS) }
    static var red: Color { Color(nsColor: redNS) }
    static var redBg: Color { Color(nsColor: redBgNS) }

    static var appIconImage: NSImage {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }
}

extension View {
    func matSurface(radius: CGFloat = 12, fill: Color = Theme.solid) -> some View {
        self
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.sep, lineWidth: 0.5)
            )
    }
}

struct MatCapsuleButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, danger }
    let kind: Kind
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color = switch kind {
        case .secondary: configuration.isPressed ? Theme.fillSelected : Theme.fill
        case .primary: Theme.accent
        case .danger: Theme.redBg
        }
        let fg: Color = switch kind {
        case .secondary: Theme.text
        case .primary: Theme.onAccent
        case .danger: Theme.red
        }
        configuration.label
            .font(.system(size: height >= 32 ? 12.5 : 12, weight: kind == .primary ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, height >= 32 ? 15 : 12)
            .frame(height: height)
            .background(Capsule().fill(bg))
            .opacity(configuration.isPressed && kind != .secondary ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

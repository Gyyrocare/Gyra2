import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Jetons de couleur repris du prototype : encre sombre, rouge Gyrocare, cyan des données.
enum Theme {
    static let ink = Color(hex: 0x06070B)
    static let ink2 = Color(hex: 0x0B0D13)
    static let ink3 = Color(hex: 0x11141C)
    static let fg = Color(hex: 0xF3F5F9)
    static let fg2 = Color(hex: 0xA7AEBD)
    static let fg3 = Color(hex: 0x7F8799)
    static let red = Color(hex: 0xFF1F4B)
    static let red2 = Color(hex: 0xFF5476)
    static let cyan = Color(hex: 0x3AE8FF)
    static let violet = Color(hex: 0xA06BFF)
    static let ok = Color(hex: 0x36E3A1)
    static let warn = Color(hex: 0xFFB224)
    static let crit = Color(hex: 0xFF3B4E)
    static let line = Color.white.opacity(0.075)
    static let line2 = Color.white.opacity(0.14)
    static let pane2 = Color.white.opacity(0.045)
    static let beBlack = Color(hex: 0x141414)
    static let beYellow = Color(hex: 0xFDDA24)
    static let beRed = Color(hex: 0xEF3340)

    /// Couleur de la marge de sécurité (100 % − PWM).
    static func margin(_ m: Double) -> Color { m > 40 ? ok : m > 20 ? warn : crit }
    static func battery(_ p: Double) -> Color { p > 40 ? ok : p > 20 ? warn : crit }
}

enum Tone {
    case neutral, red, cyan, ok, warn, violet, crit
    var color: Color {
        switch self {
        case .neutral: Theme.fg2
        case .red: Theme.red2
        case .cyan: Theme.cyan
        case .ok: Theme.ok
        case .warn: Theme.warn
        case .violet: Theme.violet
        case .crit: Theme.crit
        }
    }
    var soft: Color { self == .neutral ? Theme.pane2 : color.opacity(0.15) }
}

extension Font {
    /// Chiffres de tableau de bord : SF Pro condensé, chiffres à chasse fixe.
    static func num(_ size: CGFloat, _ weight: Font.Weight = .semibold, width: Font.Width = .condensed) -> Font {
        .system(size: size, weight: weight).width(width).monospacedDigit()
    }
    static func title(_ size: CGFloat = 34) -> Font { .system(size: size, weight: .bold).width(.condensed) }
    static let cap = Font.system(size: 11, weight: .medium, design: .monospaced)
}

/// Drapeau belge (noir, jaune, rouge).
struct FlagBE: View {
    var body: some View {
        HStack(spacing: 0) { Theme.beBlack; Theme.beYellow; Theme.beRed }
            .frame(width: 21, height: 15)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .accessibilityHidden(true)
    }
}

/// Drapeau du pays du bridage : France (bleu, blanc, rouge) ou Belgique (noir, jaune, rouge).
struct CountryFlag: View {
    var country: String
    var body: some View {
        if country == "FR" {
            HStack(spacing: 0) { Color(hex: 0x0055A4); Color.white; Color(hex: 0xEF4135) }
                .frame(width: 21, height: 15)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.12)))
                .accessibilityHidden(true)
        } else {
            FlagBE()
        }
    }
}

/// Marque Gyra : roue (anneau rouge ouvert), moyeu cyan, pilote.
struct BrandMark: View {
    var size: CGFloat = 30
    var body: some View {
        ZStack {
            Circle().stroke(Color(hex: 0x2A2E39), lineWidth: size * 0.104)
            Circle().trim(from: 0, to: 0.72)
                .stroke(Theme.red, style: StrokeStyle(lineWidth: size * 0.104, lineCap: .round))
                .rotationEffect(.degrees(118))
            Circle().fill(Theme.cyan).frame(width: size * 0.27)
            Capsule().fill(Theme.fg).frame(width: size * 0.104, height: size * 0.19).offset(y: -size * 0.40)
        }
        .padding(size * 0.06)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    var size: CGFloat = 27
    var body: some View {
        Text("gyra").font(.system(size: size, weight: .bold).width(.expanded)).tracking(-size * 0.04)
    }
}

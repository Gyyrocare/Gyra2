import SwiftUI

// MARK: - Verre (Liquid Glass sur iOS 26, matériau translucide avant)

struct GlassPane: ViewModifier {
    var radius: CGFloat = 20
    var tint: Color? = nil
    var interactive = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if !interactive || reduceTransparency {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content
                .background {
                    shape.fill(LinearGradient(colors: [Theme.ink3, Theme.ink2], startPoint: .topLeading, endPoint: .bottomTrailing))
                    if let tint { shape.fill(tint.opacity(0.10)) }
                }
                .overlay(shape.strokeBorder((tint ?? .white).opacity(tint == nil ? 0.105 : 0.32)))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(glass, in: .rect(cornerRadius: radius))
        } else {
            content
                .background((tint ?? .clear).opacity(0.12), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line))
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint.opacity(0.22)) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    func pane(_ radius: CGFloat = 20, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassPane(radius: radius, tint: tint, interactive: interactive))
    }
    func cardPadding() -> some View { padding(16) }
}

// MARK: - Petits éléments

struct CapLabel: View {
    let text: String
    var color: Color = Theme.fg3
    init(_ text: String, color: Color = Theme.fg3) { self.text = text; self.color = color }
    var body: some View { Text(text.uppercased()).font(.caption.weight(.semibold)).tracking(0.9).foregroundStyle(color) }
}

struct Pill: View {
    let text: String
    var tone: Tone = .neutral
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 9).frame(minHeight: 26)
        .foregroundStyle(tone == .neutral ? Theme.fg2 : tone.color)
        .background(tone.soft, in: Capsule())
    }
}

struct IconTile: View {
    let icon: String
    var tone: Tone = .neutral
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(tone.color)
            .frame(width: size, height: size)
            .background(tone.soft, in: RoundedRectangle(cornerRadius: size * 0.31, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.cyan).frame(width: 4, height: 16)
            Text(title).font(.headline).foregroundStyle(Theme.fg)
        }
        .padding(.horizontal, 3).padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

struct LargeTitle: View {
    let title: String
    var subtitle: String? = nil
    var color: Color = Theme.fg
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.bold()).fontDesign(.rounded).foregroundStyle(color)
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Theme.fg2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Ligne de liste groupée (icône, titre, sous-titre, valeur, accessoire).
struct ListRow<Accessory: View>: View {
    var icon: String?
    var tone: Tone = .neutral
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            if let icon { IconTile(icon: icon, tone: tone) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Theme.fg)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Theme.fg3) }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.system(size: 14)).foregroundStyle(Theme.fg2) }
            accessory()
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

extension ListRow where Accessory == EmptyView {
    init(icon: String?, tone: Tone = .neutral, title: String, subtitle: String? = nil, value: String? = nil) {
        self.init(icon: icon, tone: tone, title: title, subtitle: subtitle, value: value, accessory: { EmptyView() })
    }
}

/// Liste groupée dans un panneau de verre, avec séparateurs.
struct GroupedList<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content()) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { i, sub in
                    if i > 0 { Divider().overlay(Theme.line).padding(.leading, 58) }
                    sub
                }
            }
        }
        .padding(.vertical, 4)
        .pane()
    }
}

/// Lien de navigation stylé en ligne de liste.
struct NavRow<Destination: View>: View {
    var icon: String
    var tone: Tone = .neutral
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        NavigationLink {
            destination()
        } label: {
            ListRow(icon: icon, tone: tone, title: title, subtitle: subtitle, value: value) {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3)
            }
        }
        .buttonStyle(.plain)
    }
}

struct ToggleRow: View {
    var icon: String
    var tone: Tone = .neutral
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        ListRow(icon: icon, tone: tone, title: title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn).labelsHidden().tint(Theme.ok)
        }
    }
}

struct ScoreRing: View {
    let score: Int
    var size: CGFloat = 44
    var color: Color { score >= 85 ? Theme.ok : score >= 70 ? Theme.cyan : Theme.warn }
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.08), lineWidth: size * 0.09)
            Circle().trim(from: 0, to: Double(score) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)").font(.num(size * 0.34))
        }
        .frame(width: size, height: size)
        .accessibilityLabel(L("k.score") + " \(score)")
    }
}

struct Meter: View {
    let value: Double // 0…1
    var color: Color
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(color).frame(width: max(0, min(1, value)) * g.size.width)
            }
        }
        .frame(height: height)
        .animation(.smooth, value: value)
    }
}

struct Avatar: View {
    let name: String
    var color: Color
    var isMe = false
    var size: CGFloat = 36
    /// Compte de la communauté : sa photo de profil remplace l’initiale.
    var userID: String? = nil
    var avatarVer: Int = 0
    @State private var photo: UIImage?

    var body: some View {
        ZStack {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(Color(hex: 0x07080C))
                .frame(width: size, height: size)
                .background(color, in: Circle())
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
            }
        }
        .overlay { if isMe { Circle().strokeBorder(Theme.red, lineWidth: 2).padding(-4) } }
        .accessibilityLabel(name)
        .task(id: "\(userID ?? "")-\(avatarVer)") {
            guard let userID, avatarVer > 0 else { photo = nil; return }
            photo = AvatarCache.shared.image(id: userID, version: avatarVer)
            if photo == nil { photo = await AvatarCache.shared.load(id: userID, version: avatarVer) }
        }
    }
}

/// Bouton principal (rouge) ou secondaire (verre).
struct GyraButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, light, cyan, emergency }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(kind == .secondary ? Theme.fg : Theme.ink)
            .background {
                switch kind {
                case .primary: shape.fill(LinearGradient(colors: [Theme.cyan, Color(hex: 0x7CCBFF)], startPoint: .leading, endPoint: .trailing))
                case .emergency: shape.fill(Theme.red2)
                case .light: shape.fill(Theme.fg)
                case .cyan: shape.fill(Theme.cyan)
                case .secondary: shape.fill(Theme.pane2).overlay(shape.strokeBorder(Theme.line2))
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.46)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == GyraButtonStyle {
    static var gyraPrimary: GyraButtonStyle { GyraButtonStyle(kind: .primary) }
    static var gyraSecondary: GyraButtonStyle { GyraButtonStyle(kind: .secondary) }
    static var gyraLight: GyraButtonStyle { GyraButtonStyle(kind: .light) }
    static var gyraCyan: GyraButtonStyle { GyraButtonStyle(kind: .cyan) }
}

/// Fond commun à tous les écrans : encre + lueur d’instrument.
struct ScreenBackground: View {
    var glow: Color = Theme.cyan
    var strength: Double = 0.10
    var body: some View {
        ZStack {
            Theme.ink
            RadialGradient(colors: [glow.opacity(strength), .clear], center: .topLeading, startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

/// Mise en page standard d’un écran défilant.
struct ScreenScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content() }
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(ScreenBackground(strength: 0.105))
    }
}

import SwiftUI

/// Compteur principal : arc de vitesse, secteur verrouillé au-dessus de la limite,
/// arc intérieur de marge de sécurité (100 % − PWM).
/// `limit` à 0 : roue non bridée, pas de limite affichée et échelle plus large (0–60 km/h ou plus).
struct SpeedGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var speed: Double
    var gpsSpeed: Double?
    var limit: Double
    var margin: Double
    var isRiding: Bool
    var marginAvailable = true
    var marginEstimated = false
    private var marginText: String {
        guard marginAvailable else { return L("ride.margin") + " —" }
        return L("ride.margin") + (marginEstimated ? " ≈ " : " ") + nf(margin) + " %"
    }

    private var hasLimit: Bool { limit > 0 }
    /// Échelle : 0–30 pour une roue bridée à 25, sinon au-dessus de la limite ou de la vitesse, par dizaines.
    private var scaleMax: Double {
        let base = hasLimit ? limit + 5 : 55
        return max(30, ((max(base, speed + 5)) / 10).rounded(.up) * 10)
    }
    private var majorStep: Int { scaleMax <= 30 ? 5 : 10 }
    private var minorStep: Int { scaleMax <= 30 ? 1 : 2 }
    private let sweep = 0.75                     // 270°
    private let center = CGPoint(x: 160, y: 160)
    private let ringR: CGFloat = 128
    private let marginR: CGFloat = 108

    private var a11yValue: String {
        let sp = "\(nf(speed)) km/h"
        let mg = marginText
        guard hasLimit else { return sp + ", " + mg }
        let lim = "\(L("ride.limit")) \(nf(limit))"
        return sp + ", " + lim + ", " + mg
    }

    private var atLimit: Bool { hasLimit && isRiding && speed >= limit - 0.6 }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Theme.ink3, Theme.ink2, Theme.ink], center: .center, startRadius: 16, endRadius: 132))
                .overlay(Circle().strokeBorder(Theme.line))
                .frame(width: 252, height: 252).position(center)
            ticks
            arc(radius: ringR, from: 0, to: 1).stroke(.white.opacity(0.07), style: .init(lineWidth: 14, lineCap: .round))
            if hasLimit {
                arc(radius: ringR, from: limit / scaleMax, to: 1)
                    .stroke(Theme.red.opacity(0.55), style: .init(lineWidth: 14, dash: [1.6, 2.6]))
            }
            arc(radius: ringR, from: 0, to: min(speed, scaleMax) / scaleMax)
                .stroke(AngularGradient(colors: atLimit ? [Theme.fg, Theme.fg] : [Color(hex: 0x669EFF), Theme.cyan, Theme.cyan], center: .center, startAngle: .degrees(135), endAngle: .degrees(405)), style: .init(lineWidth: 12, lineCap: .round))
                .shadow(color: (atLimit ? Color.white : Theme.cyan).opacity(0.55), radius: atLimit ? 14 : 10)
                .animation(reduceMotion ? nil : .linear(duration: 0.12), value: speed)
            if hasLimit {
                limitNotch
                lockBadge
            }
            arc(radius: marginR, from: 0, to: 1).stroke(.white.opacity(0.06), style: .init(lineWidth: 5, lineCap: .round))
            arc(radius: marginR, from: 0, to: marginAvailable ? max(0, min(100, margin)) / 100 : 0)
                .stroke(Theme.margin(margin), style: .init(lineWidth: 5, lineCap: .round))
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: margin)
            centerReadout
            Pill(text: marginText, tone: !marginAvailable ? .neutral : margin > 40 ? .ok : margin > 20 ? .warn : .crit)
                .position(x: 160, y: 288)
        }
        .frame(width: 320, height: 300)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("ride.gaugeAria"))
        .accessibilityValue(a11yValue)
    }

    private func angle(_ v: Double) -> Angle { .degrees(135 + v / scaleMax * 270) }
    private func point(_ v: Double, _ r: CGFloat) -> CGPoint {
        let a: Double = angle(v).radians
        let dx = CGFloat(Foundation.cos(a)) * r
        let dy = CGFloat(Foundation.sin(a)) * r
        return CGPoint(x: center.x + dx, y: center.y + dy)
    }

    private func arc(radius: CGFloat, from a: Double, to b: Double) -> some Shape {
        Circle()
            .trim(from: max(0, a) * sweep, to: max(max(0, a), b) * sweep)
            .rotation(.degrees(135))
            .size(width: radius * 2, height: radius * 2)
            .offset(x: center.x - radius, y: center.y - radius)
    }

    private var ticks: some View {
        Canvas { ctx, _ in
            for v in stride(from: 0, through: Int(scaleMax), by: minorStep) {
                let major = v % majorStep == 0
                var p = Path()
                p.move(to: point(Double(v), ringR + 12))
                p.addLine(to: point(Double(v), ringR + (major ? 20 : 16)))
                ctx.stroke(p, with: .color(.white.opacity(major ? 0.55 : 0.22)), lineWidth: major ? 2 : 1.2)
                if major {
                    ctx.draw(Text("\(v)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.fg3),
                             at: point(Double(v), ringR + 31))
                }
            }
        }
        .frame(width: 320, height: 300)
        .accessibilityHidden(true)
    }

    private var limitNotch: some View {
        Path { p in
            p.move(to: point(limit, ringR - 12))
            p.addLine(to: point(limit, ringR + 22))
        }
        .stroke(Theme.red, style: .init(lineWidth: 3, lineCap: .round))
    }

    private var lockBadge: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.red2)
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color(hex: 0x1B0A10)))
            .overlay(Circle().strokeBorder(Theme.red, lineWidth: 1.5))
            .position(point((limit + scaleMax) / 2, ringR))
            .opacity(atLimit ? 0.45 : 1)
            .animation(atLimit ? .easeInOut(duration: 0.6).repeatForever() : .default, value: atLimit)
    }

    private var centerReadout: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 11))
                Text("\(L("ride.limit")) \(nf(limit))").font(.cap).tracking(1.1)
            }
            .foregroundStyle(Theme.red2)
            .opacity(hasLimit ? 1 : 0)
            Text(nf(speed))
                .font(.num(116, .medium, width: .compressed))
                .contentTransition(.numericText(value: speed))
                .animation(.snappy, value: Int(speed))
                .foregroundStyle(Theme.fg)
            HStack(spacing: 8) {
                Text("km/h")
                Circle().fill(Theme.fg3).frame(width: 3, height: 3)
                Text("GPS \(gpsSpeed.map { nf($0, 1) } ?? "—")")
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Theme.fg3)
        }
        .position(x: center.x, y: center.y + 4)
    }
}

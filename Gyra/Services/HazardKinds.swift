import CoreLocation
import SwiftUI

/// Types de signalement, comme Waze / Coyote. Mêmes identifiants qu’Android et le serveur
/// (qui efface les contrôles et barrages après 2–3 h, sauf « Toujours là »).
enum HazardKind: String, CaseIterable, Identifiable {
    case police, roadblock, accident, jam, works, obstacle, pothole, reported

    var id: String { rawValue }

    init(kind: String) { self = HazardKind(rawValue: kind) ?? .reported }

    var label: String { L("hzk.\(rawValue)") }

    var icon: String {
        switch self {
        case .police: "light.beacon.max.fill"
        case .roadblock: "xmark.octagon.fill"
        case .accident: "burst.fill"
        case .jam: "car.2.fill"
        case .works: "cone.fill"
        case .obstacle: "exclamationmark.triangle.fill"
        case .pothole: "smallcircle.filled.circle"
        case .reported: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .police: Color(hex: 0x3A7BFF)
        case .roadblock: Theme.crit
        case .accident: Color(hex: 0xFF7A1A)
        case .pothole: Color(hex: 0xC08A5A)
        default: Theme.warn
        }
    }

    /// Distance à partir de laquelle on prévient (mètres).
    var alertMeters: Double {
        switch self {
        case .police, .roadblock: 700
        case .accident, .jam: 400
        case .works, .obstacle: 250
        case .pothole, .reported: 150
        }
    }

    /// Police : un signal sonore même si les annonces vocales sont coupées.
    var alwaysSound: Bool { self == .police || self == .roadblock }

    /// Phrase annoncée à l’approche.
    func spoken(meters: Double) -> String {
        let m = max(50, Int((meters / 50).rounded()) * 50)
        return L("hzs.\(rawValue)", ["d": m])
    }
}

/// Alerte à l’approche d’un signalement (une seule fois par signalement) ; en roulant, seulement devant soi.
@MainActor
final class HazardWatcher {
    private var warned: Set<String> = []
    private var lastCheck = Date.distantPast

    /// Renvoie les signalements à annoncer maintenant.
    func check(_ l: CLLocation, hazards: [String: HazardMsg]) -> [(HazardKind, Double)] {
        guard Date().timeIntervalSince(lastCheck) > 2 else { return [] }
        lastCheck = .now
        var out: [(HazardKind, Double)] = []
        for (id, h) in hazards where !warned.contains(id) {
            let k = HazardKind(kind: h.kind)
            let target = CLLocation(latitude: h.lat, longitude: h.lon)
            let d = l.distance(from: target)
            guard d <= k.alertMeters else { continue }
            if l.speed > 1.7, l.course >= 0, d > 80 {
                let diff = abs((Self.bearing(from: l.coordinate, to: target.coordinate) - l.course + 540).truncatingRemainder(dividingBy: 360) - 180)
                if diff > 70 { continue }
            }
            warned.insert(id)
            out.append((k, d))
        }
        return out
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let la1 = a.latitude * .pi / 180, la2 = b.latitude * .pi / 180
        let dl = (b.longitude - a.longitude) * .pi / 180
        let y = Foundation.sin(dl) * Foundation.cos(la2)
        let x = Foundation.cos(la1) * Foundation.sin(la2) - Foundation.sin(la1) * Foundation.cos(la2) * Foundation.cos(dl)
        let deg = Foundation.atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }
}

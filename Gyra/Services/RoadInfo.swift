import CoreLocation
import SwiftUI

/// Événement officiel (travaux, route fermée, voies réduites…) venant des données ouvertes régionales.
struct RoadEvent: Identifiable, Hashable {
    let id: String
    let kind: String
    let lat: Double
    let lon: Double
    let start: Date?
    let end: Date?

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    var label: String {
        let k = ["closure", "lanes", "lights", "accident", "jam", "obstacle"].contains(kind) ? kind : "works"
        return L("ri.\(k)")
    }

    var icon: String {
        switch kind {
        case "closure": "xmark.octagon.fill"
        case "lanes": "arrow.left.and.right"
        case "lights": "light.beacon.min.fill"
        case "accident": "burst.fill"
        case "jam": "car.2.fill"
        case "obstacle": "exclamationmark.triangle.fill"
        default: "cone.fill"
        }
    }

    var color: Color {
        switch kind {
        case "closure": Theme.crit
        case "lanes", "accident": Color(hex: 0xFF7A1A)
        default: Theme.warn
        }
    }
}

/// Infos routières ouvertes (Flandre : Verkeerscentrum Vlaanderen), préparées par le serveur Gyra
/// (coordonnées converties, un repère par chantier). Rechargées toutes les 5 minutes.
@MainActor
@Observable
final class RoadInfoService {
    private(set) var events: [RoadEvent] = []
    private(set) var source = ""
    @ObservationIgnored private var started = false

    func start() {
        guard !started else { return }
        started = true
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func refresh() async {
        guard let url = URL(string: "https://gyrocare.be/api/gyra/roadinfo"),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let list = o["events"] as? [[String: Any]] else { return }
        let date = { (x: Any?) -> Date? in (x as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
        events = list.compactMap { e in
            guard let id = e["id"] as? String, let la = (e["lat"] as? NSNumber)?.doubleValue, let lo = (e["lon"] as? NSNumber)?.doubleValue else { return nil }
            return RoadEvent(id: id, kind: e["kind"] as? String ?? "works", lat: la, lon: lo, start: date(e["start"]), end: date(e["end"]))
        }
        source = o["source"] as? String ?? ""
    }

    /// Événements autour d’un point (la Flandre en compte plusieurs centaines).
    func near(_ c: CLLocationCoordinate2D?) -> [RoadEvent] {
        guard let c else { return events }
        return events.filter { abs($0.lat - c.latitude) < 0.25 && abs($0.lon - c.longitude) < 0.4 }
    }
}

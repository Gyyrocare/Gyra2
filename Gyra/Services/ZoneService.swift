import CoreLocation
import Foundation

/// Zones piétonnes et zones de rencontre automatiques depuis OpenStreetMap (API Overpass),
/// plus les zones de bridage tracées à la main dans le menu atelier.
@MainActor
final class ZoneService {
    struct Way { let kind: SpeedLimiter.Zone.Kind; let points: [CLLocationCoordinate2D] }

    private var ways: [Way] = []
    private var lastFetch: CLLocation?
    private var fetching = false

    /// Zone dans laquelle se trouve le pilote (à 15 m près d’une rue piétonne).
    func zone(at loc: CLLocation?, config: WorkshopConfig) -> SpeedLimiter.Zone? {
        guard let loc else { return nil }
        let p = loc.coordinate
        for z in config.zones where Self.contains(z.polygon, p) {
            return .init(kind: .workshop, limit: z.limit, name: z.name)
        }
        refreshIfNeeded(around: loc)
        for w in ways where Self.distance(from: p, to: w.points) < 15 {
            return .init(kind: w.kind, limit: w.kind == .pedestrian ? config.pedestrianSpeed : 20, name: nil)
        }
        return nil
    }

    private func refreshIfNeeded(around loc: CLLocation) {
        guard !fetching, lastFetch.map({ $0.distance(from: loc) > 500 }) ?? true else { return }
        fetching = true
        lastFetch = loc
        Task {
            defer { fetching = false }
            ways = (try? await Self.fetch(around: loc.coordinate)) ?? ways
        }
    }

    private static func fetch(around c: CLLocationCoordinate2D) async throws -> [Way] {
        let q = """
        [out:json][timeout:15];
        (way["highway"="pedestrian"](around:900,\(c.latitude),\(c.longitude));
         way["highway"="living_street"](around:900,\(c.latitude),\(c.longitude)););
        out geom;
        """
        var req = URLRequest(url: URL(string: "https://overpass-api.de/api/interpreter")!)
        req.httpMethod = "POST"
        req.httpBody = "data=\(q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")".data(using: .utf8)
        req.setValue("Gyra/3.0 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        struct Resp: Decodable {
            struct El: Decodable {
                struct G: Decodable { let lat: Double; let lon: Double }
                let tags: [String: String]?
                let geometry: [G]?
            }
            let elements: [El]
        }
        let r = try JSONDecoder().decode(Resp.self, from: data)
        return r.elements.compactMap { e in
            guard let g = e.geometry, !g.isEmpty else { return nil }
            let kind: SpeedLimiter.Zone.Kind = e.tags?["highway"] == "living_street" ? .shared : .pedestrian
            return Way(kind: kind, points: g.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
        }
    }

    // MARK: Géométrie

    static func contains(_ poly: [Coordinate], _ p: CLLocationCoordinate2D) -> Bool {
        guard poly.count > 2 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.lat > p.latitude) != (b.lat > p.latitude),
               p.longitude < (b.lon - a.lon) * (p.latitude - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Distance approximative (m) d’un point à une polyligne.
    static func distance(from p: CLLocationCoordinate2D, to line: [CLLocationCoordinate2D]) -> Double {
        let k = 111_320.0, kx = k * cos(p.latitude * .pi / 180)
        func xy(_ c: CLLocationCoordinate2D) -> (Double, Double) { ((c.longitude - p.longitude) * kx, (c.latitude - p.latitude) * k) }
        var best = Double.greatestFiniteMagnitude
        for i in 1..<max(2, line.count) where i < line.count {
            let (ax, ay) = xy(line[i - 1]), (bx, by) = xy(line[i])
            let dx = bx - ax, dy = by - ay, len = dx * dx + dy * dy
            let u = len > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len)) : 0
            let x = ax + u * dx, y = ay + u * dy
            best = min(best, (x * x + y * y).squareRoot())
        }
        if line.count == 1 { let (x, y) = xy(line[0]); best = (x * x + y * y).squareRoot() }
        return best
    }
}

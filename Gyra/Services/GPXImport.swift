import CoreLocation
import Foundation
import UniformTypeIdentifiers

/// Import d’un tracé GPX (export Komoot, Strava, Garmin…) : points de trace (trkpt) ou d’itinéraire (rtept), et nom.
final class GPXImport: NSObject, XMLParserDelegate {
    private(set) var points: [CLLocationCoordinate2D] = []
    private(set) var name: String?
    private var inName = false
    private var text = ""

    /// Tous les fichiers : l’iPhone ne reconnaît pas toujours le type « .gpx » (fichier grisé dans Fichiers) ;
    /// le contenu est vérifié à la lecture.
    static let types: [UTType] = [.item]

    static func parse(_ data: Data) -> (name: String?, points: [CLLocationCoordinate2D])? {
        let g = GPXImport()
        let p = XMLParser(data: data)
        p.delegate = g
        guard p.parse() || g.points.count >= 5 else { return nil }
        return g.points.count >= 5 ? (g.name, g.points) : nil
    }

    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        let el = e.lowercased()
        if el == "trkpt" || el == "rtept", let la = a["lat"].flatMap(Double.init), let lo = a["lon"].flatMap(Double.init) {
            points.append(.init(latitude: la, longitude: lo))
        }
        if el == "name", name == nil { inName = true; text = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) { if inName { text += s } }

    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e.lowercased() == "name", inName {
            inName = false
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { name = String(t.prefix(60)) }
        }
    }

    /// Distance du tracé en km.
    static func km(_ pts: [CLLocationCoordinate2D]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + RangePlanner.dist($1.0, $1.1) }
    }
}

extension CommunityService {
    /// Publie un tracé importé (GPX) comme parcours : renvoie son identifiant, ou un message d’erreur.
    func uploadRoute(name: String, points: [CLLocationCoordinate2D]) async -> (id: String?, error: String?) {
        // Arrondi vers le haut : un tracé de 2 000 à 3 000 points était envoyé en entier et refusé par le serveur.
        let step = max(1, Int((Double(points.count) / 1500).rounded(.up)))
        var simplified = stride(from: 0, to: points.count, by: step).map { points[$0] }
        if let last = points.last { simplified.append(last) }
        let km = GPXImport.km(points)
        guard let account else { return (nil, L("chat.needT")) }
        let r = await account.request("POST", "routes", any: [
            "name": name, "description": L("gpx.desc"), "difficulty": km > 40 ? 3 : km > 20 ? 2 : 1,
            "distanceKm": (km * 10).rounded() / 10, "durationMin": km / 18 * 60, "points": simplified.map { [$0.latitude, $0.longitude] },
        ])
        guard let r else { return (nil, L("up.offline")) }
        if r.1 == 200, let o = try? JSONSerialization.jsonObject(with: r.0) as? [String: Any], let id = o["id"] as? String { return (id, nil) }
        return (nil, ((try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any])?["message"] as? String ?? L("acc.fail"))
    }
}


/// Tracés importés (GPX), gardés sur le téléphone : on peut les reprendre plus tard, même sans compte ni réseau.
struct StoredRoute: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var km: Double
    var date: Date
    var points: [[Double]]
    var coordinates: [CLLocationCoordinate2D] { points.compactMap { $0.count == 2 ? .init(latitude: $0[0], longitude: $0[1]) : nil } }
    var detail: CommunityService.RouteDetail {
        CommunityService.RouteDetail(id: id, userID: "", author: "GPX", name: name, description: "", difficulty: km > 40 ? 3 : km > 20 ? 2 : 1,
                                     distanceKm: km, durationMin: km / 18 * 60, whPerKm: nil, rides: 0, points: points)
    }
}

enum LocalRoutes {
    private static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("imported-routes.json")
    }
    static func all() -> [StoredRoute] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([StoredRoute].self, from: d)) ?? []
    }
    @discardableResult
    static func add(name: String, points: [CLLocationCoordinate2D]) -> StoredRoute {
        let r = StoredRoute(id: "gpx-" + UUID().uuidString.prefix(8).lowercased(), name: name, km: GPXImport.km(points), date: .now,
                            points: points.map { [$0.latitude, $0.longitude] })
        var list = all().filter { $0.name != name || abs($0.km - r.km) > 0.05 }   // même tracé réimporté : on remplace
        list.insert(r, at: 0)
        if let d = try? JSONEncoder().encode(Array(list.prefix(100))) { try? d.write(to: file, options: .atomic) }
        return r
    }
    static func remove(_ id: String) {
        let list = all().filter { $0.id != id }
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: file, options: .atomic) }
    }
}

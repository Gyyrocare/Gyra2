import CoreLocation
import Foundation
import Observation
import UIKit

/// Parcours partagés, petites annonces et endroits utiles (serveur Cloudflare).
/// La lecture est ouverte à tous ; publier, voter ou supprimer demande un compte.
@MainActor
@Observable
final class CommunityService {
    // MARK: Modèles

    struct RouteSummary: Decodable, Identifiable, Hashable {
        var id: String
        var userID: String
        var author: String
        var authorAvatarVer: Int
        var name: String
        var description: String
        var difficulty: Int
        var distanceKm: Double
        var durationMin: Double
        var whPerKm: Double?
        var rides: Int
        var weekRides: Int?
        var created: Double
        /// Distance jusqu’au départ (recherche « près de moi »).
        var startKm: Double?
    }

    struct RouteDetail: Decodable, Identifiable, Hashable {
        var id: String
        var userID: String
        var author: String
        var name: String
        var description: String
        var difficulty: Int
        var distanceKm: Double
        var durationMin: Double
        var whPerKm: Double?
        var rides: Int
        var points: [[Double]]
        var coordinates: [CLLocationCoordinate2D] { points.compactMap { $0.count == 2 ? .init(latitude: $0[0], longitude: $0[1]) : nil } }
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    struct Ad: Decodable, Identifiable, Hashable {
        var id: String
        var userID: String
        var author: String
        var authorAvatarVer: Int
        var kind: String
        var title: String
        var body: String
        var price: Double?
        var photoVer: Int
        var closed: Bool
        var created: Double
        var photoURL: URL? { photoVer > 0 ? URL(string: "https://gyrocare.be/api/gyra/ads/\(id)/photo?v=\(photoVer)") : nil }
    }

    struct Place: Decodable, Identifiable, Hashable {
        var id: String
        var userID: String
        var author: String
        var kind: String
        var name: String
        var note: String
        var lat: Double
        var lon: Double
        var up: Int
        var down: Int
        var myVote: Int?
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    }

    static let placeKinds = ["plug", "charger", "cafecharge", "parking", "cafe", "repair", "spot", "other"]
    static func placeIcon(_ k: String) -> String {
        switch k {
        case "plug": "powerplug.fill"
        case "charger": "bolt.car.fill"
        case "cafecharge": "cup.and.heat.waves.fill"
        case "parking": "parkingsign"
        case "cafe": "cup.and.saucer.fill"
        case "repair": "wrench.and.screwdriver.fill"
        case "spot": "star.fill"
        default: "mappin"
        }
    }

    private(set) var places: [Place] = []
    @ObservationIgnored weak var account: AccountService?

    // MARK: Réseau

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> (Data, Int)? {
        if let account { return await account.request(method, path, any: body) }
        return nil
    }

    private func decode<T: Decodable>(_ r: (Data, Int)?, _ t: T.Type) -> T? {
        guard let (d, s) = r, s == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    private func failure(_ r: (Data, Int)?) -> String {
        struct E: Decodable { var message: String? }
        guard let (d, _) = r else { return L("up.offline") }
        return (try? JSONDecoder().decode(E.self, from: d))?.message ?? L("acc.fail")
    }

    // MARK: Parcours

    func routes(week: Bool) async -> [RouteSummary] {
        struct R: Decodable { var routes: [RouteSummary] }
        return decode(await call("GET", week ? "routes?sort=week" : "routes"), R.self)?.routes ?? []
    }

    /// Recherche dans la base des parcours : nom, tri (récents, populaires, semaine, près de moi), distance.
    func searchRoutes(query: String, sort: String, near: CLLocationCoordinate2D?, minKm: Double, maxKm: Double) async -> [RouteSummary] {
        struct R: Decodable { var routes: [RouteSummary] }
        var items: [String] = []
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { items.append("q=" + (q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
        if sort == "near", let c = near { items.append("lat=\(c.latitude)&lon=\(c.longitude)") } else if sort != "recent" && sort != "near" { items.append("sort=\(sort)") }
        if minKm > 0 { items.append("min=\(Int(minKm))") }
        if maxKm < 10_000 { items.append("max=\(Int(maxKm))") }
        return decode(await call("GET", "routes" + (items.isEmpty ? "" : "?" + items.joined(separator: "&"))), R.self)?.routes ?? []
    }

    func route(_ id: String) async -> RouteDetail? {
        decode(await call("GET", "routes/\(id)"), RouteDetail.self)
    }

    /// Publie un trajet comme parcours (tracé simplifié à ~600 points).
    func share(trip: Trip, name: String, description: String, difficulty: Int) async -> String? {
        let raw = SharedRoutePrivacy.filtered(trip.samples, home: SettingsStore.load().home).compactMap { s -> [Double]? in
            guard let a = s.lat, let o = s.lon else { return nil }
            return [a, o]
        }
        // Confidentialité : les 250 premiers et derniers mètres sont retirés, pour ne pas révéler le domicile.
        let pts = raw
        guard pts.count >= 5 else { return L("rt.noGps") }
        let step = max(1, pts.count / 600)
        let simplified = stride(from: 0, to: pts.count, by: step).map { pts[$0] } + [pts.last!]
        let r = await call("POST", "routes", ["name": name, "description": description, "difficulty": difficulty,
                                              "distanceKm": trip.distanceKm, "durationMin": trip.minutes,
                                              "whPerKm": trip.whPerKm, "points": simplified])
        return r?.1 == 200 ? nil : failure(r)
    }

    /// Retire les `meters` premiers et derniers mètres d’un tracé [[lat, lon]].
    static func trimEnds(_ pts: [[Double]], meters: Double) -> [[Double]] {
        func d(_ a: [Double], _ b: [Double]) -> Double {
            CLLocation(latitude: a[0], longitude: a[1]).distance(from: CLLocation(latitude: b[0], longitude: b[1]))
        }
        guard pts.count > 2 else { return pts }
        var i = 0, acc = 0.0
        while i < pts.count - 1, acc < meters { acc += d(pts[i], pts[i + 1]); i += 1 }
        var j = pts.count - 1; acc = 0
        while j > i, acc < meters { acc += d(pts[j], pts[j - 1]); j -= 1 }
        return j > i ? Array(pts[i...j]) : []
    }

    func deleteRoute(_ id: String) async -> Bool { await call("DELETE", "routes/\(id)")?.1 == 200 }
    func rodeRoute(_ id: String) async { _ = await call("POST", "routes/\(id)/ride") }

    // MARK: Annonces

    func ads(kind: String?) async -> [Ad] {
        struct R: Decodable { var ads: [Ad] }
        return decode(await call("GET", kind.map { "ads?kind=\($0)" } ?? "ads"), R.self)?.ads ?? []
    }

    func postAd(kind: String, title: String, body: String, price: Double?, photo: UIImage?) async -> String? {
        var b: [String: Any] = ["kind": kind, "title": title, "body": body]
        if let price { b["price"] = price }
        if let photo, let jpg = Self.resized(photo, maxSide: 900).jpegData(compressionQuality: 0.7) {
            b["photo"] = jpg.base64EncodedString()
        }
        let r = await call("POST", "ads", b)
        return r?.1 == 200 ? nil : failure(r)
    }

    func closeAd(_ id: String) async -> Bool { await call("POST", "ads/\(id)/close")?.1 == 200 }
    func deleteAd(_ id: String) async -> Bool { await call("DELETE", "ads/\(id)")?.1 == 200 }

    static func resized(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let s = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * s, height: img.size.height * s)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: Endroits

    func loadPlaces() async {
        struct R: Decodable { var places: [Place] }
        if let p = decode(await call("GET", "places"), R.self)?.places { places = p }
    }

    func addPlace(kind: String, name: String, note: String, at c: CLLocationCoordinate2D) async -> String? {
        let r = await call("POST", "places", ["kind": kind, "name": name, "note": note, "lat": c.latitude, "lon": c.longitude])
        if r?.1 == 200 { await loadPlaces(); return nil }
        return failure(r)
    }

    func vote(_ p: Place, up: Bool) async {
        _ = await call("POST", "places/\(p.id)/vote", ["up": up])
        await loadPlaces()
    }

    func deletePlace(_ p: Place) async -> Bool {
        let ok = await call("DELETE", "places/\(p.id)")?.1 == 200
        if ok { places.removeAll { $0.id == p.id } }
        return ok
    }
}

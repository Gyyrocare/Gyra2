import Foundation
import ImageIO
import Observation
import UIKit

/// Clubs régionaux, albums photo des sorties et sauvegarde du compte (serveur gyrocare.be).
@MainActor
@Observable
final class ClubService {
    struct Club: Decodable, Identifiable, Hashable {
        var id: String
        var name: String
        var city: String?
        var description: String?
        var ownerID: String?
        var owner: String?
        var members: Int?
        var mine: Bool?
    }
    struct Member: Decodable, Identifiable, Hashable {
        var id: String; var name: String; var avatarVer: Int; var role: String?; var km: Double; var trips: Int; var totalKm: Double
    }
    struct Detail: Decodable {
        var club: Club; var members: [Member]; var mine: Bool; var channel: String; var monthKm: Double
    }
    struct Photo: Decodable, Identifiable, Hashable {
        var id: String; var ride: String; var rideTitle: String?; var userID: String?; var author: String
        var authorAvatarVer: Int; var lat: Double?; var lon: Double?; var caption: String?; var created: Double
        var url: URL? { URL(string: "https://gyrocare.be/api/gyra/photos/\(id)/img") }
    }
    struct Album: Decodable, Identifiable, Hashable {
        var ride: String; var title: String?; var count: Int; var last: Double; var cover: String?
        var id: String { ride }
    }

    private(set) var clubs: [Club] = []
    private(set) var mapPhotos: [Photo] = []
    @ObservationIgnored weak var account: AccountService?

    var myClubs: [Club] { clubs.filter { $0.mine == true } }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> (Data, Int)? {
        await account?.request(method, path, any: body)
    }
    private func message(_ r: (Data, Int)?) -> String? {
        guard let r else { return L("up.offline") }
        if r.1 == 200 { return nil }
        struct E: Decodable { var message: String? }
        return (try? JSONDecoder().decode(E.self, from: r.0))?.message ?? L("acc.fail")
    }

    // MARK: Clubs

    func refresh() async {
        struct R: Decodable { var clubs: [Club] }
        guard let r = await call("GET", "clubs"), r.1 == 200, let v = try? JSONDecoder().decode(R.self, from: r.0) else { return }
        clubs = v.clubs
    }

    func detail(_ id: String) async -> Detail? {
        guard let r = await call("GET", "clubs/\(id)"), r.1 == 200 else { return nil }
        return try? JSONDecoder().decode(Detail.self, from: r.0)
    }

    func create(name: String, city: String, description: String) async -> String? {
        let m = message(await call("POST", "clubs", ["name": name, "city": city, "description": description]))
        await refresh(); return m
    }
    func join(_ id: String) async -> String? { let m = message(await call("POST", "clubs/\(id)/join")); await refresh(); return m }
    func leave(_ id: String) async -> String? { let m = message(await call("POST", "clubs/\(id)/leave")); await refresh(); return m }
    func delete(_ id: String) async -> String? { let m = message(await call("DELETE", "clubs/\(id)")); await refresh(); return m }

    func name(of clubID: String) -> String {
        clubID == "gyrocare" ? "Gyrocare" : clubs.first { $0.id == clubID }?.name ?? clubID
    }

    // MARK: Classement des clubs

    struct ClubRank: Decodable, Identifiable, Hashable {
        var id: String; var name: String; var city: String?; var members: Int; var active: Int?; var km: Double; var avg: Double
    }

    /// Clubs comparés sur la période : km cumulés, moyenne par membre, membres actifs.
    func ranking(period: String) async -> [ClubRank] {
        struct R: Decodable { var clubs: [ClubRank] }
        guard let url = URL(string: "https://gyrocare.be/api/gyra/clubs/ranking?period=\(period)"),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode(R.self, from: d))?.clubs ?? []
    }

    func detail(_ id: String, period: String) async -> Detail? {
        guard let r = await call("GET", "clubs/\(id)?period=\(period)"), r.1 == 200 else { return nil }
        return try? JSONDecoder().decode(Detail.self, from: r.0)
    }

    // MARK: Photos de sortie

    func photos(ride: String?) async -> [Photo] {
        struct R: Decodable { var photos: [Photo] }
        let path = ride.map { "photos?ride=\($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0)" } ?? "photos"
        guard let account, let url = URL(string: "https://gyrocare.be/api/gyra/" + path) else { return [] }
        _ = account
        guard let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              let v = try? JSONDecoder().decode(R.self, from: d) else { return [] }
        if ride == nil { mapPhotos = v.photos.filter { $0.lat != nil } }
        return v.photos
    }

    func albums() async -> [Album] {
        struct R: Decodable { var albums: [Album] }
        guard let url = URL(string: "https://gyrocare.be/api/gyra/photos/albums"),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode(R.self, from: d))?.albums ?? []
    }

    /// Envoie une photo dans l’album de la sortie. Position : celle de la photo (EXIF), sinon la tienne.
    func upload(_ data: Data, ride: String, rideTitle: String, caption: String, fallback: (Double, Double)?) async -> String? {
        guard let img = UIImage(data: data) else { return L("acc.fail") }
        let coord = Self.exifCoordinate(data) ?? fallback
        var q: CGFloat = 0.8
        var jpeg = CommunityService.resized(img, maxSide: 1600).jpegData(compressionQuality: q) ?? Data()
        while jpeg.count > 290_000, q > 0.3 { q -= 0.1; jpeg = CommunityService.resized(img, maxSide: 1280).jpegData(compressionQuality: q) ?? jpeg }
        var body: [String: Any] = ["ride": ride, "rideTitle": rideTitle, "caption": caption, "photo": jpeg.base64EncodedString()]
        if let coord { body["lat"] = coord.0; body["lon"] = coord.1 }
        return message(await call("POST", "photos", body))
    }

    func deletePhoto(_ p: Photo) async -> Bool { await call("DELETE", "photos/\(p.id)")?.1 == 200 }

    static func exifCoordinate(_ data: Data) -> (Double, Double)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              var lat = gps[kCGImagePropertyGPSLatitude] as? Double, var lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
        if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
        return (lat, lon)
    }
}

// MARK: - Sauvegarde du compte

/// Format commun iPhone / Android (JSON compressé en « deflate ») :
/// {v:1, device, trips:[{start,end,wheel,km,avg,max,wh,score,tags,pts:[[t,speed,pwm,lat,lon]]}], wheels:[{name,model,capacityWh}],
///  settings:{contacts:[{name,phone,ntfy}], channel, rider}}   — dates en millisecondes depuis 1970.
@MainActor
enum BackupCodec {
    static func encode(trips: [Trip], wheels: [KnownWheel], contacts: [EmergencyContact], channel: String, rider: String) -> Data? {
        // Les points sont allégés (300 par trajet au plus) pour tenir dans la sauvegarde.
        let t: [[String: Any]] = trips.map { trip in
            let s = trip.samples
            let step = max(1, s.count / 300)
            let pts: [[Any]] = stride(from: 0, to: s.count, by: step).map { i in
                let x = s[i]
                return [round1(x.t), round1(x.speed), round1(x.pwm), x.lat.map { round6($0) } ?? NSNull(), x.lon.map { round6($0) } ?? NSNull()]
            }
            return ["start": Int(trip.start.timeIntervalSince1970 * 1000), "end": Int(trip.end.timeIntervalSince1970 * 1000),
                    "wheel": trip.wheelName, "km": trip.distanceKm, "avg": trip.avgSpeed, "max": trip.maxSpeed, "wh": trip.whPerKm,
                    "score": trip.score, "tags": trip.tags, "pts": pts]
        }
        let w: [[String: Any]] = wheels.map { ["name": $0.name, "model": $0.model, "capacityWh": $0.capacityWh] }
        let c: [[String: Any]] = contacts.map { ["name": $0.name, "phone": $0.phone, "ntfy": $0.ntfyTopic ?? ""] }
        let root: [String: Any] = ["v": 1, "device": "iPhone", "trips": t, "wheels": w,
                                   "settings": ["contacts": c, "channel": channel, "rider": rider]]
        guard let json = try? JSONSerialization.data(withJSONObject: root) else { return nil }
        return try? (json as NSData).compressed(using: .zlib) as Data
    }

    static func decode(_ data: Data) -> [String: Any]? {
        guard let raw = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        return (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func round6(_ v: Double) -> Double { (v * 1_000_000).rounded() / 1_000_000 }
}

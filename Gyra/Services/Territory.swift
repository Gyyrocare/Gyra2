import CoreLocation
import Foundation
import Observation
import SwiftUI

/// Territoire des clubs : hexagones (~500 m) gagnés en roulant. Le club qui a fait le plus de km dans un hexagone
/// sur les 30 derniers jours le possède. Mêmes données et mêmes couleurs que sur Android.
@MainActor @Observable
final class TerritoryService {
    struct Cell: Decodable, Identifiable {
        let q: Int, r: Int
        let club: String, clubName: String
        let km: Double
        let contested: Bool
        let rival: String?
        let outline: [[Double]]
        var id: String { "\(q),\(r)" }
        var coords: [CLLocationCoordinate2D] { outline.map { .init(latitude: $0[0], longitude: $0[1]) } }
        var center: CLLocationCoordinate2D {
            let c = coords
            return .init(latitude: c.map(\.latitude).reduce(0, +) / Double(max(1, c.count)),
                         longitude: c.map(\.longitude).reduce(0, +) / Double(max(1, c.count)))
        }
    }
    struct Rank: Decodable, Identifiable { let id: String; let name: String; let cells: Int; let km: Double }

    private(set) var cells: [Cell] = []
    private(set) var ranking: [Rank] = []
    private var loadedAt: (Date, CLLocationCoordinate2D)?

    /// Couleur stable d’un club (même calcul que sur Android).
    static func color(_ club: String) -> Color {
        let palette: [UInt32] = [0x7C5CFF, 0x2F9BFF, 0x00B894, 0xE84393, 0xFF7A45, 0x0FB9B1, 0xF5B700, 0xD63031]
        var h: Int32 = 0
        for u in club.utf16 { h = h &* 31 &+ Int32(u) }   // = String.hashCode() en Kotlin
        let i = Int((h % Int32(palette.count) + Int32(palette.count)) % Int32(palette.count))
        return Color(hex: palette[i])
    }

    func load(near c: CLLocationCoordinate2D, account: AccountService, force: Bool = false) async {
        if !force, let (t, p) = loadedAt, Date().timeIntervalSince(t) < 120,
           CLLocation(latitude: p.latitude, longitude: p.longitude).distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) < 8000 { return }
        struct R: Decodable { let cells: [Cell] }
        guard let r = await account.request("GET", "territory?lat=\(c.latitude)&lon=\(c.longitude)"), r.1 == 200,
              let d = try? JSONDecoder().decode(R.self, from: r.0) else { return }
        cells = d.cells
        loadedAt = (Date(), c)
    }

    func loadRanking(account: AccountService) async {
        struct R: Decodable { let clubs: [Rank] }
        guard let r = await account.request("GET", "territory/ranking"), r.1 == 200,
              let d = try? JSONDecoder().decode(R.self, from: r.0) else { return }
        ranking = d.clubs
    }

    /// Après un trajet : envoie le tracé (simplifié) pour créditer le club du membre.
    func claim(trip: Trip, account: AccountService) async {
        guard account.isSignedIn else { return }
        let pts = trip.samples.compactMap { s -> [Double]? in
            guard let a = s.lat, let o = s.lon else { return nil }
            return [(a * 1e5).rounded() / 1e5, (o * 1e5).rounded() / 1e5]
        }
        guard pts.count > 2 else { return }
        let step = max(1, Int((Double(pts.count) / 2500).rounded(.up)))
        let simplified = stride(from: 0, to: pts.count, by: step).map { pts[$0] } + [pts.last!]
        _ = await account.request("POST", "territory", any: ["points": simplified])
        loadedAt = nil
    }
}

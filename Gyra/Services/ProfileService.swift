import Foundation
import Observation

/// Profils publics des membres (roues, km total et par roue, trophées) et duels entre membres.
@MainActor
@Observable
final class ProfileService {
    struct WheelKm: Codable, Hashable { var model: String; var brand: String; var km: Double }

    struct Profile: Decodable {
        var id: String
        var username: String
        var display: String
        var avatarVer: Int
        var since: Double?
        var monthKm: Double
        var totalKm: Double
        var wheels: [WheelKm]
        var trophies: [String]
    }

    struct Duel: Decodable, Identifiable, Hashable {
        struct Side: Decodable, Hashable { var id: String; var name: String; var avatarVer: Int; var km: Double }
        var id: String
        var status: String          // pending, active, declined, done
        var days: Int
        var starts: Double?
        var ends: Double?
        var a: Side
        var b: Side
        var mine: String            // "a" ou "b"
        var me: Side { mine == "a" ? a : b }
        var other: Side { mine == "a" ? b : a }
        var endDate: Date? { ends.map { Date(timeIntervalSince1970: $0) } }
        var iWin: Bool { me.km > other.km }
    }

    private(set) var duels: [Duel] = []
    @ObservationIgnored weak var account: AccountService?

    func profile(_ id: String) async -> Profile? {
        guard let r = await account?.request("GET", "users/\(id)"), r.1 == 200 else { return nil }
        return try? JSONDecoder().decode(Profile.self, from: r.0)
    }

    /// Envoie ton profil : km total, km par roue, trophées gagnés.
    func upload(totalKm: Double, wheels: [WheelKm], trophies: [String]) async {
        guard account?.isSignedIn == true else { return }
        let w = wheels.map { ["model": $0.model, "brand": $0.brand, "km": ($0.km * 10).rounded() / 10] as [String: Any] }
        _ = await account?.request("POST", "me/profile", any: ["totalKm": (totalKm * 10).rounded() / 10, "wheels": w, "trophies": trophies])
    }

    func refreshDuels() async {
        guard account?.isSignedIn == true, let r = await account?.request("GET", "me/duels"), r.1 == 200,
              let list = try? JSONDecoder().decode([Duel].self, from: r.0) else { return }
        duels = list
    }

    /// Renvoie un message d’erreur, ou nil si c’est bon.
    func challenge(_ userID: String, days: Int) async -> String? {
        guard let r = await account?.request("POST", "me/duels", any: ["opponent": userID, "days": days]) else { return L("up.offline") }
        if r.1 == 200 { await refreshDuels(); return nil }
        struct E: Decodable { var message: String? }
        return (try? JSONDecoder().decode(E.self, from: r.0))?.message ?? L("acc.fail")
    }

    func act(_ d: Duel, _ action: String) async {
        _ = await account?.request("POST", "me/duels/\(d.id)/\(action)")
        await refreshDuels()
    }
}

/// Trophée du mois : un défi différent chaque mois, à gagner avant la fin du mois. Une fois gagné, il reste.
@MainActor
enum SeasonTrophy {
    struct Season: Identifiable, Hashable {
        var year: Int; var month: Int
        var key: String       // 1 à 12 : le défi du mois
        var have: Double; var need: Double; var unit: String
        var id: String { "m\(year)_\(month)" }
        var done: Bool { have >= need }
        var progress: Double { need > 0 ? min(1, have / need) : 0 }
    }

    static func season(_ trips: [Trip], year: Int, month: Int) -> Season {
        let cal = Calendar.current
        let m = trips.filter { cal.component(.year, from: $0.start) == year && cal.component(.month, from: $0.start) == month }
        let km = m.reduce(0) { $0 + $1.distanceKm }
        let hours = m.map { cal.component(.hour, from: $0.start) }
        let days = Set(m.map { cal.startOfDay(for: $0.start) }).sorted()
        var best = 0, run = 0; var prev: Date?
        for d in days {
            if let p = prev, cal.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            best = max(best, run); prev = d
        }
        let weekendDays = Double(days.filter { [1, 7].contains(cal.component(.weekday, from: $0)) }.count)
        let (have, need, unit): (Double, Double, String) = {
            switch month {
            case 1: return (Double(m.count), 15, "")
            case 2: return (m.map(\.distanceKm).max() ?? 0, 40, "km")
            case 3: return (Double(best), 10, L("club.days"))
            case 4: return (Double(TrophyCatalog.geo(m).zones), 10, "")
            case 5: return (Double(hours.filter { $0 < 8 }.count), 8, "")
            case 6: return (km, 400, "km")
            case 7: return (Double(hours.filter { $0 >= 21 }.count), 8, "")
            case 8: return (Double(m.filter { $0.distanceKm >= 20 }.count), 5, "")
            case 9: return (Double(m.filter { $0.score >= 90 }.count), 10, "")
            case 10: return (Double(m.filter { $0.whPerKm > 0 && $0.whPerKm < 18.5 }.count), 10, "")
            case 11: return (weekendDays, 8, L("club.days"))
            default: return (km, 300, "km")
            }
        }()
        return Season(year: year, month: month, key: "\(month)", have: have, need: need, unit: unit)
    }

    static func current(_ trips: [Trip]) -> Season {
        let c = Calendar.current.dateComponents([.year, .month], from: .now)
        return season(trips, year: c.year ?? 2026, month: c.month ?? 1)
    }

    /// Tous les trophées du mois déjà gagnés (calculés à partir des trajets).
    static func earned(_ trips: [Trip]) -> [Season] {
        let cal = Calendar.current
        let months = Set(trips.map { cal.component(.year, from: $0.start) * 100 + cal.component(.month, from: $0.start) })
        return months.sorted().map { season(trips, year: $0 / 100, month: $0 % 100) }.filter(\.done)
    }
}

import SwiftUI

/// Un trophée : tout est calculé à partir de tes vrais trajets, signalements et entretiens.
struct Trophy: Identifiable, Hashable {
    enum Category: String, CaseIterable {
        case distance, regular, time, weather, skill, eco, safety, garage, club
        var icon: String {
            switch self {
            case .distance: "road.lanes"
            case .regular: "flame.fill"
            case .time: "clock.fill"
            case .weather: "cloud.sun.fill"
            case .skill: "star.fill"
            case .eco: "leaf.fill"
            case .safety: "shield.fill"
            case .garage: "wrench.fill"
            case .club: "person.3.fill"
            }
        }
    }

    let id: String
    let category: Category
    let icon: String
    let color: Color
    /// Où tu en es, et ce qu’il faut atteindre (1 / 1 pour les trophées « oui ou non »).
    let have: Double
    let need: Double
    var unit: String = ""

    var unlocked: Bool { have >= need }
    var progress: Double { need > 0 ? min(1, have / need) : 0 }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum TrophyCatalog {
    @MainActor static func build(trips: [Trip], hazards: [HazardReport], maintenance: [MaintenanceRecord],
                      incidents: Int, hasContact: Bool) -> [Trophy] {
        let cal = Calendar.current
        let total = trips.reduce(0) { $0 + $1.distanceKm }
        let hours = trips.map { cal.component(.hour, from: $0.start) }
        let streak = Double(TrophiesSection.longestStreak(trips.map(\.start)))
        let longest = trips.map(\.distanceKm).max() ?? 0
        let count = Double(trips.count)
        let tagged: (String) -> Double = { tag in trips.contains { $0.tags.contains(tag) } ? 1 : 0 }
        let yes: (Bool) -> Double = { $0 ? 1 : 0 }
        let geo = Self.geo(trips)

        // Régularité
        let days = Set(trips.map { cal.startOfDay(for: $0.start) })
        let weekend = days.contains { d in
            cal.component(.weekday, from: d) == 7 && days.contains(cal.date(byAdding: .day, value: 1, to: d) ?? d)
        }
        var perWeek: [String: Set<Int>] = [:]
        for d in days {
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear, .weekday], from: d)
            perWeek["\(c.yearForWeekOfYear ?? 0)-\(c.weekOfYear ?? 0)", default: []].insert(c.weekday ?? 0)
        }
        let fullWeek = Double(perWeek.values.map(\.count).max() ?? 0)

        // Moments
        let commutes = Double(trips.filter {
            let h = cal.component(.hour, from: $0.start), wd = cal.component(.weekday, from: $0.start)
            return (7...9).contains(h) && (2...6).contains(wd)
        }.count)
        let distinctHours = Double(Set(hours).count)

        // Saisons et dates
        let months = Set(trips.map { cal.component(.month, from: $0.start) })
        let seasons = Double([[3, 4, 5], [6, 7, 8], [9, 10, 11], [12, 1, 2]].filter { !months.isDisjoint(with: $0) }.count)
        let onDay: (Int, Int) -> Bool = { m, d in trips.contains { cal.component(.month, from: $0.start) == m && cal.component(.day, from: $0.start) == d } }

        // Maîtrise et économie
        let good = Double(trips.filter { $0.score >= 90 }.count)
        let legal = Double(trips.filter { $0.maxSpeed <= 25.5 }.count)
        let cruise = trips.contains { $0.distanceKm >= 10 && $0.avgSpeed >= 18 }
        let frugal = Double(trips.filter { $0.whPerKm > 0 && $0.whPerKm < 18.5 }.count)
        let done = Double(maintenance.filter { $0.doneDate != nil }.count)

        let ice = Color(hex: 0x7AA2FF), gold = Theme.warn
        var t: [Trophy] = []
        t += [
            // Distance
            Trophy(id: "first", category: .distance, icon: "flag.checkered", color: Theme.cyan, have: min(total, 1), need: 1, unit: "km"),
            Trophy(id: "k50", category: .distance, icon: "road.lanes", color: Theme.cyan, have: total, need: 50, unit: "km"),
            Trophy(id: "k100", category: .distance, icon: "road.lanes", color: Theme.cyan, have: total, need: 100, unit: "km"),
            Trophy(id: "k250", category: .distance, icon: "road.lanes", color: Theme.cyan, have: total, need: 250, unit: "km"),
            Trophy(id: "k500", category: .distance, icon: "road.lanes", color: Theme.cyan, have: total, need: 500, unit: "km"),
            Trophy(id: "k1000", category: .distance, icon: "road.lanes", color: Theme.cyan, have: total, need: 1000, unit: "km"),
            Trophy(id: "k2500", category: .distance, icon: "road.lanes", color: Theme.violet, have: total, need: 2500, unit: "km"),
            Trophy(id: "k5000", category: .distance, icon: "road.lanes", color: Theme.violet, have: total, need: 5000, unit: "km"),
            Trophy(id: "k10000", category: .distance, icon: "globe.europe.africa.fill", color: gold, have: total, need: 10000, unit: "km"),
            Trophy(id: "marathon", category: .distance, icon: "trophy.fill", color: gold, have: longest, need: 50, unit: "km"),
            Trophy(id: "long100", category: .distance, icon: "medal.fill", color: gold, have: longest, need: 100, unit: "km"),
        ]
        t += [
            // Régularité
            Trophy(id: "s3", category: .regular, icon: "flame", color: Theme.red2, have: streak, need: 3, unit: L("club.days")),
            Trophy(id: "s7", category: .regular, icon: "flame.fill", color: Theme.red2, have: streak, need: 7, unit: L("club.days")),
            Trophy(id: "s14", category: .regular, icon: "flame.fill", color: Theme.red2, have: streak, need: 14, unit: L("club.days")),
            Trophy(id: "s30", category: .regular, icon: "flame.fill", color: gold, have: streak, need: 30, unit: L("club.days")),
            Trophy(id: "trips10", category: .regular, icon: "number.circle.fill", color: Theme.cyan, have: count, need: 10),
            Trophy(id: "trips50", category: .regular, icon: "number.circle.fill", color: Theme.cyan, have: count, need: 50),
            Trophy(id: "trips100", category: .regular, icon: "number.circle.fill", color: Theme.violet, have: count, need: 100),
            Trophy(id: "trips500", category: .regular, icon: "crown.fill", color: gold, have: count, need: 500),
            Trophy(id: "weekend", category: .regular, icon: "calendar.badge.checkmark", color: Theme.ok, have: yes(weekend), need: 1),
            Trophy(id: "allweek", category: .regular, icon: "calendar", color: Theme.ok, have: fullWeek, need: 7, unit: L("club.days")),
        ]
        t += [
            // Moments
            Trophy(id: "early", category: .time, icon: "sunrise.fill", color: gold, have: yes(hours.contains { $0 < 7 }), need: 1),
            Trophy(id: "lunch", category: .time, icon: "fork.knife", color: Theme.ok, have: yes(hours.contains { (12...13).contains($0) }), need: 1),
            Trophy(id: "night", category: .time, icon: "moon.stars.fill", color: Theme.violet, have: yes(hours.contains { $0 >= 21 }), need: 1),
            Trophy(id: "midnight", category: .time, icon: "moon.zzz.fill", color: Theme.violet, have: yes(hours.contains { $0 < 4 }), need: 1),
            Trophy(id: "commuter", category: .time, icon: "briefcase.fill", color: Theme.cyan, have: commutes, need: 20),
            Trophy(id: "allhours", category: .time, icon: "clock.fill", color: gold, have: distinctHours, need: 12, unit: "h"),
        ]
        t += [
            // Météo et saisons
            Trophy(id: "cold", category: .weather, icon: "thermometer.snowflake", color: ice, have: tagged("cold"), need: 1),
            Trophy(id: "hot", category: .weather, icon: "sun.max.fill", color: gold, have: tagged("hot"), need: 1),
            Trophy(id: "rain", category: .weather, icon: "cloud.rain.fill", color: Theme.cyan, have: tagged("rain"), need: 1),
            Trophy(id: "seasons", category: .weather, icon: "leaf.arrow.triangle.circlepath", color: Theme.ok, have: seasons, need: 4),
            Trophy(id: "newyear", category: .weather, icon: "sparkles", color: gold, have: yes(onDay(1, 1)), need: 1),
            Trophy(id: "xmas", category: .weather, icon: "gift.fill", color: Theme.red2, have: yes(onDay(12, 25)), need: 1),
        ]
        t += [
            // Maîtrise
            Trophy(id: "perfect", category: .skill, icon: "star.fill", color: gold, have: yes(trips.contains { $0.score >= 98 }), need: 1),
            Trophy(id: "consistent", category: .skill, icon: "chart.line.uptrend.xyaxis", color: Theme.ok, have: good, need: 10),
            Trophy(id: "cruise", category: .skill, icon: "gauge.with.dots.needle.67percent", color: Theme.cyan, have: yes(cruise), need: 1),
            Trophy(id: "legal", category: .skill, icon: "checkmark.shield.fill", color: Theme.red2, have: legal, need: 100),
            Trophy(id: "zen", category: .skill, icon: "heart.circle.fill", color: Theme.ok, have: incidents == 0 ? count : 0, need: 50),
            Trophy(id: "breakin", category: .skill, icon: "checkmark.seal.fill", color: Theme.fg, have: total, need: 100, unit: "km"),
        ]
        t += [
            // Économie
            Trophy(id: "eco", category: .eco, icon: "leaf.fill", color: Theme.ok, have: min(frugal, 1), need: 1),
            Trophy(id: "eco10", category: .eco, icon: "leaf.circle.fill", color: Theme.ok, have: frugal, need: 10),
            Trophy(id: "co2", category: .eco, icon: "wind", color: Theme.cyan, have: total * 0.13, need: 100, unit: "kg"),
        ]
        t += [
            // Sécurité
            Trophy(id: "contact", category: .safety, icon: "person.crop.circle.badge.checkmark", color: Theme.ok, have: yes(hasContact), need: 1),
            Trophy(id: "scout", category: .safety, icon: "exclamationmark.triangle.fill", color: gold, have: min(Double(hazards.count), 1), need: 1),
            Trophy(id: "mapper", category: .safety, icon: "map.fill", color: Theme.ok, have: Double(hazards.count), need: 10),
            Trophy(id: "vigie", category: .safety, icon: "binoculars.fill", color: Theme.violet, have: Double(hazards.count), need: 50),
            Trophy(id: "guardian", category: .safety, icon: "shield.fill", color: Theme.red2, have: min(Double(SharedStore.defaults.integer(forKey: "gyra.sightingsSent")), 1), need: 1),
        ]
        t += [
            // Entretien
            Trophy(id: "mech", category: .garage, icon: "wrench.fill", color: Theme.fg, have: min(done, 1), need: 1),
            Trophy(id: "mech5", category: .garage, icon: "wrench.and.screwdriver.fill", color: gold, have: done, need: 5),
        ]
        t += [
            // Club
            Trophy(id: "club", category: .club, icon: "person.3.fill", color: Theme.violet, have: tagged("club"), need: 1),
            Trophy(id: "organizer", category: .club, icon: "calendar", color: Theme.violet, have: tagged("organizer"), need: 1),
            Trophy(id: "tunnel", category: .club, icon: "road.lanes.curved.right", color: ice, have: yes(geo.tunnel), need: 1),
            Trophy(id: "explorer", category: .club, icon: "mappin.and.ellipse", color: Theme.red2, have: Double(geo.zones), need: 25),
            Trophy(id: "globetrotter", category: .club, icon: "globe", color: gold, have: Double(geo.zones), need: 250),
            Trophy(id: "voyager", category: .club, icon: "airplane", color: gold, have: geo.farKm, need: 300, unit: "km"),
        ]
        // Trophées corsés : pour les plus acharnés.
        let perDay = Dictionary(grouping: trips) { cal.startOfDay(for: $0.start) }.mapValues { $0.reduce(0) { $0 + $1.distanceKm } }
        let perMonth = Dictionary(grouping: trips) { cal.dateComponents([.year, .month], from: $0.start) }.mapValues { $0.reduce(0) { $0 + $1.distanceKm } }
        let monthsPerYear = Dictionary(grouping: trips) { cal.component(.year, from: $0.start) }.mapValues { Set($0.map { cal.component(.month, from: $0.start) }).count }
        let nights = Double(hours.filter { $0 >= 21 || $0 < 4 }.count)
        let tagCount: (String) -> Double = { tag in Double(trips.filter { $0.tags.contains(tag) }.count) }
        let longestMin = trips.map(\.minutes).max() ?? 0
        let perfects = Double(trips.filter { $0.score >= 98 }.count)
        t += [
            Trophy(id: "k25000", category: .distance, icon: "road.lanes", color: gold, have: total, need: 25_000, unit: "km"),
            Trophy(id: "earth", category: .distance, icon: "globe.europe.africa.fill", color: gold, have: total, need: 40_075, unit: "km"),
            Trophy(id: "long200", category: .distance, icon: "medal.fill", color: gold, have: longest, need: 200, unit: "km"),
            Trophy(id: "day300", category: .distance, icon: "bolt.fill", color: gold, have: perDay.values.max() ?? 0, need: 300, unit: "km"),
            Trophy(id: "month1000", category: .regular, icon: "flame.fill", color: gold, have: perMonth.values.max() ?? 0, need: 1000, unit: "km"),
            Trophy(id: "s100", category: .regular, icon: "flame.fill", color: gold, have: streak, need: 100, unit: L("club.days")),
            Trophy(id: "s365", category: .regular, icon: "crown.fill", color: gold, have: streak, need: 365, unit: L("club.days")),
            Trophy(id: "trips1000", category: .regular, icon: "crown.fill", color: gold, have: count, need: 1000),
            Trophy(id: "allmonths", category: .regular, icon: "calendar.circle.fill", color: gold, have: Double(monthsPerYear.values.max() ?? 0), need: 12),
            Trophy(id: "hours24", category: .time, icon: "clock.badge.checkmark.fill", color: gold, have: distinctHours, need: 24, unit: "h"),
            Trophy(id: "night50", category: .time, icon: "moon.stars.fill", color: gold, have: nights, need: 50),
            Trophy(id: "polar", category: .weather, icon: "snowflake", color: ice, have: tagCount("cold"), need: 30),
            Trophy(id: "storm", category: .weather, icon: "cloud.bolt.rain.fill", color: gold, have: tagCount("rain"), need: 25),
            Trophy(id: "perfect10", category: .skill, icon: "star.circle.fill", color: gold, have: perfects, need: 10),
            Trophy(id: "zen500", category: .skill, icon: "heart.circle.fill", color: gold, have: incidents == 0 ? count : 0, need: 500),
            Trophy(id: "iron", category: .skill, icon: "figure.strengthtraining.traditional", color: gold, have: longestMin / 60, need: 4, unit: "h"),
            Trophy(id: "eco100", category: .eco, icon: "leaf.circle.fill", color: gold, have: frugal, need: 100),
            Trophy(id: "co2t", category: .eco, icon: "wind", color: gold, have: total * 0.13, need: 1000, unit: "kg"),
        ]
        return t
    }

    // MARK: Lieux (calculés une fois par trajet)

    struct Geo { var zones = 0; var farKm = 0.0; var tunnel = false }
    private struct TripGeo { var start: (Double, Double)?; var cells: Set<Int64>; var tunnel: Bool }
    @MainActor private static var cache: [UUID: TripGeo] = [:]

    /// Zones de ~5 km traversées, plus grand écart entre deux départs, et tunnel (position figée en roulant).
    @MainActor static func geo(_ trips: [Trip]) -> Geo {
        var cells = Set<Int64>(); var starts: [(Double, Double)] = []; var tunnel = false
        for trip in trips {
            let g = cache[trip.id] ?? {
                let ss = trip.samples
                var c = Set<Int64>(); var start: (Double, Double)?
                var frozen = 0.0; var last: (Double, Double)?; var lastT = 0.0; var tun = false
                for x in ss {
                    guard let la = x.lat, let lo = x.lon else { continue }
                    if start == nil { start = (la, lo) }
                    c.insert(Int64((la / 0.045).rounded(.down)) * 100_000 + Int64((lo / 0.07).rounded(.down)))
                    if let l = last, l.0 == la, l.1 == lo, x.speed > 10 { frozen += x.t - lastT } else {
                        if frozen >= 15, last != nil, !(last!.0 == la && last!.1 == lo) { tun = true }
                        frozen = 0
                    }
                    last = (la, lo); lastT = x.t
                }
                let v = TripGeo(start: start, cells: c, tunnel: tun)
                cache[trip.id] = v
                return v
            }()
            cells.formUnion(g.cells); tunnel = tunnel || g.tunnel
            if let s = g.start { starts.append(s) }
        }
        // Plus grand écart entre deux départs (sur des départs dédoublonnés à ~5 km près).
        var uniq: [(Double, Double)] = []
        for s in starts where !uniq.contains(where: { abs($0.0 - s.0) < 0.045 && abs($0.1 - s.1) < 0.07 }) { uniq.append(s) }
        var far = 0.0
        for i in uniq.indices { for j in uniq.indices where j > i { far = max(far, km(uniq[i], uniq[j])) } }
        return Geo(zones: cells.count, farKm: far, tunnel: tunnel)
    }

    private static func km(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let r = 6371.0, d2r = Double.pi / 180
        let dLat = (b.0 - a.0) * d2r, dLon = (b.1 - a.1) * d2r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.0 * d2r) * cos(b.0 * d2r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// Badge hexagonal, avec l’anneau de progression pour ceux qui restent à gagner.
struct TrophyBadge: View {
    let trophy: Trophy
    var size: CGFloat = 56
    var body: some View {
        let on = trophy.unlocked
        Image(systemName: trophy.icon).font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(on ? trophy.color : Theme.fg3)
            .frame(width: size, height: size * 1.1)
            .background(Hexagon().fill(on ? trophy.color.opacity(0.16) : Color(hex: 0x1A1D26)))
            .overlay(Hexagon().stroke(on ? trophy.color : Color(hex: 0x2C303B), lineWidth: 2))
            .overlay {
                if !on, trophy.progress > 0 {
                    Hexagon().trim(from: 0, to: trophy.progress).stroke(trophy.color.opacity(0.8), style: .init(lineWidth: 2.5, lineCap: .round))
                }
            }
            .shadow(color: on ? trophy.color.opacity(0.35) : .clear, radius: 10)
            .opacity(on ? 1 : 0.55)
    }
}

/// Détail d’un trophée : comment le gagner et où tu en es.
struct TrophyDetail: View {
    let trophy: Trophy
    private var progressText: String {
        let have: Double = min(trophy.have, trophy.need)
        let digits: Int = have.rounded() == have ? 0 : 1
        let unit: String = trophy.unit.isEmpty ? "" : " " + trophy.unit
        return "\(nf(have, digits)) / \(nf(trophy.need))\(unit)"
    }
    var body: some View {
        VStack(spacing: 16) {
            TrophyBadge(trophy: trophy, size: 96).padding(.top, 28)
            CapLabel(L("cat.\(trophy.category.rawValue)"))
            Text(MemberProfileView.name(trophy)).font(.title(26)).multilineTextAlignment(.center)
            Text(SeasonCard.parse(trophy.id).map { L("season.d\($0.1)") } ?? L("trd.\(trophy.id)"))
                .font(.body).foregroundStyle(Theme.fg2).multilineTextAlignment(.center)
            if trophy.unlocked {
                Pill(text: L("tr.unlocked"), tone: .ok, icon: "checkmark")
            } else {
                VStack(spacing: 6) {
                    Meter(value: trophy.progress, color: trophy.color)
                    Text(progressText)
                        .font(.num(15)).foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, 30)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(Theme.ink2)
    }
}

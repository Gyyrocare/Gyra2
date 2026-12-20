import CoreLocation
import MapKit
import SwiftUI

/// Prévision d’autonomie : itinéraire vélo (OSRM), relief (Open-Meteo), vent et température, et ta consommation réelle.
struct RangePlan: Equatable {
    var name: String
    var destination: CLLocationCoordinate2D
    var route: [CLLocationCoordinate2D]
    var km: Double
    var ascent: Double
    var descent: Double
    var windKmh: Double
    var headwind: Double           // composante moyenne de face (+) ou de dos (−), km/h
    var temperature: Double
    var wh: Double                 // énergie prévue pour tout le trajet
    var startPercent: Double
    var arrivalPercent: Double
    var reserve: Double
    var warningPercent: Double { max(10, reserve) }
    var charger: CommunityService.Place?
    var whPerKm: Double { km > 0 ? wh / km : 20 }
    var routeFactor: Double        // km de route / km à vol d’oiseau (pour le suivi en roulant)
    static func == (a: Self, b: Self) -> Bool { a.km == b.km && a.wh == b.wh && a.name == b.name }
}

@MainActor
enum RangePlanner {
    static func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String, route given: [CLLocationCoordinate2D]?,
                     whPerKm: Double, capacityWh: Double, percent: Double, reserve: Double, places: [CommunityService.Place]) async -> RangePlan {
        var pts = given ?? []
        var km = 0.0
        if pts.count < 2 {
            if let r = await osrm(from, to) { pts = r.0; km = r.1 }
            else { pts = [from, to]; km = dist(from, to) * 1.25 }
        } else {
            km = zip(pts, pts.dropFirst()).reduce(0) { $0 + dist($1.0, $1.1) }
        }
        // Relief : 80 points le long du trajet.
        let step = max(1, pts.count / 80)
        let sample = stride(from: 0, to: pts.count, by: step).map { pts[$0] } + [pts.last!]
        let elev = await elevations(sample)
        var ascent = 0.0, descent = 0.0
        if elev.count == sample.count {
            for (a, b) in zip(elev, elev.dropFirst()) { let d = b - a; if d > 0 { ascent += d } else { descent -= d } }
        }
        let w = await wind(from)
        // Vent : composante de face moyenne sur les segments.
        var head = 0.0, total = 0.0
        for (a, b) in zip(sample, sample.dropFirst()) {
            let d = dist(a, b)
            let br = GuideCoach.bearing(a, b)
            head += w.speed * cos((w.from - br) * .pi / 180) * d
            total += d
        }
        let headwind = total > 0 ? head / total : 0
        // Modèle d’énergie.
        let base = max(10, whPerKm)
        let tempF = w.temp < 15 ? 1 + min(0.25, (15 - w.temp) * 0.01) : 1
        let windF = 1 + max(-0.15, min(0.5, 0.012 * headwind))
        let mass = 100.0
        let climbWh = mass * 9.81 * ascent / 3600 / 0.75
        let regenWh = mass * 9.81 * descent / 3600 * 0.25
        let wh = km * base * tempF * windF + climbWh - regenWh
        let cap = max(1, capacityWh)
        let arrival = percent - wh / cap * 100
        // Recharge conseillée : la borne ou prise la plus proche du trajet, atteignable avec 5 % de marge.
        var charger: CommunityService.Place?
        if arrival < max(10, reserve) {
            let reach = max(0, (percent - reserve) / 100 * cap) / max(1, wh / max(0.1, km))   // km atteignables
            var bestScore = Double.infinity
            var along = 0.0
            for (a, b) in zip(sample, sample.dropFirst()) {
                along += dist(a, b)
                if along > reach { break }
                for p in places where ["plug", "charger", "cafecharge"].contains(p.kind) {
                    let off = dist(b, .init(latitude: p.lat, longitude: p.lon))
                    if off < 1.5, off - along * 0.01 < bestScore { bestScore = off - along * 0.01; charger = p }
                }
            }
        }
        let straight = max(0.1, dist(from, to))
        return RangePlan(name: name, destination: to, route: pts, km: km, ascent: ascent, descent: descent, windKmh: w.speed,
                         headwind: headwind, temperature: w.temp, wh: wh, startPercent: percent, arrivalPercent: arrival, reserve: reserve,
                         charger: charger, routeFactor: max(1, km / straight))
    }

    nonisolated static func dist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) / 1000
    }

    private static func osrm(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) async -> ([CLLocationCoordinate2D], Double)? {
        let s = "https://routing.openstreetmap.de/routed-bike/route/v1/driving/\(a.longitude),\(a.latitude);\(b.longitude),\(b.latitude)?overview=full&geometries=geojson"
        struct R: Decodable { struct Route: Decodable { struct G: Decodable { var coordinates: [[Double]] }; var distance: Double; var geometry: G }; var routes: [Route] }
        guard let url = URL(string: s), let (d, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(R.self, from: d), let first = r.routes.first else { return nil }
        return (first.geometry.coordinates.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }, first.distance / 1000)
    }

    static func elevations(_ pts: [CLLocationCoordinate2D]) async -> [Double] {
        guard !pts.isEmpty else { return [] }
        var out: [Double] = []
        for chunk in stride(from: 0, to: pts.count, by: 100).map({ Array(pts[$0..<min($0 + 100, pts.count)]) }) {
            let lat = chunk.map { String(format: "%.5f", $0.latitude) }.joined(separator: ",")
            let lon = chunk.map { String(format: "%.5f", $0.longitude) }.joined(separator: ",")
            struct R: Decodable { var elevation: [Double] }
            guard let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(lat)&longitude=\(lon)"),
                  let (d, _) = try? await URLSession.shared.data(from: url), let r = try? JSONDecoder().decode(R.self, from: d) else { return [] }
            out += r.elevation
        }
        return out
    }

    private static func wind(_ c: CLLocationCoordinate2D) async -> (speed: Double, from: Double, temp: Double) {
        struct R: Decodable { struct C: Decodable { var temperature_2m: Double; var wind_speed_10m: Double; var wind_direction_10m: Double }; var current: C }
        let s = "https://api.open-meteo.com/v1/forecast?latitude=\(c.latitude)&longitude=\(c.longitude)&current=temperature_2m,wind_speed_10m,wind_direction_10m"
        guard let url = URL(string: s), let (d, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(R.self, from: d) else { return (0, 0, 15) }
        return (r.current.wind_speed_10m, r.current.wind_direction_10m, r.current.temperature_2m)
    }
}

struct RangePlannerSheet: View {
    var destination: CLLocationCoordinate2D?
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var plan: RangePlan?
    @State private var busy = false
    @State private var useRoute = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("rg.title")).font(.title2.bold())
                Text(L("rg.lead")).font(.subheadline).foregroundStyle(Theme.fg2)
                if let r = app.activeRoute {
                    Toggle(L("rg.useRoute", ["n": r.name]), isOn: $useRoute).font(.subheadline)
                }
                Button {
                    Task { await compute() }
                } label: { Label(busy ? L("rg.busy") : L("rg.go"), systemImage: "battery.75percent") }
                .buttonStyle(.gyraPrimary).disabled(busy || app.location.location == nil || !app.rangeConfigured)
                if !app.rangeConfigured { Text("Vérifie la série et la capacité dans le Garage pour calculer l’arrivée.").foregroundStyle(Theme.warn) }
                if app.location.location == nil { Text(L("rg.noGps")).font(.caption).foregroundStyle(Theme.warn) }
                if let p = plan { result(p) }
            }
            .padding(20)
        }
        .background(Theme.ink2)
    }

    @ViewBuilder private func result(_ p: RangePlan) -> some View {
        let ok = p.arrivalPercent >= p.warningPercent
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.arrivalPercent > 0 ? "\(nf(p.arrivalPercent)) %" : L("rg.notEnough")).font(.num(40)).foregroundStyle(ok ? Theme.ok : Theme.crit)
                Spacer()
                Pill(text: ok ? L("rg.ok") : L("rg.short"), tone: ok ? .ok : .warn)
            }
            Text("Réserve · \(nf(p.reserve)) %").font(.caption)
            Text(L("rg.arrival", ["s": nf(p.startPercent)])).font(.caption).foregroundStyle(Theme.fg3)
            Map {
                MapPolyline(coordinates: p.route).stroke(Theme.cyan, lineWidth: 4)
                Annotation("", coordinate: p.destination) { MapBadge(icon: "flag.checkered", color: Theme.red) }
                if let c = p.charger {
                    Annotation(c.name, coordinate: .init(latitude: c.lat, longitude: c.lon)) { MapBadge(icon: "bolt.fill", color: Theme.warn) }
                }
            }
            .frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 18))
            HStack {
                KV(label: L("rg.km"), value: nf(p.km, 1), unit: " km")
                KV(label: L("rg.climb"), value: "+\(nf(p.ascent))", unit: " m")
                KV(label: L("rg.energy"), value: nf(p.wh), unit: " Wh")
            }
            HStack {
                KV(label: L("rg.wind"), value: nf(p.windKmh), unit: " km/h")
                KV(label: L("rg.head"), value: (p.headwind >= 0 ? "+" : "") + nf(p.headwind), unit: " km/h")
                KV(label: L("rg.temp"), value: nf(p.temperature), unit: " °C")
            }
            if let c = p.charger {
                Label(L("rg.charge", ["n": c.name]), systemImage: "bolt.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warn)
            } else if !ok {
                Label(L("rg.noCharger"), systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.warn)
            }
            Button {
                app.startRangeWatch(p); dismiss()
            } label: { Label(L("rg.follow"), systemImage: "location.north.line.fill") }
            .buttonStyle(.gyraSecondary)
        }
        .padding(16).pane()
    }

    private func compute() async {
        guard let me = app.location.location?.coordinate else { return }
        busy = true
        let route = useRoute ? app.activeRoute : nil
        let dest = route?.coordinates.last ?? destination ?? me
        let capacity = app.battery.capacityWh
        plan = await RangePlanner.plan(from: me, to: dest, name: route?.name ?? L("rg.dest"),
                                       route: route?.coordinates, whPerKm: app.battery.whPerKm, capacityWh: capacity,
                                       percent: app.isConnected ? app.truePercent : app.currentWheel.lastBattery,
                                       reserve: Double(app.currentWheel.rangeReserve ?? 5), places: app.community.places)
        busy = false
    }
}

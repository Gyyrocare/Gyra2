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
    var path: RidePath
    var weatherAvailable: Bool
    var elevationAvailable: Bool
    var approximateRoute: Bool
    var chargerAlong: Double?
    var chargerDistance: Double?
    var chargerArrival: Double?
    static func == (a: Self, b: Self) -> Bool { a.km == b.km && a.wh == b.wh && a.name == b.name }
}

@MainActor
enum RangePlanner {
    static func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String, route given: [CLLocationCoordinate2D]?,
                     whPerKm: Double, capacityWh: Double, percent: Double, reserve: Double, places: [CommunityService.Place], localOnly: Bool) async -> RangePlan {
        var pts = (given ?? []).filter { CLLocationCoordinate2DIsValid($0) }
        var approximate = false
        var km = 0.0
        if pts.count < 2 {
            if !localOnly, let r = await osrm(from, to), r.0.count > 1, r.1 > 0, r.0.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) { pts = r.0; km = r.1 }
            else { approximate = true; pts = [from, to]; km = dist(from, to) * 1.25 }
        } else {
            km = zip(pts, pts.dropFirst()).reduce(0) { $0 + dist($1.0, $1.1) }
        }
        // Relief : 80 points le long du trajet.
        let step = max(1, pts.count / 80)
        let sample = stride(from: 0, to: pts.count - 1, by: step).map { pts[$0] } + [pts.last!]
        let elev: [Double] = (localOnly || Task.isCancelled) ? [] : await elevations(sample)
        var ascent = 0.0, descent = 0.0
        if elev.count == sample.count {
            for (a, b) in zip(elev, elev.dropFirst()) { let d = b - a; if d > 0 { ascent += d } else { descent -= d } }
        }
        let conditions = (localOnly || Task.isCancelled) ? nil : await wind(from)
        let w = conditions ?? (speed: 0.0, from: 0.0, temp: 15.0)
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
        let wh = max(0, km * base * tempF * windF + climbWh - regenWh)
        let cap = max(1, capacityWh)
        let arrival = percent - wh / cap * 100
        let path = RidePath(pts, length: km)
        var charger: CommunityService.Place?
        var chargerDistance: Double?
        var chargerAlong: Double?
        var chargerArrival: Double?
        if !Task.isCancelled, arrival < max(10, reserve), km > 0 {
            let consumption = max(1, wh / km)
            let reach = max(0, (percent - reserve) / 100 * cap) / consumption
            var best = Double.infinity
            let nearby = places.filter { ["plug", "charger", "cafecharge"].contains($0.kind) }
            let matches = await Task.detached(priority: .utility) {
                nearby.compactMap { place -> (CommunityService.Place, RidePath.Position)? in
                    guard let pos = path.position(place.coordinate), pos.offset < 1.5 else { return nil }
                    return (place, pos)
                }
            }.value
            for (place, pos) in matches {
                let distance = pos.along + pos.offset * 1.25
                guard distance <= reach else { continue }
                let score = pos.offset - pos.along * 0.01
                if score < best {
                    best = score
                    charger = place
                    chargerAlong = pos.along
                    chargerDistance = distance
                    chargerArrival = percent - distance * consumption / cap * 100
                }
            }
        }
        return RangePlan(name: name, destination: to, route: pts, km: km, ascent: ascent, descent: descent, windKmh: w.speed,
                         headwind: headwind, temperature: w.temp, wh: wh, startPercent: percent, arrivalPercent: arrival, reserve: reserve,
                         charger: charger, path: path, weatherAvailable: conditions != nil, elevationAvailable: elev.count == sample.count, approximateRoute: approximate,
                         chargerAlong: chargerAlong, chargerDistance: chargerDistance, chargerArrival: chargerArrival)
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

    private static func wind(_ c: CLLocationCoordinate2D) async -> (speed: Double, from: Double, temp: Double)? {
        struct R: Decodable { struct C: Decodable { var temperature_2m: Double; var wind_speed_10m: Double; var wind_direction_10m: Double }; var current: C }
        let s = "https://api.open-meteo.com/v1/forecast?latitude=\(c.latitude)&longitude=\(c.longitude)&current=temperature_2m,wind_speed_10m,wind_direction_10m"
        guard let url = URL(string: s), let (d, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(R.self, from: d) else { return nil }
        return (r.current.wind_speed_10m, r.current.wind_direction_10m, r.current.temperature_2m)
    }
}

struct RangePlannerSheet: View {
    var destination: CLLocationCoordinate2D?
    var proposal: LocalGuide?
    var destinationName: String?
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var plan: RangePlan?
    @State private var busy = false
    @State private var useRoute = true
    @AppStorage("gyra.rangeLocalOnly") private var localOnly = false
    @State private var calculationID = UUID()
    @State private var calculation: Task<Void, Never>?
    private var targetAvailable: Bool {
        (useRoute && app.activeRoute != nil) || proposal != nil || destination != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("rg.title")).font(.title2.bold())
                Text(L("rg.lead")).font(.subheadline).foregroundStyle(Theme.fg2)
                if let r = app.activeRoute {
                    Toggle(L("rg.useRoute", ["n": r.name]), isOn: $useRoute).font(.subheadline)
                }
                if !useRoute || app.activeRoute == nil {
                    Text(proposal?.name ?? destinationName ?? "Centre de la carte").font(.headline)
                }
                Toggle("Calcul local uniquement", isOn: $localOnly)
                Text(localOnly ? "Sans requête d’itinéraire, de relief ou de météo pour ce calcul. Sans tracé, la distance est approximative." : "Le calcul peut interroger un service d’itinéraire et Open-Meteo avec les coordonnées du parcours.")
                    .font(.footnote).foregroundStyle(Theme.fg2)
                Button {
                    calculation?.cancel()
                    calculation = Task { await compute() }
                } label: { Label(busy ? L("rg.busy") : L("rg.go"), systemImage: "battery.75percent") }
                .buttonStyle(.gyraPrimary).disabled(busy || !targetAvailable || app.location.location == nil || app.planningPercent == nil)
                if !app.rangeConfigured { Text("Vérifie la série et la capacité dans le Garage pour calculer l’arrivée.").foregroundStyle(Theme.warn) }
                if app.location.location == nil { Text(L("rg.noGps")).font(.caption).foregroundStyle(Theme.warn) }
                if app.rangeConfigured && app.planningPercent == nil {
                    Text("En attente d’un niveau de batterie fiable.").foregroundStyle(Theme.warn)
                } else if !app.isConnected, let date = app.currentWheel.lastBatteryAt, let pct = app.planningPercent {
                    Text("Dernier niveau connu · \(nf(pct)) % · \(date.formatted())").font(.caption)
                }
                if let p = plan, app.planningPercent != nil { result(p) }
            }
            .padding(20)
        }
        .onChange(of: app.currentWheel.id) { _, _ in invalidate() }
        .onChange(of: app.activeRoute?.id) { _, _ in invalidate() }
        .onChange(of: localOnly) { _, _ in invalidate() }
        .onChange(of: useRoute) { _, _ in invalidate() }
        .onDisappear { invalidate() }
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
            if !p.weatherAvailable { Text("Météo indisponible. Calcul sans correction de vent ou de froid.").font(.caption) }
            if !p.elevationAvailable { Text("Relief indisponible. Dénivelé exclu du calcul.").font(.caption) }
            if p.approximateRoute {
                Text("Itinéraire indisponible. Distance estimée à partir de la ligne droite.").font(.caption).foregroundStyle(Theme.warn)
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
                KV(label: L("rg.climb"), value: p.elevationAvailable ? "+\(nf(p.ascent))" : "—", unit: " m")
                KV(label: L("rg.energy"), value: nf(p.wh), unit: " Wh")
            }
            HStack {
                KV(label: L("rg.wind"), value: p.weatherAvailable ? nf(p.windKmh) : "—", unit: " km/h")
                KV(label: L("rg.head"), value: p.weatherAvailable ? (p.headwind >= 0 ? "+" : "") + nf(p.headwind) : "—", unit: " km/h")
                KV(label: L("rg.temp"), value: p.weatherAvailable ? nf(p.temperature) : "—", unit: " °C")
            }
            if let c = p.charger {
                Label(L("rg.charge", ["n": c.name]), systemImage: "bolt.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warn)
                if let distance = p.chargerDistance, let pct = p.chargerArrival {
                    Text("≈ \(nf(distance, 1)) km avec détour · \(nf(pct)) % à la prise").font(.subheadline)
                    Text("Détour estimé. Accès et disponibilité à vérifier.").font(.caption).foregroundStyle(Theme.fg2)
                }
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

    private func invalidate() {
        calculation?.cancel()
        calculation = nil
        calculationID = UUID()
        plan = nil
        busy = false
    }

    private func compute() async {
        guard let me = app.location.location?.coordinate, let pct = app.planningPercent else { return }
        let id = app.currentWheel.id
        let request = UUID()
        calculationID = request
        busy = true
        plan = nil
        let selected = useRoute
        let active = selected ? app.activeRoute : nil
        let route = active ?? proposal?.detail
        var line = route?.coordinates
        if let source = line, active != nil, app.routeIndex > 0, app.routeIndex < source.count {
            line = [me] + Array(source.dropFirst(app.routeIndex))
        }
        guard let dest = line?.last ?? destination else { busy = false; return }
        let capacity = app.battery.capacityWh
        let computed = await RangePlanner.plan(from: me, to: dest, name: route?.name ?? destinationName ?? L("rg.dest"),
                                       route: line, whPerKm: app.battery.whPerKm, capacityWh: capacity,
                                       percent: pct,
                                       reserve: Double(app.currentWheel.rangeReserve ?? 5), places: app.community.places, localOnly: localOnly)
        guard request == calculationID else { return }
        if app.currentWheel.id == id, app.planningPercent != nil, selected == useRoute, !Task.isCancelled { plan = computed }
        busy = false
    }
}

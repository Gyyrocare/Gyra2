import CoreLocation
import MapKit
import SwiftUI

// MARK: - Itinéraires OpenStreetMap (base libre : RAVeL, EuroVelo, points-nœuds, boucles locales…)

enum OSMRoutes {
    struct Route: Identifiable, Hashable {
        var id: Int
        var name: String
        var network: String
        /// Centre approximatif (boîte englobante) et longueur estimée, avant de charger le tracé.
        var center: CLLocationCoordinate2D
        var km: Double
        /// Catalogue belge (tracé complet publié sur GitHub) et part du tracé revêtue (%).
        var catalog = false
        var paved: Int? = nil
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    /// Serveurs OpenStreetMap (Overpass) : le principal limite souvent le débit, on bascule sur un miroir.
    private static let servers = ["https://overpass-api.de/api/interpreter", "https://maps.mail.ru/osm/tools/overpass/api/interpreter"]

    private static func query(_ q: String) async -> [[String: Any]]? {
        for server in servers {
            var req = URLRequest(url: URL(string: server)!, timeoutInterval: 45)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("Gyra", forHTTPHeaderField: "User-Agent")
            req.httpBody = ("data=" + (q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")).data(using: .utf8)
            if let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let els = o["elements"] as? [[String: Any]] {
                return els
            }
        }
        return nil
    }

    // MARK: Catalogue des itinéraires balisés de Belgique (préparé par tools/osm_belgium.py)

    private static let catalogURL = "https://raw.githubusercontent.com/CareSncb/gyra-releases/main/routes/"
    private struct Entry { var route: Route; var minLat, minLon, maxLat, maxLon: Double }
    @MainActor private static var catalog: [Entry]?

    @MainActor private static func loadCatalog() async -> [Entry]? {
        if let catalog { return catalog }
        guard let url = URL(string: catalogURL + "index.json"),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let a = o["routes"] as? [[String: Any]] else { return nil }
        let num = { (x: Any?) in (x as? NSNumber)?.doubleValue ?? 0 }
        let list: [Entry] = a.compactMap { e in
            guard let id = (e["id"] as? NSNumber)?.intValue, let n = e["n"] as? String,
                  let b = e["b"] as? [Any], b.count == 4, let s = e["s"] as? [Any], s.count == 2 else { return nil }
            let net = [e["net"] as? String, e["ref"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let route = Route(id: id, name: n, network: net, center: .init(latitude: num(s[0]), longitude: num(s[1])), km: num(e["km"]),
                              catalog: true, paved: (e["p"] as? NSNumber)?.intValue)
            return Entry(route: route, minLat: num(b[0]), minLon: num(b[1]), maxLat: num(b[2]), maxLon: num(b[3]))
        }
        catalog = list
        return list
    }

    /// Polyline encodée (format Google, 1e-5).
    static func decode(_ s: String) -> [CLLocationCoordinate2D] {
        var out: [CLLocationCoordinate2D] = []
        let b = Array(s.utf8)
        var i = 0, lat = 0, lon = 0
        while i < b.count {
            var vals = [0, 0]
            for k in 0..<2 {
                var shift = 0, res = 0, c = 0
                repeat { c = Int(b[i]) - 63; i += 1; res |= (c & 0x1F) << shift; shift += 5 } while c >= 0x20 && i < b.count
                vals[k] = (res & 1) != 0 ? ~(res >> 1) : (res >> 1)
            }
            lat += vals[0]; lon += vals[1]
            out.append(.init(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5))
        }
        return out
    }

    /// Itinéraires balisés : catalogue belge d’abord (recherche par nom dans tout le pays, sinon ceux à moins de 25 km),
    /// puis OpenStreetMap en direct si rien n’est trouvé (hors de Belgique).
    @MainActor static func near(_ c: CLLocationCoordinate2D, query: String = "") async -> [Route] {
        if let all = await loadCatalog() {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            let hits = all.map { e -> (Route, Double) in
                let p = CLLocationCoordinate2D(latitude: min(max(c.latitude, e.minLat), e.maxLat), longitude: min(max(c.longitude, e.minLon), e.maxLon))
                return (e.route, RangePlanner.dist(c, p))
            }
            .filter { r, d in q.isEmpty ? d <= 25 : (r.name.lowercased().contains(q) || r.network.lowercased().contains(q)) }
            .sorted { $0.1 < $1.1 }.prefix(80).map(\.0)
            if !hits.isEmpty || !q.isEmpty { return Array(hits) }
        }
        return await live(c)
    }

    /// Itinéraires vélo balisés autour d’un point, en direct (liste légère : nom, réseau, emprise).
    static func live(_ c: CLLocationCoordinate2D, radiusKm: Double = 15) async -> [Route] {
        let q = "[out:json][timeout:25];relation[\"type\"=\"route\"][\"route\"~\"bicycle|mtb\"](around:\(Int(radiusKm * 1000)),\(c.latitude),\(c.longitude));out tags bb 40;"
        guard let els = await query(q) else { return [] }
        var out: [Route] = []
        for e in els {
            guard let id = e["id"] as? Int, let tags = e["tags"] as? [String: String], let b = e["bounds"] as? [String: Any] else { continue }
            let n = { (k: String) in (b[k] as? NSNumber)?.doubleValue ?? 0 }
            let center = CLLocationCoordinate2D(latitude: (n("minlat") + n("maxlat")) / 2, longitude: (n("minlon") + n("maxlon")) / 2)
            let diag = RangePlanner.dist(.init(latitude: n("minlat"), longitude: n("minlon")), .init(latitude: n("maxlat"), longitude: n("maxlon")))
            let km = Double(tags["distance"]?.replacingOccurrences(of: ",", with: ".").components(separatedBy: " ").first ?? "") ?? diag * 1.3
            let name = tags["name"] ?? tags["ref"].map { "Route \($0)" } ?? "Itinéraire \(id)"
            let net = [tags["network"].map { ["icn": "EuroVelo", "ncn": "National", "rcn": "Régional", "lcn": "Local"][$0] ?? $0 }, tags["ref"]]
                .compactMap { $0 }.joined(separator: " · ")
            out.append(Route(id: id, name: name, network: net, center: center, km: km))
        }
        return out.sorted { RangePlanner.dist(c, $0.center) < RangePlanner.dist(c, $1.center) }
    }

    /// Tracé d’un itinéraire, limité à 25 km autour de toi (les grands itinéraires font des centaines de km).
    static func geometry(_ r: Route, around c: CLLocationCoordinate2D) async -> [CLLocationCoordinate2D] {
        if r.catalog, let url = URL(string: catalogURL + "\(r.id).json"),
           let (d, resp) = try? await URLSession.shared.data(from: url), (resp as? HTTPURLResponse)?.statusCode == 200,
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let pl = o["pl"] as? String {
            let pts = decode(pl)
            if pts.count >= 2 { return pts }
        }
        let q = "[out:json][timeout:25];relation(\(r.id));way(r)(around:25000,\(c.latitude),\(c.longitude));out geom;"
        guard let els = await query(q) else { return [] }
        let ways: [[CLLocationCoordinate2D]] = els.compactMap { e in
            let pts = (e["geometry"] as? [[String: Any]] ?? []).compactMap { p -> CLLocationCoordinate2D? in
                guard let la = (p["lat"] as? NSNumber)?.doubleValue, let lo = (p["lon"] as? NSNumber)?.doubleValue else { return nil }
                return .init(latitude: la, longitude: lo)
            }
            return pts.count >= 2 ? pts : nil
        }
        return stitch(ways)
    }

    /// Les morceaux d’un itinéraire OSM ne sont pas toujours dans l’ordre : on les enchaîne au plus proche (en les retournant si besoin).
    static func stitch(_ ways: [[CLLocationCoordinate2D]]) -> [CLLocationCoordinate2D] {
        var rest = ways
        guard !rest.isEmpty else { return [] }
        var line = rest.removeFirst()
        while !rest.isEmpty {
            let end = line.last!
            var best = (i: 0, rev: false, d: Double.infinity)
            for (i, w) in rest.enumerated() {
                let a = RangePlanner.dist(end, w.first!), b = RangePlanner.dist(end, w.last!)
                if a < best.d { best = (i, false, a) }
                if b < best.d { best = (i, true, b) }
            }
            let w = rest.remove(at: best.i)
            if best.d > 2 { continue }      // morceau isolé (variante, raccord lointain) : ignoré
            line += best.rev ? Array(w.reversed().dropFirst()) : Array(w.dropFirst())
        }
        return line
    }

    static func detail(_ r: Route, points: [CLLocationCoordinate2D]) -> CommunityService.RouteDetail {
        let km = GPXImport.km(points)
        return CommunityService.RouteDetail(id: "osm-\(r.id)", userID: "", author: "OpenStreetMap", name: r.name,
                                            description: r.network, difficulty: km > 40 ? 3 : km > 20 ? 2 : 1, distanceKm: km,
                                            durationMin: km / 18 * 60, whPerKm: nil, rides: 0, points: points.map { [$0.latitude, $0.longitude] })
    }
}

/// Itinéraire OpenStreetMap : aperçu, suivre, ou l’enregistrer dans Gyra (pour une balade de groupe).
struct OSMRouteView: View {
    let route: OSMRoutes.Route
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var points: [CLLocationCoordinate2D] = []
    @State private var loading = true
    @State private var saving = false
    @State private var msg: String?
    var body: some View {
        ScreenScroll {
            LargeTitle(title: route.name, subtitle: route.network.isEmpty ? "OpenStreetMap" : route.network)
            if loading { ProgressView().frame(maxWidth: .infinity).padding(30) }
            else if points.count < 5 { infoCard(icon: "map", tone: .violet, title: L("rx.osmEmptyT"), body: L("rx.osmEmptyB")) }
            else {
                Map(initialPosition: .rect(RouteDetailView.rect(points))) {
                    MapPolyline(coordinates: points).stroke(Theme.violet, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    if let s = points.first { Annotation("", coordinate: s) { MapBadge(icon: "flag.fill", color: Theme.ok) } }
                }
                .frame(height: 280).clipShape(RoundedRectangle(cornerRadius: 24))
                HStack {
                    KV(label: L("fol.dist"), value: nf(GPXImport.km(points), 1), unit: " km")
                    KV(label: L("rt.duration"), value: nf(GPXImport.km(points) / 18 * 60), unit: " min")
                }
                .padding(16).pane()
                Button {
                    app.startRoute(OSMRoutes.detail(route, points: points)); app.selectedTab = 1; dismiss()
                } label: { Label(L("rt.follow"), systemImage: "location.north.line.fill") }
                .buttonStyle(.gyraPrimary)
                if app.account.isSignedIn {
                    Button {
                        Task {
                            saving = true
                            let r = await app.community.uploadRoute(name: route.name, points: points)
                            msg = r.error ?? L("rx.saved"); saving = false
                        }
                    } label: { Label(saving ? L("gpx.busy") : L("rx.save"), systemImage: "square.and.arrow.down") }
                    .buttonStyle(.gyraSecondary).disabled(saving)
                }
            }
            if let msg { Text(msg).font(.caption).foregroundStyle(Theme.fg2) }
            Text(L("rx.osmCredit")).font(.caption2).foregroundStyle(Theme.fg3)
        }
        .task {
            let c = app.location.location?.coordinate ?? route.center
            points = await OSMRoutes.geometry(route, around: c)
            loading = false
        }
    }
}

// MARK: - Créateur d’itinéraire

/// On touche la carte pour poser des étapes ; Gyra trace l’itinéraire vélo entre elles (OSRM), calcule distance et dénivelé,
/// puis on le suit tout de suite ou on l’enregistre pour la communauté.
struct RoutePlannerView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var stops: [CLLocationCoordinate2D] = []
    @State private var line: [CLLocationCoordinate2D] = []
    @State private var km: Double = 0
    @State private var climb: Double = 0
    @State private var loop = false
    @State private var busy = false
    @State private var name = ""
    @State private var msg: String?
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        VStack(spacing: 0) {
            MapReader { proxy in
                Map(position: $position) {
                    UserAnnotation()
                    if line.count > 1 { MapPolyline(coordinates: line).stroke(Theme.cyan, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round)) }
                    ForEach(Array(stops.enumerated()), id: \.offset) { i, s in
                        Annotation("", coordinate: s) {
                            Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white)
                                .frame(width: 24, height: 24).background(i == 0 ? Theme.ok : Theme.red, in: Circle())
                                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        }
                    }
                }
                .onTapGesture { pt in
                    if let c = proxy.convert(pt, from: .local) { stops.append(c); Task { await compute() } }
                }
            }
            .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 10) {
                Text(stops.isEmpty ? L("rp2.hint") : L("rp2.stats", ["k": nf(km, 1), "c": nf(climb), "n": stops.count]))
                    .font(.subheadline).foregroundStyle(Theme.fg2)
                HStack {
                    Toggle(L("rp2.loop"), isOn: $loop).font(.subheadline).onChange(of: loop) { _, _ in Task { await compute() } }
                    Button { if !stops.isEmpty { stops.removeLast(); Task { await compute() } } } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.gyraSecondary).frame(width: 54).disabled(stops.isEmpty)
                        .accessibilityLabel(L("a11y.undo"))
                    Button { stops = []; line = []; km = 0; climb = 0 } label: { Image(systemName: "trash") }
                        .buttonStyle(.gyraSecondary).frame(width: 54).disabled(stops.isEmpty)
                        .accessibilityLabel(L("a11y.clear"))
                }
                if line.count > 4 {
                    TextField(L("rp2.name"), text: $name)
                        .padding(.horizontal, 14).frame(height: 44).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                    HStack {
                        Button { app.startRoute(current()); app.selectedTab = 1; dismiss() } label: { Label(L("rt.follow"), systemImage: "location.north.line.fill") }
                            .buttonStyle(.gyraPrimary)
                        if app.account.isSignedIn {
                            Button {
                                Task {
                                    busy = true
                                    let r = await app.community.uploadRoute(name: title, points: line)
                                    msg = r.error ?? L("rx.saved"); busy = false
                                }
                            } label: { Label(L("rx.save"), systemImage: "square.and.arrow.up") }
                            .buttonStyle(.gyraSecondary).disabled(busy)
                        }
                    }
                }
                if busy { ProgressView() }
                if let msg { Text(msg).font(.caption).foregroundStyle(Theme.fg2) }
            }
            .padding(16)
            .background(Theme.ink2)
        }
        .navigationTitle(L("rp2.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? L("rp2.default", ["k": nf(km, 1)]) : name }

    private func current() -> CommunityService.RouteDetail {
        CommunityService.RouteDetail(id: "plan", userID: app.account.user?.id ?? "", author: app.intercom.riderName, name: title, description: "",
                                     difficulty: km > 40 ? 3 : km > 20 ? 2 : 1, distanceKm: km, durationMin: km / 18 * 60, whPerKm: nil,
                                     rides: 0, points: line.map { [$0.latitude, $0.longitude] })
    }

    /// Itinéraire vélo entre les étapes (et retour au départ en boucle) ; à défaut, lignes droites.
    private func compute() async {
        var pts = stops
        if loop, let f = stops.first, stops.count > 1 { pts.append(f) }
        guard pts.count > 1 else { line = pts; km = 0; climb = 0; return }
        busy = true
        let coords = pts.map { "\($0.longitude),\($0.latitude)" }.joined(separator: ";")
        struct R: Decodable { struct Route: Decodable { struct G: Decodable { var coordinates: [[Double]] }; var distance: Double; var geometry: G }; var routes: [Route] }
        if let url = URL(string: "https://routing.openstreetmap.de/routed-bike/route/v1/driving/\(coords)?overview=full&geometries=geojson"),
           let (d, _) = try? await URLSession.shared.data(from: url), let r = try? JSONDecoder().decode(R.self, from: d), let first = r.routes.first {
            line = first.geometry.coordinates.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
            km = first.distance / 1000
        } else {
            line = pts; km = GPXImport.km(pts)
        }
        let step = max(1, line.count / 80)
        let elev = await RangePlanner.elevations(stride(from: 0, to: line.count, by: step).map { line[$0] })
        climb = zip(elev, elev.dropFirst()).reduce(0) { $0 + max(0, $1.1 - $1.0) }
        busy = false
    }
}

import MapKit
import SwiftUI

struct LocalGuide: Codable {
    struct Turn: Codable {
        let meters: Double
        let text: String
    }
    let name: String
    let points: [[Double]]
    let turns: [Turn]
    let km: Double
    let minutes: Double
    static var file: URL { URL.applicationSupportDirectory.appending(path: "guide.json") }

    init?(route: MKRoute, name: String) {
        let line = route.polyline
        guard line.pointCount > 1, route.distance > 0 else { return nil }
        self.name = name
        km = route.distance / 1000
        minutes = route.expectedTravelTime / 60
        var distance = 0.0
        var cues: [Turn] = []
        for step in route.steps {
            if !step.instructions.isEmpty { cues.append(Turn(meters: distance, text: step.instructions)) }
            distance += step.distance
        }
        turns = cues
        var rows: [[Double]] = []
        let coordinates = line.points()
        for i in 1..<line.pointCount {
            let a = coordinates[i-1], b = coordinates[i]
            let count = max(1, Int(ceil(a.distance(to: b) / 20)))
            guard rows.count + count < 100000 else { return nil }
            for j in 0..<count {
                let fraction = Double(j) / Double(count)
                let c = MKMapPoint(x: a.x + (b.x-a.x)*fraction, y: a.y + (b.y-a.y)*fraction).coordinate
                rows.append([c.latitude,c.longitude])
            }
        }
        let end = coordinates[line.pointCount-1].coordinate
        rows.append([end.latitude,end.longitude])
        points = rows
    }

    var detail: CommunityService.RouteDetail {
        .init(id: "offline-" + UUID().uuidString, userID: "", author: "", name: name,
              description: "", difficulty: 0, distanceKm: km, durationMin: minutes,
              whPerKm: nil, rides: 0, points: points)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file, options: [.atomic, .completeFileProtection])
    }
    static func load() -> LocalGuide? {
        guard let data = try? Data(contentsOf: file), let guide = try? JSONDecoder().decode(Self.self, from: data),
              guide.points.count > 1, guide.points.allSatisfy({ $0.count == 2 }) else { return nil }
        return guide
    }
}

struct GuideOptions: View {
    @Environment(AppState.self) private var app
    let proposed: LocalGuide?
    @State private var stored: LocalGuide?
    @State private var status = ""
    @State private var replace = false
    @State private var delete = false
    @State private var places = false
    let select: (CommunityService.Place) -> Void
    private func store() {
        guard let proposed else { return }
        do { try proposed.save(); stored = proposed; status = "Tracé et instructions enregistrés sur cet appareil." }
        catch { status = error.localizedDescription }
    }
    var body: some View {
        HStack {
            if let proposed {
                Button(L("ridePlus.guide")) { app.startRoute(proposed.detail, turns: proposed.turns) }
                Button { if stored != nil { replace = true } else { store() } } label: { Image(systemName: "arrow.down.circle") }.accessibilityLabel(L("ridePlus.saved"))
            }
            if let stored {
                Menu {
                    Button(stored.name) { app.startRoute(stored.detail, turns: stored.turns) }
                    Button("Effacer", role: .destructive) { delete = true }
                } label: { Label(L("ridePlus.offline"), systemImage: "map") }
            }
            Spacer()
            Button { places = true } label: { Image(systemName: "bolt.circle") }.accessibilityLabel(L("ridePlus.chargers"))
        }.buttonStyle(.bordered)
        .onAppear { stored = LocalGuide.load() }
        .confirmationDialog("Remplacer le tracé enregistré ?", isPresented: $replace, titleVisibility: .visible) {
            Button("Remplacer") { store() }
        }
        .confirmationDialog("Effacer le tracé local ?", isPresented: $delete, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) {
                do { try FileManager.default.removeItem(at: LocalGuide.file); stored = nil; status = "" }
                catch { status = error.localizedDescription }
            }
        }
        .sheet(isPresented: $places) {
            NavigationStack {
                let nearby = app.community.places.filter { ["plug","charger","cafecharge"].contains($0.kind) }
                List {
                    if nearby.isEmpty { Text("Aucun point de recharge chargé dans cette zone.") }
                    ForEach(nearby.sorted { distance($0) < distance($1) }) { place in
                        Button {
                            places = false
                            select(place)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(place.name)
                                if app.location.location != nil { Text(nf(distance(place)/1000, 1) + " km à vol d’oiseau").font(.caption) }
                            }
                        }
                    }
                }.navigationTitle(L("ridePlus.charging"))
            }
        }
        if proposed != nil || stored != nil {
            Text("Itinéraire piéton à vérifier. Hors ligne, seuls le tracé et les instructions sont conservés.").font(.caption2)
        }
        if !status.isEmpty { Text(status).font(.caption) }
    }
    private func distance(_ place: CommunityService.Place) -> Double {
        app.location.location?.distance(from: CLLocation(latitude: place.lat, longitude: place.lon)) ?? 0
    }
}

/// Vector trace for use without map tiles. A nil point always starts a new segment.
struct TraceDrawing {
    let path: Path
    let points: [CGPoint?]
    init(_ coordinates: [CLLocationCoordinate2D?]) {
        let map = coordinates.map { $0.map { MKMapPoint($0) } }
        let valid = map.compactMap { $0 }
        let left = valid.map(\.x).min() ?? 0
        let top = valid.map(\.y).min() ?? 0
        let width = (valid.map(\.x).max() ?? 0) - left
        let height = (valid.map(\.y).max() ?? 0) - top
        let scale = 136 / max(1, width, height)
        var line = Path()
        var connected = false
        var dots: [CGPoint?] = []
        for point in map {
            guard let point else { connected = false; dots.append(nil); continue }
            let xy = CGPoint(x: 80 + (point.x - left - width/2) * scale, y: 80 + (point.y - top - height/2) * scale)
            if connected { line.addLine(to: xy) } else { line.move(to: xy) }
            dots.append(xy)
            connected = true
        }
        points = dots
        path = line
    }
    func image(at index: Int?) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.82))
            path.stroke(Theme.cyan, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            if let index, points.indices.contains(index), let dot = points[index] {
                Circle().fill(.white).frame(width: 11, height: 11).position(dot)
            }
        }.frame(width: 160, height: 160)
    }
}

import MapKit
import SwiftUI

/// Rejeu 3D d’un trajet : la caméra inclinée suit ta roue, avec vitesse, PWM et altitude qui défilent,
/// et les moments forts (vitesse de pointe, plus gros freinage, montée la plus raide).
struct TripReplay3DView: View {
    let trip: Trip
    @State private var segments: [Range<Int>] = []
    @State private var cuts = Set<Int>()
    @State private var pts: [(t: Double, c: CLLocationCoordinate2D, speed: Double, pwm: Double, measured: Bool)] = []
    @State private var elev: [Double] = []
    @State private var pos: Double = 0          // index fractionnaire
    @State private var playing = false
    @State private var speedX: Double = 20
    @State private var camera: MapCameraPosition = .automatic
    @State private var satellite = false
    @State private var highlights: [(key: String, icon: String, index: Int, value: String)] = []

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Map(position: $camera, interactionModes: playing ? [] : .all) {
                    ForEach(segments, id: \.self) { segment in
                        MapPolyline(coordinates: pts[segment].map(\.c)).stroke(Theme.cyan.opacity(0.85), style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                    ForEach(highlights, id: \.key) { h in
                        if pts.indices.contains(h.index) {
                            Annotation("", coordinate: pts[h.index].c) { MapBadge(icon: h.icon, color: Theme.warn) }
                        }
                    }
                    if current != nil {
                        Annotation("", coordinate: smoothCoord) {
                            Circle().fill(Theme.red).frame(width: 18, height: 18).overlay(Circle().strokeBorder(.white, lineWidth: 3))
                                .shadow(color: Theme.red, radius: 8)
                        }
                    }
                }
                .mapStyle(satellite ? .imagery(elevation: .realistic) : .standard(elevation: .realistic, pointsOfInterest: .excludingAll))
                if let p = current { hud(p) }
            }
            controls
        }
        .background(Theme.ink2)
        .navigationTitle(L("rp.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .task(id: playing) {
            guard playing else { return }
            while playing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                advance(seconds: 0.033 * speedX)
            }
        }
    }

    private var current: (t: Double, c: CLLocationCoordinate2D, speed: Double, pwm: Double, measured: Bool)? {
        pts.isEmpty ? nil : pts[min(pts.count - 1, Int(pos))]
    }

    private func altitude(at i: Int) -> Double? {
        guard !elev.isEmpty, pts.count > 1 else { return nil }
        let f = Double(i) / Double(pts.count - 1) * Double(elev.count - 1)
        let a = Int(f), b = min(elev.count - 1, a + 1)
        return elev[a] + (elev[b] - elev[a]) * (f - Double(a))
    }

    private func hud(_ p: (t: Double, c: CLLocationCoordinate2D, speed: Double, pwm: Double, measured: Bool)) -> some View {
        HStack(spacing: 14) {
            KV(label: L("fol.speed"), value: nf(p.speed), unit: " km/h")
            KV(label: "PWM", value: p.measured ? nf(p.pwm) : "—", unit: " %")
            KV(label: L("rp.alt"), value: altitude(at: Int(pos)).map { nf($0) } ?? "—", unit: " m")
            KV(label: L("rp.time"), value: String(format: "%d:%02d", Int(p.t) / 60, Int(p.t) % 60))
        }
        .padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 12).padding(.top, 8)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Slider(value: Binding(get: { pos }, set: { pos = $0; follow(force: true) }), in: 0...Double(max(1, pts.count - 1)))
                .tint(Theme.red)
            HStack(spacing: 10) {
                Button { if pos >= Double(pts.count - 1) { pos = 0 }; playing.toggle() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                }
                .buttonStyle(.gyraPrimary).frame(width: 64)
                Picker("", selection: $speedX) { Text("×5").tag(5.0); Text("×20").tag(20.0); Text("×60").tag(60.0) }
                    .pickerStyle(.segmented)
                Button { satellite.toggle() } label: { Image(systemName: satellite ? "map" : "globe.europe.africa.fill").frame(width: 44, height: 44) }
                    .buttonStyle(.gyraSecondary).frame(width: 64)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(highlights, id: \.key) { h in
                        Button { playing = false; pos = Double(h.index); follow(force: true) } label: {
                            Label("\(L("rp.\(h.key)")) · \(h.value)", systemImage: h.icon).font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).frame(height: 34).background(Theme.pane2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
    }

    /// Avance dans le temps : `pos` = index + fraction entre deux points GPS, pour un glissement continu.
    private func advance(seconds: Double) {
        guard pts.count > 1 else { playing = false; return }
        var i = min(pts.count - 1, Int(pos))
        if cuts.contains(i + 1) { pos = Double(i + 1); follow(force: true); return }
        let frac = pos - Double(i)
        let tNow = (i < pts.count - 1 ? pts[i].t + (pts[i + 1].t - pts[i].t) * frac : pts[i].t) + seconds
        while i < pts.count - 1, pts[i + 1].t <= tNow { i += 1 }
        if i >= pts.count - 1 { pos = Double(pts.count - 1); playing = false; follow(force: true); return }
        let span = max(0.001, pts[i + 1].t - pts[i].t)
        pos = Double(i) + min(0.999, max(0, (tNow - pts[i].t) / span))
        follow()
    }

    /// Position interpolée entre deux points GPS.
    private var smoothCoord: CLLocationCoordinate2D {
        guard !pts.isEmpty else { return .init() }
        let i = min(pts.count - 1, Int(pos)), f = pos - Double(i)
        guard i < pts.count - 1, !cuts.contains(i + 1) else { return pts[i].c }
        let a = pts[i].c, b = pts[i + 1].c
        return .init(latitude: a.latitude + (b.latitude - a.latitude) * f, longitude: a.longitude + (b.longitude - a.longitude) * f)
    }

    /// Cap de la route ~40 m devant le point (plus stable que le point GPS suivant).
    private func aheadHeading(from c: CLLocationCoordinate2D) -> Double? {
        var j = Int(pos) + 1
        while j < pts.count - 1, RangePlanner.dist(c, pts[j].c) < 0.04 { j += 1 }
        guard j < pts.count, RangePlanner.dist(c, pts[j].c) > 0.005 else { return nil }
        return GuideCoach.bearing(c, pts[j].c)
    }

    /// Caméra verrouillée sur le point à chaque image (30 /s), SANS animation MapKit : les animations de caméra
    /// rapprochées s’annulent entre elles et la carte décrochait (le point sortait de l’écran). Le glissement vient
    /// de la position interpolée, et le cap est lissé pour éviter les à-coups dans les virages.
    @State private var smoothHeading: Double?

    private func follow(force: Bool = false) {
        guard current != nil else { return }
        let c = smoothCoord
        if let target = aheadHeading(from: c) {
            if let h = smoothHeading, !force {
                let d = (target - h + 540).truncatingRemainder(dividingBy: 360) - 180
                smoothHeading = (h + d * 0.12 + 360).truncatingRemainder(dividingBy: 360)
            } else {
                smoothHeading = target
            }
        }
        let cam = MapCamera(centerCoordinate: c, distance: 420, heading: smoothHeading ?? 0, pitch: 65)
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { camera = .camera(cam) }
    }

    private func load() async {
        let s = trip.samples
        let ranges = TripSample.sections(s)
        var offset = 0
        segments = ranges.map { range in
            defer { offset += range.count }
            return offset..<(offset + range.count)
        }
        cuts = Set(segments.dropFirst().map(\.lowerBound))
        pts = ranges.flatMap { s[$0] }.compactMap { x in
            guard let la = x.lat, let lo = x.lon else { return nil }
            return (x.t, CLLocationCoordinate2D(latitude: la, longitude: lo), x.speed, x.pwm, x.measuredPWM == true)
        }
        guard pts.count > 1 else { return }
        follow()
        // Moments forts.
        var hs: [(String, String, Int, String)] = []
        if let m = pts.indices.max(by: { pts[$0].speed < pts[$1].speed }) { hs.append(("top", "gauge.with.dots.needle.100percent", m, "\(nf(pts[m].speed)) km/h")) }
        var brake = (i: -1, v: 0.0)
        for i in 1..<pts.count {
            let dt = pts[i].t - pts[i - 1].t
            guard !cuts.contains(i), dt > 0.2, dt < 5 else { continue }
            let d = (pts[i - 1].speed - pts[i].speed) / dt
            if d > brake.v { brake = (i, d) }
        }
        if brake.i >= 0 { hs.append(("brake", "exclamationmark.octagon.fill", brake.i, "−\(nf(brake.v, 1)) km/h/s")) }
        if let m = pts.indices.filter({ pts[$0].measured }).max(by: { pts[$0].pwm < pts[$1].pwm }) { hs.append(("pwm", "bolt.fill", m, "\(nf(pts[m].pwm)) %")) }
        highlights = hs.map { (key: $0.0, icon: $0.1, index: $0.2, value: $0.3) }
        // Relief (100 points) puis montée la plus raide sur ~100 m.
        let step = max(1, pts.count / 100)
        let sample = stride(from: 0, to: pts.count, by: step).map { pts[$0].c }
        elev = await RangePlanner.elevations(sample)
        guard elev.count > 2 else { return }
        var best = (i: -1, g: 0.0)
        var j = 0
        for i in 0..<pts.count {
            while j < pts.count - 1, RangePlanner.dist(pts[i].c, pts[j].c) < 0.1 { j += 1 }
            let d = RangePlanner.dist(pts[i].c, pts[j].c) * 1000
            guard !cuts.contains(where: { $0 > i && $0 <= j }), d > 60, let a = altitude(at: i), let b = altitude(at: j) else { continue }
            let g = (b - a) / d * 100
            if g > best.g { best = (j, g) }
        }
        if best.i >= 0 { highlights.append((key: "climb", icon: "arrow.up.right", index: best.i, value: "\(nf(best.g, 1)) %")) }
    }
}

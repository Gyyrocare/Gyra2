import CoreLocation
import Foundation

/// Mode « suis-moi » : on suit le tracé laissé par le guide du groupe, avec des indications vocales
/// (tourne à gauche / à droite, distance au guide), pour ne pas se perdre.
@MainActor
final class GuideCoach {
    private(set) var guideID: UUID?
    private(set) var guideName = ""
    private var trail: [CLLocation] = []
    private var lastMe: CLLocation?
    private var lastTurn = Date.distantPast
    private var lastDistance = Date.distantPast
    private var lastLost = Date.distantPast

    var say: ((String) -> Void)?
    var isOn: Bool { guideID != nil }

    func start(_ m: ClubMember) {
        guideID = m.id; guideName = m.name; trail = []; lastMe = nil
        if let c = m.coordinate { trail.append(CLLocation(latitude: c.latitude, longitude: c.longitude)) }
        say?(L("guide.on", ["n": m.name]))
    }

    func stop() {
        guard isOn else { return }
        guideID = nil; trail = []
        say?(L("guide.off"))
    }

    /// Appelé à chaque nouvelle position du groupe ou de toi.
    func tick(me: CLLocation?, live: [ClubMember]) {
        guard let id = guideID else { return }
        guard let g = live.first(where: { $0.id == id }), let gc = g.coordinate else {
            if Date().timeIntervalSince(lastLost) > 120 { lastLost = .now; say?(L("guide.lost", ["n": guideName])) }
            return
        }
        let gl = CLLocation(latitude: gc.latitude, longitude: gc.longitude)
        if trail.last.map({ $0.distance(from: gl) > 12 }) ?? true { trail.append(gl) }
        if trail.count > 2000 { trail.removeFirst(trail.count - 2000) }
        guard let me else { return }
        defer { lastMe = me }
        // On efface le tracé déjà parcouru (points à moins de 25 m derrière toi).
        if let i = trail.firstIndex(where: { $0.distance(from: me) < 25 }) { trail.removeFirst(i) }
        let dist = me.distance(from: gl)
        if dist > 400, Date().timeIntervalSince(lastDistance) > 120 {
            lastDistance = .now
            say?(L("guide.dist", ["n": guideName, "d": dist < 1000 ? "\(Int(dist / 50) * 50) m" : String(format: "%.1f km", dist / 1000)]))
        }
        // Direction : point du tracé ~60 m devant toi, comparé à ton cap.
        guard let prev = lastMe, prev.distance(from: me) > 4,
              let target = trail.first(where: { $0.distance(from: me) > 60 }) else { return }
        let heading = Self.bearing(prev.coordinate, me.coordinate)
        var delta = Self.bearing(me.coordinate, target.coordinate) - heading
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }
        guard abs(delta) > 40, Date().timeIntervalSince(lastTurn) > 12 else { return }
        lastTurn = .now
        if abs(delta) > 140 { say?(L("guide.back")) }
        else { say?(delta < 0 ? L("guide.left") : L("guide.right")) }
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = Double.pi / 180
        let y = sin((b.longitude - a.longitude) * r) * cos(b.latitude * r)
        let x = cos(a.latitude * r) * sin(b.latitude * r) - sin(a.latitude * r) * cos(b.latitude * r) * cos((b.longitude - a.longitude) * r)
        return atan2(y, x) / r
    }
}

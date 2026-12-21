import CoreLocation
import Foundation
import Observation

/// Position, vitesse GPS, coucher du soleil et détection de tunnel.
@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation?
    private(set) var authorized = false
    /// Le GPS a décroché (tunnel) depuis plus de 8 s.
    private(set) var gpsLost = false

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var lastFix = Date()

    var gpsSpeedKmh: Double? {
        guard let l = location, l.speed >= 0, (0..<30).contains(l.horizontalAccuracy), abs(l.timestamp.timeIntervalSinceNow) < 8, !gpsLost else { return nil }
        return l.speed * 3.6
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        // Position mise en cache par iOS : la carte s’ouvre au bon endroit avant le premier repère GPS.
        if let cached = manager.location { location = cached }
    }

    /// Dernière position connue (même d’une session précédente), sinon nil.
    nonisolated static var lastKnown: CLLocationCoordinate2D? {
        let d = SharedStore.defaults
        guard d.object(forKey: "gyra.lastLat") != nil else { return nil }
        return .init(latitude: d.double(forKey: "gyra.lastLat"), longitude: d.double(forKey: "gyra.lastLon"))
    }
    @ObservationIgnored private var lastSaved = Date.distantPast

    func requestAndStart() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    /// Pendant un trajet : continue écran verrouillé.
    func setRiding(_ riding: Bool) {
        manager.allowsBackgroundLocationUpdates = riding && manager.authorizationStatus == .authorizedAlways
        manager.showsBackgroundLocationIndicator = riding
        if riding, manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
    }

    /// À appeler à chaque trame : GPS absent alors que la roue roule = tunnel.
    func tick(wheelSpeed: Double) {
        gpsLost = wheelSpeed > 5 && Date().timeIntervalSince(lastFix) > 8
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            guard let l = locations.last else { return }
            if l.horizontalAccuracy >= 0, l.horizontalAccuracy < 50 { lastFix = l.timestamp }
            location = l
            if Date().timeIntervalSince(lastSaved) > 60 {
                lastSaved = .now
                SharedStore.defaults.set(l.coordinate.latitude, forKey: "gyra.lastLat")
                SharedStore.defaults.set(l.coordinate.longitude, forKey: "gyra.lastLon")
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            authorized = [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus)
            if authorized { manager.startUpdatingLocation() }
        }
    }

    /// Le soleil est-il couché à cet endroit ? (formule NOAA simplifiée, ±5 min)
    func isNight(at date: Date = .now) -> Bool {
        guard let c = location?.coordinate else {
            let h = Calendar.current.component(.hour, from: date)
            return h >= 18 || h < 7
        }
        let (rise, set) = Sun.times(date: date, lat: c.latitude, lon: c.longitude)
        return date < rise || date > set
    }
}

enum Sun {
    static func times(date: Date, lat: Double, lon: Double) -> (Date, Date) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 1)
        let g = 2 * Double.pi / 365 * (day - 1)
        let eqtime = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g) + 0.000907 * sin(2 * g)
        let latR = lat * .pi / 180
        let ha = acos(max(-1, min(1, cos(90.833 * .pi / 180) / (cos(latR) * cos(decl)) - tan(latR) * tan(decl)))) * 180 / .pi
        let noon = 720 - 4 * lon - eqtime
        let start = cal.startOfDay(for: date)
        return (start.addingTimeInterval((noon - 4 * ha) * 60), start.addingTimeInterval((noon + 4 * ha) * 60))
    }
}

import Foundation
import CoreLocation

struct Coordinate: Codable, Hashable {
    var lat: Double
    var lon: Double
}

struct TripSample: Codable, Hashable {
    var t: Double          // secondes depuis le départ
    var speed: Double
    var pwm: Double
    var voltage: Double
    var current: Double
    var lat: Double?
    var lon: Double?
    var temperature: Double? = nil
    var battery: Double? = nil
    var altitude: Double? = nil
    var measuredPWM: Bool? = nil
    var currentKnown: Bool? = nil
    var wheelID: UUID? = nil
    var surface: Double?   // vibrations (0 lisse … 1 pavés)
}

struct RideAnalysis {
    var moving = 0.0, stopped = 0.0, uphill = 0.0, recovery = 0.0
    var sampled = 0.0
    var peakPWM: Double?, peakTemp: Double?, batteryUsed: Double?
    var hasElevation = false, hasEnergy = false
    init(_ samples: [TripSample]) {
        peakPWM = samples.filter { $0.measuredPWM == true }.map(\.pwm).max()
        peakTemp = samples.compactMap(\.temperature).max()
        if let first = samples.first?.battery, let last = samples.last?.battery { batteryUsed = first - last }
        var anchor: Double?
        for (a,b) in zip(samples, samples.dropFirst()) {
            let dt = b.t - a.t
            guard dt > 0, dt <= 3 else { anchor = nil; continue }
            sampled += dt
            if b.speed > 1 { moving += dt } else { stopped += dt }
            if b.currentKnown == true && b.speed > 1 {
                recovery += max(0, -b.voltage * b.current) * dt / 3600
                hasEnergy = true
            }
            if let h = b.altitude, let before = a.altitude, abs(h - before) < 10 {
                hasElevation = true
                let base = anchor ?? before
                if abs(h - base) >= 3 { uphill += max(0, h - base); anchor = h }
                else { anchor = base }
            } else { anchor = nil }
        }
    }
}

extension TripSample {
    var fix: CLLocation? {
        guard let lat, let lon, CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) else { return nil }
        return CLLocation(latitude: lat, longitude: lon)
    }
}

enum SharedRoutePrivacy {
    static func filtered(_ samples: [TripSample], home: Coordinate?) -> [TripSample] {
        let start = samples.lazy.compactMap(\.fix).first
        let end = samples.reversed().lazy.compactMap(\.fix).first
        var centers = [start, end].compactMap { $0 }
        if let home { centers.append(CLLocation(latitude: home.lat, longitude: home.lon)) }
        return samples.map { point in
            var safe = point
            safe.wheelID = nil
            guard let fix = point.fix, !centers.contains(where: { fix.distance(from: $0) < 250 }) else {
                safe.lat = nil; safe.lon = nil; return safe
            }
            return safe
        }
    }
}

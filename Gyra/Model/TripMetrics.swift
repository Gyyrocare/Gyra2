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
    var segmentStart: Bool? = nil
    var gpsSpeed: Double? = nil
    var cellGap: Double? = nil
    var packTemperature: Double? = nil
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
            guard b.segmentStart != true, dt > 0, dt <= 3 else { anchor = nil; continue }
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
                safe.lat = nil; safe.lon = nil; safe.gpsSpeed = nil; safe.altitude = nil; return safe
            }
            return safe
        }
    }
}

extension TripSample {
    var measuredPower: Double? { currentKnown == true && voltage > 0 ? voltage * current : nil }

    static func sections(_ samples: [TripSample]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start: Int?
        for i in samples.indices {
            let item = samples[i]
            let valid = item.lat != nil && item.lon != nil
            let gap = i > 0 && item.t - samples[i - 1].t > 3
            if !valid || gap || item.segmentStart == true {
                if let first = start, i - first > 1 { ranges.append(first..<i) }
                start = nil
            }
            if valid && start == nil { start = i }
        }
        if let first = start, samples.count - first > 1 { ranges.append(first..<samples.count) }
        return ranges
    }
}

struct RideBreakdown {
    struct Band {
        var seconds = 0.0
        var distance = 0.0
        var measuredKm = 0.0
        var wh = 0.0
        var netPerKm: Double? { measuredKm >= 0.05 && measuredKm >= distance * 0.9 ? wh / measuredKm : nil }
    }
    var bands = Array(repeating: Band(), count: 5)
    var gaps = 0
    var lostSeconds = 0.0
    var gpsKm = 0.0
    var wheelKm = 0.0
    var electricalPeak: Double?
    var brakingPeak: Double?
    var maxGap: Double?
    var hottest: Double?

    init(_ points: [TripSample]) {
        maxGap = points.compactMap(\.cellGap).max()
        hottest = points.compactMap(\.packTemperature).max()
        for (a, b) in zip(points, points.dropFirst()) {
            let dt = b.t - a.t
            guard dt > 0 else { continue }
            guard dt <= 3, b.segmentStart != true else { gaps += 1; lostSeconds += dt; continue }
            guard b.speed.isFinite, b.speed > 1 else { continue }
            let km = b.speed * dt / 3600
            let i = Int(min(4, b.speed / 10))
            bands[i].seconds += dt
            bands[i].distance += km
            if let gps = b.gpsSpeed, gps >= 0 {
                gpsKm += gps * dt / 3600
                wheelKm += km
            }
            if let watts = b.measuredPower {
                bands[i].measuredKm += km
                bands[i].wh += watts * dt / 3600
                if watts > 0 { electricalPeak = max(electricalPeak ?? 0, watts) }
                if watts < 0 { brakingPeak = max(brakingPeak ?? 0, -watts) }
            }
        }
    }
}

/// Projection sur une polyligne GPS. La progression précédente départage les
/// croisements et le début d’une boucle de sa fin.
struct RidePath {
    struct Position {
        let index: Int
        let along: Double
        let offset: Double
        let remaining: Double
    }
    let points: [CLLocationCoordinate2D]
    private let distances: [Double]
    let km: Double

    init(_ raw: [CLLocationCoordinate2D], length: Double? = nil) {
        let valid = raw.filter { CLLocationCoordinate2DIsValid($0) }
        var totals = [0.0]
        for (a, b) in zip(valid, valid.dropFirst()) {
            let from = CLLocation(latitude: a.latitude, longitude: a.longitude)
            let to = CLLocation(latitude: b.latitude, longitude: b.longitude)
            totals.append(totals.last! + from.distance(from: to) / 1000)
        }
        let total = totals.last ?? 0
        let target = length.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? total
        points = valid
        distances = total > 0 ? totals.map { $0 / total * target } : totals
        km = target
    }

    func position(_ fix: CLLocationCoordinate2D, previous: Double = 0, near index: Int? = nil) -> Position? {
        guard points.count > 1, CLLocationCoordinate2DIsValid(fix) else { return nil }
        let xScale = 111.32 * cos(fix.latitude * .pi / 180)
        var best: Position?
        var bestScore = Double.infinity
        let first = index.map { max(1, $0 - 20) } ?? 1
        let end = index.map { min(points.count, $0 + 121) } ?? points.count
        guard first < end else { return nil }
        for i in first..<end {
            let a = points[i-1], b = points[i]
            let x = (a.longitude - fix.longitude) * xScale
            let y = (a.latitude - fix.latitude) * 111.32
            let dx = (b.longitude - a.longitude) * xScale
            let dy = (b.latitude - a.latitude) * 111.32
            let norm = dx * dx + dy * dy
            guard norm > 1e-14 else { continue }
            let t = min(1, max(0, -(x * dx + y * dy) / norm))
            let off = hypot(x + t * dx, y + t * dy)
            let along = distances[i-1] + t * (distances[i] - distances[i-1])
            let score = off + min(0.03, abs(along - previous) * 0.02)
            if score < bestScore {
                bestScore = score
                best = Position(index: t < 0.5 ? i - 1 : i, along: along, offset: off, remaining: max(0, km - along))
            }
        }
        if index != nil, (best?.offset ?? .infinity) > 0.06 {
            return position(fix, previous: previous)
        }
        return best
    }
}

struct GPSNoticeState {
    enum Event { case lost, restored }
    private var missingSince: Date?
    private var restoredSince: Date?
    private var notified = false

    mutating func update(at time: Date, moving: Bool, valid: Bool) -> Event? {
        if valid {
            missingSince = nil
            guard notified else { return nil }
            if restoredSince == nil { restoredSince = time }
            if let restoredSince, time.timeIntervalSince(restoredSince) >= 2 {
                self = GPSNoticeState()
                return .restored
            }
        } else {
            restoredSince = nil
            guard moving else { missingSince = nil; return nil }
            if missingSince == nil { missingSince = time }
            if !notified, let missingSince, time.timeIntervalSince(missingSince) >= 5 {
                notified = true
                return .lost
            }
        }
        return nil
    }
}

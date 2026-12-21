import Foundation
import CoreLocation

let old = Data(#"{"t":0,"speed":15,"pwm":96,"voltage":80,"current":1}"#.utf8)
let legacy = try JSONDecoder().decode(TripSample.self, from: old)
precondition(RideAnalysis([legacy]).peakPWM == nil)
let wheel = UUID()
var samples = [TripSample]()
for (index, latitude) in [50.0, 50.001, 50.005, 50.01, 50.015, 50.02].enumerated() {
    var point = legacy
    point.lat = latitude
    point.lon = 4
    point.t = index < 3 ? Double(index) : Double(index + 10)
    point.speed = index == 1 ? 0 : 20
    point.measuredPWM = index != 0
    point.pwm = index == 0 ? 99 : 72
    point.wheelID = wheel
    samples.append(point)
}
let analysis = RideAnalysis(samples)
precondition(analysis.stopped == 1 && analysis.moving == 3 && analysis.peakPWM == 72)
let safe = SharedRoutePrivacy.filtered(samples, home: Coordinate(lat: 50.01, lon: 4))
precondition(safe.compactMap(\.lat) == [50.005, 50.015])
precondition(safe.allSatisfy { $0.wheelID == nil })
precondition(samples.first?.wheelID == wheel && samples.first?.lat == 50)
precondition(SharedRoutePrivacy.filtered([], home: nil).isEmpty)
print("PASS trip metrics, legacy samples and route masking")

let suite = "gyra.tests." + UUID().uuidString
let storage = UserDefaults(suiteName: suite)!
defer { storage.removePersistentDomain(forName: suite) }
let monitor = RideMonitor(defaults: storage)
let zero = Date(timeIntervalSince1970: 123000)
for i in 0...60 {
    monitor.ingest(wheel: wheel, at: zero.addingTimeInterval(Double(i)), percent: 40, chargingWatts: 600, price: 0.3)
}
monitor.finish()
let restored = RideMonitor(defaults: storage)
precondition(restored.history.count == 1 && abs(restored.history[0].energy - 10) < 0.0001)
precondition(abs(restored.history[0].cost - 0.003) < 0.00001)
monitor.arm(wheel)
precondition(!monitor.moved(wheel, speed: 4, at: zero))
precondition(!monitor.moved(wheel, speed: 4, at: zero.addingTimeInterval(6)))
precondition(!monitor.moved(wheel, speed: 4, at: zero.addingTimeInterval(7)))
precondition(monitor.moved(wheel, speed: 4, at: zero.addingTimeInterval(9)))
precondition(monitor.armed == nil)
print("PASS local charging history and movement continuity")

do {
    var rows = samples
    for i in rows.indices {
        rows[i].t = Double(i)
        rows[i].speed = 36
        rows[i].gpsSpeed = 35
        rows[i].currentKnown = true
        rows[i].cellGap = Double(i)
        rows[i].packTemperature = 34
        rows[i].altitude = 80
    }
    rows[3].segmentStart = true
    rows[4].current = -2
    let report = RideBreakdown(rows)
    precondition(report.gaps == 1 && report.lostSeconds == 1)
    precondition(report.brakingPeak == 160 && report.electricalPeak == 80)
    precondition(report.maxGap == 5 && report.hottest == 34)
    precondition(report.bands[3].seconds == 4 && report.bands[3].netPerKm == nil)
    precondition(TripSample.sections(rows) == [0..<3, 3..<6])
    precondition(RideAnalysis(rows).moving == 4)
    let masked = SharedRoutePrivacy.filtered(rows, home: nil)
    precondition(masked[0].gpsSpeed == nil && masked[0].altitude == nil)
    precondition(masked[2].gpsSpeed == 35 && masked[2].altitude == 80)
    print("PASS recording sections, BMS, electrical peaks, GPS masking")
}

do {
    let a = CLLocationCoordinate2D(latitude: 50, longitude: 4)
    let b = CLLocationCoordinate2D(latitude: 50.01, longitude: 4)
    let c = CLLocationCoordinate2D(latitude: 50.01, longitude: 4.01)
    let loop = RidePath([a,b,c,a])
    let start = loop.position(a)!
    let end = loop.position(a, previous: loop.km - 0.1)!
    precondition(start.remaining > 2 && end.remaining < 0.001)
    let line = RidePath([a,a,b], length: 1.4)
    let point = line.position(.init(latitude: 50.005, longitude: 4.001))!
    precondition(abs(point.remaining - 0.7) < 0.001)
    precondition(point.offset > 0.06 && point.offset < 0.08)
    precondition(RidePath([a,a]).position(a) == nil)
    precondition(RidePath([]).position(a) == nil)
    print("PASS route projection, loop start/end, offsets and missing geometry")
}

do {
    var gps = GPSNoticeState()
    let base = Date(timeIntervalSince1970: 1)
    func feedGPS(_ sec: Double, _ moving: Bool, _ valid: Bool) -> GPSNoticeState.Event? {
        gps.update(at: base.addingTimeInterval(sec), moving: moving, valid: valid)
    }
    precondition(feedGPS(0, true, false) == nil)
    precondition(feedGPS(4, false, false) == nil)
    precondition(feedGPS(6, true, false) == nil)
    precondition(feedGPS(11, true, false) == .lost)
    precondition(feedGPS(12, false, false) == nil)
    precondition(feedGPS(13, true, false) == nil)
    precondition(feedGPS(14, true, true) == nil)
    precondition(feedGPS(15, true, false) == nil)
    precondition(feedGPS(16, true, true) == nil)
    precondition(feedGPS(18, true, true) == .restored)
    print("PASS GPS notices and stop without a false restoration")
}

do {
    let start = Date(timeIntervalSinceReferenceDate: 100)
    let row = ChargeEntry(wheel: UUID(), start: start, end: start.addingTimeInterval(120),
                          initial: 10, final: 11, energy: 20, price: 0.3)
    precondition(row.fraction(in: DateInterval(start: start, duration: 30)) == 0.25)
    precondition(row.fraction(in: DateInterval(start: start.addingTimeInterval(30), duration: 100)) == 0.75)
    precondition(row.fraction(in: DateInterval(start: row.end, duration: 60)) == 0)
}

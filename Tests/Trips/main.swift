import Foundation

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

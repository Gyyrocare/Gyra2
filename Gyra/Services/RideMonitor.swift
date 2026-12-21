import Foundation
import Observation

struct ChargeEntry: Codable, Identifiable {
    var id = UUID()
    let wheel: UUID
    let start: Date
    var end: Date
    let initial: Double
    var final: Double
    var energy = 0.0
    var peak = 0.0
    let price: Double
    var cost: Double { energy / 1000 * price }

    func fraction(in period: DateInterval) -> Double {
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return 0 }
        let seconds = min(end, period.end).timeIntervalSince(max(start, period.start))
        return max(0, seconds) / duration
    }
}

@Observable final class RideMonitor {
    private static let key = "gyra.charge.history.1"
    private(set) var history: [ChargeEntry] = []
    private(set) var active: ChargeEntry?
    private var watts = 0.0
    private var saved = Date.distantPast
    private(set) var armed: UUID?
    private var motion: Date?
    private var lastMotion: Date?

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let rows = try? JSONDecoder().decode([ChargeEntry].self, from: data) { history = rows }
    }

    func arm(_ wheel: UUID?) {
        armed = wheel
        motion = nil
        lastMotion = nil
    }

    func moved(_ wheel: UUID, speed: Double, at time: Date) -> Bool {
        guard armed == wheel, speed > 2 else { motion = nil; return false }
        if let lastMotion, !(0...2).contains(time.timeIntervalSince(lastMotion)) { motion = nil }
        lastMotion = time
        if motion == nil { motion = time }
        guard let motion, time.timeIntervalSince(motion) >= 3 else { return false }
        arm(nil)
        return true
    }

    func ingest(wheel: UUID, at time: Date, percent: Double, chargingWatts: Double, price: Double) {
        if let row = active, row.wheel != wheel || !(0...5).contains(time.timeIntervalSince(row.end)) { finish() }
        guard chargingWatts > 0 else { finish(); return }
        var row = active ?? ChargeEntry(wheel: wheel, start: time, end: time, initial: percent, final: percent, price: max(0, price))
        row.energy += (watts + chargingWatts) / 2 * time.timeIntervalSince(row.end) / 3600
        row.end = time
        row.peak = max(row.peak, chargingWatts)
        row.final = percent
        watts = chargingWatts
        active = row
        if time.timeIntervalSince(saved) >= 60 { persist() }
    }

    private func persist() {
        guard let row = active, row.end.timeIntervalSince(row.start) >= 30 else { return }
        saved = row.end
        if history.first?.id == row.id { history[0] = row } else { history.insert(row, at: 0) }
        history = Array(history.prefix(2000))
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.key) }
    }

    func finish() {
        guard active != nil else { return }
        persist()
        active = nil
        watts = 0
    }
}

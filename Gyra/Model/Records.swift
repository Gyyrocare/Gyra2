import Foundation
import SwiftData


@Model
final class Trip {
    var id: UUID
    var start: Date
    var end: Date
    var name: String
    var wheelName: String
    var distanceKm: Double
    var avgSpeed: Double
    var maxSpeed: Double
    var whPerKm: Double
    var score: Int
    var tips: [String]
    var tags: [String]
    @Attribute(.externalStorage) var samplesData: Data

    init(start: Date, end: Date, name: String, wheelName: String, distanceKm: Double, avgSpeed: Double,
         maxSpeed: Double, whPerKm: Double, score: Int, tips: [String], tags: [String], samples: [TripSample]) {
        self.id = UUID()
        self.start = start; self.end = end; self.name = name; self.wheelName = wheelName
        self.distanceKm = distanceKm; self.avgSpeed = avgSpeed; self.maxSpeed = maxSpeed
        self.whPerKm = whPerKm; self.score = score; self.tips = tips; self.tags = tags
        self.samplesData = (try? JSONEncoder().encode(samples)) ?? Data()
    }

    var samples: [TripSample] { (try? JSONDecoder().decode([TripSample].self, from: samplesData)) ?? [] }
    var minutes: Double { end.timeIntervalSince(start) / 60 }
}

enum IncidentCause: String, Codable, CaseIterable {
    case obstacle, overload, voltage, overheat, cutoff, signalLoss, unknown
}

@Model
final class Incident {
    var id: UUID
    var date: Date
    var causeRaw: String
    var latitude: Double?
    var longitude: Double?
    var speed: Double
    var pwm: Double
    var shockG: Double
    /// 60 s avant et 10 s après, à 10 Hz : [vitesse, pwm, accélération].
    @Attribute(.externalStorage) var windowData: Data

    init(date: Date, cause: IncidentCause, latitude: Double?, longitude: Double?, speed: Double, pwm: Double, shockG: Double, window: [[Double]]) {
        self.id = UUID(); self.date = date; self.causeRaw = cause.rawValue
        self.latitude = latitude; self.longitude = longitude
        self.speed = speed; self.pwm = pwm; self.shockG = shockG
        self.windowData = (try? JSONEncoder().encode(window)) ?? Data()
    }
    var cause: IncidentCause { IncidentCause(rawValue: causeRaw) ?? .unknown }
    var window: [[Double]] { (try? JSONDecoder().decode([[Double]].self, from: windowData)) ?? [] }
}

@Model
final class UnlockEvent {
    var date: Date
    var source: String          // "external", "wheel", "helmet"
    var attemptedLimit: Double
    var restoredLimit: Double
    init(date: Date = .now, source: String, attemptedLimit: Double, restoredLimit: Double) {
        self.date = date; self.source = source; self.attemptedLimit = attemptedLimit; self.restoredLimit = restoredLimit
    }
}

@Model
final class HazardReport {
    var date: Date
    var latitude: Double
    var longitude: Double
    var kind: String            // "shock", "reported", "cobbles"
    init(date: Date = .now, latitude: Double, longitude: Double, kind: String) {
        self.date = date; self.latitude = latitude; self.longitude = longitude; self.kind = kind
    }
}

@Model
final class MaintenanceRecord {
    var key: String
    var dueKm: Double
    var doneDate: Date?
    init(key: String, dueKm: Double, doneDate: Date? = nil) { self.key = key; self.dueKm = dueKm; self.doneDate = doneDate }
}

/// Historique mensuel de la résistance interne et de la consommation de référence.
@Model
final class BatteryHealthPoint {
    var date: Date
    var internalResistance: Double  // mΩ (pack)
    var whPerKmAt20: Double
    var capacityWh: Double
    init(date: Date, internalResistance: Double, whPerKmAt20: Double, capacityWh: Double) {
        self.date = date; self.internalResistance = internalResistance; self.whPerKmAt20 = whPerKmAt20; self.capacityWh = capacityWh
    }
}

import Foundation

/// Vrai pourcentage de batterie : énergie réellement consommée (il ne plonge plus en côte),
/// capacité du pack apprise toute seule, résistance interne et autonomie prédite.
@MainActor
final class BatteryModel {
    private(set) var truePercent: Double = 0
    private(set) var capacityWh: Double = 2700
    private(set) var internalResistance: Double = 0       // mΩ, pack
    private(set) var whPerKm: Double = 20
    private(set) var cellGapMV: Double = 0

    private var energyLeftWh: Double = 0
    private(set) var anchored = false
    private var anchorVoltPercent: Double = 0
    private var energySinceAnchor: Double = 0
    private var lastSample: (date: Date, v: Double, i: Double)?
    private var irSamples: [Double] = []
    private var consumption: [(km: Double, wh: Double)] = []
    private var integratedKm = 0.0
    private var lastKm: Double?
    private var whSinceKm: Double = 0
    private var restStart: Date?

    private(set) var hasObservedConsumption = false
    private(set) var provisionalConsumption = false
    private var reserve = 0.05
    private var previousMeasured: Bool?

    func reset(capacityWh: Double, seed: Double? = nil) {
        energyLeftWh = 0
        hasObservedConsumption = false
        previousMeasured = nil
        provisionalConsumption = false
        self.capacityWh = capacityWh
        truePercent = 0
        internalResistance = 0
        cellGapMV = 0
        whPerKm = seed.flatMap { (8...120).contains($0) ? $0 : nil } ?? 20
        lastSample = nil
        irSamples = []
        whSinceKm = 0
        restStart = nil
        integratedKm = 0
        anchored = false
        consumption = []
        lastKm = nil
    }

    func ingest(_ t: Telemetry, wheel: KnownWheel, measured: Bool) {
        guard t.voltage > 0 else { return }
        let now = t.timestamp
        reserve = Double(min(30, max(0, wheel.rangeReserve ?? 5))) / 100
        let vPct = t.reportedBatteryPercent.flatMap { (0...100).contains($0) ? Double($0) : nil } ?? wheel.voltagePercent(t.voltage)
        let dt = lastSample.map { now.timeIntervalSince($0.date) } ?? 0

        if dt >= 2 || dt < 0 || previousMeasured != measured {
            lastSample = nil
            restStart = nil; anchored = false; lastKm = nil; whSinceKm = 0
        }
        previousMeasured = measured
        if !anchored, t.voltage > 0 {
            energyLeftWh = capacityWh * vPct / 100
            anchorVoltPercent = vPct
            energySinceAnchor = 0
            anchored = true
        }

        // Intégration de l’énergie (la charge fait remonter).
        if !measured {
            let blend = 1 - exp(-max(0, dt) / 15)
            energyLeftWh += (capacityWh * vPct / 100 - energyLeftWh) * blend
        } else if lastSample != nil, dt > 0, dt < 2 {
            if t.speed >= 1 { integratedKm += t.speed * dt / 3600 }
            let wh = t.power * dt / 3600
            energyLeftWh = max(0, min(capacityWh, energyLeftWh - wh))
            energySinceAnchor += wh
            if t.speed >= 1 { whSinceKm += max(0, wh) }
        }

        // Au repos (courant faible pendant 30 s) : recalage doux sur la tension, et apprentissage de la capacité.
        if measured, abs(t.current) < 1.5, t.speed < 0.5 {
            if restStart == nil { restStart = now }
            if let r = restStart, now.timeIntervalSince(r) > 30 {
                let drop = anchorVoltPercent - vPct
                if !t.currentEstimated, drop > 20, energySinceAnchor > 50 {
                    let learned = energySinceAnchor / (drop / 100)
                    if learned > capacityWh * 0.6, learned < capacityWh * 1.4 { capacityWh = capacityWh * 0.9 + learned * 0.1 }
                    anchorVoltPercent = vPct
                    energySinceAnchor = 0
                }
                let weight = 1 - exp(-max(0, dt) / 10)
                energyLeftWh += (capacityWh * vPct / 100 - energyLeftWh) * weight
            }
        } else {
            restStart = nil
        }

        // Résistance interne : ΔV / ΔI sur un changement rapide de courant.
        if measured, !t.currentEstimated, let last = lastSample, dt > 0, dt < 0.5 {
            let di = t.current - last.i, dv = last.v - t.voltage
            if di > 10, dv > 0 {
                irSamples.append(dv / di * 1000)
                if irSamples.count > 200 { irSamples.removeFirst() }
                internalResistance = irSamples.sorted()[irSamples.count / 2]
            }
        }
        lastSample = (now, t.voltage, t.current)

        // Consommation glissante sur les 5 derniers km.
        // Même horloge pour l’énergie et la distance, y compris si le compteur
        // constructeur reste figé, se remet à zéro ou déborde.
        let odometer = integratedKm
        if let lastKm, odometer < lastKm { self.lastKm = nil; whSinceKm = 0 }
        if let lk = lastKm {
            if odometer - lk >= 0.25 {
                if measured, odometer - lk <= 1, whSinceKm > 0 { consumption.append((odometer - lk, whSinceKm)) }
                if consumption.count > 20 { consumption.removeFirst() }
                lastKm = odometer; whSinceKm = 0
                let km = consumption.reduce(0) { $0 + $1.km }, wh = consumption.reduce(0) { $0 + $1.wh }
                if km >= 0.5 {
                    whPerKm = max(8, min(120, wh / km))
                    hasObservedConsumption = true
                    provisionalConsumption = false
                }
            }
        } else { lastKm = odometer }

        cellGapMV = t.maximumCellGap ?? 0
        energyLeftWh = max(0, min(capacityWh, energyLeftWh))
        truePercent = capacityWh > 0 ? energyLeftWh / capacityWh * 100 : vPct
    }

    /// Le courant calculé depuis le PWM sert seulement à la projection en cours.
    func projectEstimatedCurrent(_ ride: RideEnergy) {
        guard !hasObservedConsumption, ride.estimated, ride.coverage >= 90,
              ride.coveredKm >= 0.5, ride.drawn > 0 else { return }
        whPerKm = min(120, max(8, ride.drawn / ride.coveredKm))
        provisionalConsumption = true
    }

    /// Autonomie restante, corrigée par le froid et la charge embarquée.
    func rangeKm(temperature: Double, extraKg: Double, rain: Bool) -> Double {
        var perKm = whPerKm
        if temperature < 5 { perKm *= 1.12 }
        perKm += extraKg * 0.35
        if rain { perKm *= 1.08 }
        return max(0, (energyLeftWh - capacityWh * reserve) / perKm)
    }

    /// Pourcentage à l’arrivée pour une distance donnée, et vitesse économe conseillée.
    func reach(distanceKm: Double, extraKg: Double) -> (arrivalPercent: Double, ecoSpeed: Double?) {
        let need = distanceKm * (whPerKm + extraKg * 0.35) * 1.1
        let arrival = (energyLeftWh - need) / max(1, capacityWh) * 100
        if arrival >= 30 { return (arrival, nil) }
        let eco = max(15, min(24, 25 - (30 - arrival) / 2))
        return (arrival, eco)
    }
}

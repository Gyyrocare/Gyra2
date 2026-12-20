import CoreLocation
import Foundation
import Observation

/// Enregistrement automatique des trajets, score de conduite et boîte noire.
@MainActor
@Observable
final class TripRecorder {
    private(set) var isRecording = false
    private(set) var liveScore = 100
    private(set) var startDate: Date?
    private(set) var distanceKm: Double = 0

    private(set) var paused = false
    @ObservationIgnored private var nextSegment = false
    @ObservationIgnored private var heldUntilStop = false
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var samples: [TripSample] = []
    @ObservationIgnored private var lastSampleAt = Date.distantPast
    @ObservationIgnored private var lastLocation: CLLocation?
    @ObservationIgnored private var gpsKm = 0.0
    @ObservationIgnored private var movingSince: Date?
    @ObservationIgnored private var stoppedSince: Date?
    @ObservationIgnored private var hardBrakes = 0
    @ObservationIgnored private var pwmHighSeconds = 0.0
    @ObservationIgnored private var lastSpeed: (Date, Double)?
    @ObservationIgnored private var energyWh = 0.0

    /// 70 s à 10 Hz : [vitesse, pwm, accélération].
    @ObservationIgnored private var ring: [[Double]] = []
    @ObservationIgnored private var pendingIncident: (date: Date, cause: IncidentCause, speed: Double, pwm: Double, g: Double, loc: CLLocation?, framesAfter: Int)?

    @ObservationIgnored var onRecordingEnded: (() -> Void)?
    @ObservationIgnored var onTripFinished: ((Trip) -> Void)?
    @ObservationIgnored var onIncident: ((Incident) -> Void)?

    func ingest(_ t: Telemetry, location: CLLocation?, wheelName: String, accelG: Double,
                battery: Double?, pwmKnown: Bool, estimated: Bool, currentKnown: Bool, wheelID: UUID) {
        let now = t.timestamp
        // Boîte noire : anneau 10 Hz.
        let measured = pwmKnown && !estimated
        ring.append([t.speed, measured ? t.pwm : 0, accelG, now.timeIntervalSince1970, t.voltage, t.current, measured ? 1 : 0, currentKnown ? 1 : 0])
        let first = (pendingIncident?.date ?? now).addingTimeInterval(-60).timeIntervalSince1970
        while let row = ring.first, row[3] < first || ring.count > 3500 { ring.removeFirst() }
        if var p = pendingIncident {
            p.framesAfter += 1
            pendingIncident = p
            if now.timeIntervalSince(p.date) >= 10 { finishIncident() }
        }

        let prefs = UserDefaults.standard
        if let previous = lastTick, now.timeIntervalSince(previous) >= 2 {
            movingSince = nil; stoppedSince = nil
            lastLocation = nil; lastSpeed = nil
            nextSegment = isRecording
        }
        lastTick = now
        if heldUntilStop {
            if t.speed <= 1 { heldUntilStop = false }
            return
        }
        if paused { return }
        if !isRecording && prefs.bool(forKey: "trip.manualOnly") { movingSince = nil; return }
        let delay = max(0, prefs.object(forKey: "trip.stopMinutes") as? Int ?? 3)

        if t.speed > 3 {
            stoppedSince = nil
            if movingSince == nil { movingSince = now }
            if !isRecording, let m = movingSince, now.timeIntervalSince(m) > 5 { begin(t) }
        } else {
            movingSince = nil
            if isRecording {
                if stoppedSince == nil { stoppedSince = now }
                if delay > 0, let s = stoppedSince, now.timeIntervalSince(s) >= Double(delay * 60) { finish(wheelName: wheelName) }
            }
        }
        guard isRecording else { return }

        // Score : freinages forts et temps passé au-dessus de 80 % de PWM.
        if let last = lastSpeed {
            let (d, v) = last
            let dt = now.timeIntervalSince(d)
            // Après une coupure Bluetooth, on ne compte pas le trou (dt trop grand).
            if dt > 0, dt < 2 {
                if (v - t.speed) / dt > 9 { hardBrakes += 1 }
                if measured && t.pwm > 80 { pwmHighSeconds += dt }
                if currentKnown { energyWh += max(0, t.power) * dt / 3600 }
                // Distance intégrée depuis la vitesse de la roue : marche pour toutes les marques,
                // même celles qui ne renvoient pas de compteur de trajet (InMotion V2), et survit à une reconnexion.
                distanceKm += (v + t.speed) / 2 * dt / 3600
            }
        }
        lastSpeed = (now, t.speed)
        liveScore = max(40, 100 - hardBrakes * 3 - Int(pwmHighSeconds / 4))
        // Distance GPS en secours (roue qui renvoie une vitesse nulle ou absente).
        if let loc = location, abs(loc.timestamp.timeIntervalSince(now)) < 6, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 30 {
            if let prev = lastLocation {
                let d = loc.distance(from: prev)
                if d > 3, d < 200 { gpsKm += d / 1000; lastLocation = loc }
            } else { lastLocation = loc }
        }

        if now.timeIntervalSince(lastSampleAt) >= 1 {
            let fix = location.flatMap { loc -> CLLocation? in
                guard (0...30).contains(loc.horizontalAccuracy), abs(loc.timestamp.timeIntervalSince(now)) < 6 else { return nil }
                return loc
            }
            lastSampleAt = now
            samples.append(TripSample(t: now.timeIntervalSince(startDate ?? now), speed: t.speed, pwm: t.pwm,
                                      voltage: t.voltage, current: t.current,
                                      lat: fix?.coordinate.latitude, lon: fix?.coordinate.longitude,
                                      temperature: t.temperature, battery: battery,
                                      altitude: fix.flatMap { (0...10).contains($0.verticalAccuracy) ? $0.altitude : nil },
                                      measuredPWM: measured, currentKnown: currentKnown, wheelID: wheelID,
                                      segmentStart: nextSegment ? true : nil,
                                      gpsSpeed: fix.flatMap { $0.speed >= 0 ? $0.speed * 3.6 : nil },
                                      cellGap: t.maximumCellGap,
                                      packTemperature: t.packTemperatures.values.flatMap { $0 }.max(), surface: nil))
            nextSegment = false
        }
    }

    /// Déclenche l’enregistrement d’un incident (60 s avant, 10 s après).
    func markIncident(cause: IncidentCause, speed: Double, pwm: Double, g: Double, location: CLLocation?) {
        guard pendingIncident == nil else { return }
        pendingIncident = (.now, cause, speed, pwm, g, location, 0)
    }

    /// Cause probable d’après les 10 dernières secondes.
    func probableCause(t: Telemetry, cells: Int, lostLink: Bool) -> IncidentCause {
        if lostLink { return .signalLoss }
        let recent = ring.filter { t.timestamp.timeIntervalSince1970 - $0[3] <= 10 }
        let peakPWM = recent.map { $0[1] }.max() ?? 0
        if peakPWM > 88 { return .overload }
        if t.temperature > 75 { return .overheat }
        if cells > 0, t.voltage > 0, t.voltage / Double(cells) < 3.35 { return .voltage }
        return .unknown
    }

    func interrupt() {
        finishIncident()
        nextSegment = isRecording; heldUntilStop = false; lastTick = nil
        ring.removeAll()
        lastLocation = nil
        lastSpeed = nil
        movingSince = nil
        stoppedSince = nil
    }

    func manualStart(_ t: Telemetry) {
        guard !isRecording else { return }
        movingSince = t.timestamp
        begin(t)
    }

    func setPaused(_ value: Bool) {
        guard isRecording, paused != value else { return }
        paused = value
        nextSegment = true
        lastSpeed = nil; lastLocation = nil
        movingSince = nil; stoppedSince = nil
    }

    private func begin(_ t: Telemetry) {
        heldUntilStop = false; paused = false; nextSegment = false
        lastSampleAt = .distantPast; lastSpeed = nil
        isRecording = true
        startDate = movingSince ?? t.timestamp.addingTimeInterval(-5)     // le trajet a commencé 5 s avant la détection
        samples = []; hardBrakes = 0; pwmHighSeconds = 0; energyWh = 0; liveScore = 100
        distanceKm = 0; gpsKm = 0; lastLocation = nil; stoppedSince = nil
    }

    /// Termine le trajet : après 3 min à l’arrêt, ou quand la roue reste éteinte (voir AppState.disconnected).
    func finish(wheelName: String, manual: Bool = false) {
        guard isRecording, let start = startDate else { return }
        isRecording = false
        heldUntilStop = manual && (lastSpeed?.1 ?? 0) > 1
        paused = false
        lastSpeed = nil; movingSince = nil; stoppedSince = nil
        if distanceKm < 0.05, gpsKm > distanceKm { distanceKm = gpsKm }
        defer { onRecordingEnded?() }
        let minimum = UserDefaults.standard.object(forKey: "gyra.minimumTrip") as? Double ?? 200
        guard distanceKm > 0, manual || distanceKm * 1000 >= minimum else { return }
        // Fin du trajet = dernier moment où l’on roulait (pas l’attente à l’arrêt).
        let lastMoving = samples.last(where: { $0.speed > 1 }).map { start.addingTimeInterval($0.t) }
        let end = max(start.addingTimeInterval(1), lastMoving ?? Date())
        if let index = samples.lastIndex(where: { $0.speed > 1 }) {
            samples.removeSubrange((index + 1)..<samples.count)
        }
        let minutes = end.timeIntervalSince(start) / 60
        let avg = minutes > 0 ? distanceKm / (minutes / 60) : 0
        var tips: [String] = []
        if hardBrakes >= 2 { tips.append("tip.brake") }
        if pwmHighSeconds > 3 { tips.append("tip.pwm") }
        if tips.isEmpty { tips = ["tip.smooth", "tip.keep"] }
        let hour = Calendar.current.component(.hour, from: start)
        var tags: [String] = []
        if hour >= 21 || hour < 6 { tags.append("night") }
        let trip = Trip(start: start, end: end, name: L("trip.auto", ["h": clockString(start)]), wheelName: wheelName,
                        distanceKm: distanceKm, avgSpeed: avg, maxSpeed: samples.map(\.speed).max() ?? 0,
                        whPerKm: distanceKm > 0 ? energyWh / distanceKm : 0, score: liveScore, tips: tips, tags: tags, samples: samples)
        onTripFinished?(trip)
    }

    private func finishIncident() {
        guard let p = pendingIncident else { return }
        pendingIncident = nil
        let frames = ring.map { row -> [Double] in
            var frame = row
            frame[3] -= p.date.timeIntervalSince1970
            return frame
        }
        let incident = Incident(date: p.date, cause: p.cause, latitude: p.loc?.coordinate.latitude, longitude: p.loc?.coordinate.longitude,
                                speed: p.speed, pwm: p.pwm, shockG: p.g, window: frames)
        onIncident?(incident)
    }

    /// « Et si j’avais roulé à X km/h ? » : estimation simple (traînée ∝ v²).
    static func whatIf(trip: Trip, speed: Double) -> (extraMinutes: Double, energySavedPct: Double, extraRangeKm: Double) {
        guard trip.avgSpeed > 0 else { return (0, 0, 0) }
        let cruise = max(trip.avgSpeed, trip.maxSpeed * 0.9)
        guard speed < cruise else { return (0, 0, 0) }
        let ratio = speed / max(1, cruise)
        let extra = trip.minutes * (1 / max(0.5, ratio) - 1) * 0.6
        let saved = (1 - (0.45 + 0.55 * ratio * ratio)) * 100
        return (extra, saved, trip.distanceKm * saved / 100 * 3)
    }
}

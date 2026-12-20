import Foundation

/// Roue simulée (mode démo et Simulateur Xcode) : même scénario urbain que le prototype web.
/// Elle respecte la limite envoyée, et on peut la « débrider » pour tester le rebridage.
final class SimulatedWheel {
    var cells = 36
    var capacityWh = 2700.0
    var kmhPerVolt = 0.62
    var percent = 72.0
    var limit = 25.0
    var lightOn = false
    var pedals = PedalMode.medium

    private var speed = 0.0, current = 0.0, temperature = 34.0
    private var trip = 2.4, total = 3184.0
    private var segment = 0, segmentTime = 0.0
    private(set) var climb = 0.0
    private(set) var charging = false
    private(set) var paused = false
    private let script: [(target: Double, seconds: Double)] = [
        (24.6, 16), (0, 6), (22, 9), (24.8, 18), (12, 5), (24.5, 14), (0, 7), (19, 8), (24.7, 20), (8, 4),
    ]

    func apply(_ cmd: WheelCommand) {
        switch cmd {
        case .setSpeedLimit(let k): limit = Double(k)
        case .light(let on): lightOn = on
        case .pedals(let m): pedals = m
        default: break
        }
    }

    // Scénarios du banc d’essai (Atelier › Diagnostic).
    func startClimb() { climb = 16; paused = false; charging = false }
    func plugCharger() { charging = true; paused = true }
    func ride() { charging = false; paused = false }
    func pause() { paused = true }
    func tamperLimit(_ kmh: Double) { limit = kmh }
    func setBattery(_ p: Double) { percent = p }

    func tick(_ dt: Double) -> Telemetry {
        var t = Telemetry()
        if charging {
            speed = 0; current = -7.5
            percent = min(100, percent + dt * 0.45)
        } else if paused {
            speed = max(0, speed - dt * 4); current = 0.4
        } else {
            segmentTime += dt
            if segmentTime > script[segment].seconds { segmentTime = 0; segment = (segment + 1) % script.count }
            var target = script[segment].target
            if climb > 0 { climb -= dt; target = min(target == 0 ? 18 : target, 19) }
            target = min(target, limit - 0.25)
            let accel = target > speed ? 2.6 : 4.2
            let step: Double = max(-accel * dt, min(accel * dt, target - speed))
            let noise: Double = Double.random(in: -0.06...0.06)
            speed = max(0, min(limit + 0.2, speed + step + noise))
            let pushing = (target - speed) > 1 ? 8.0 : 0
            let climbLoad: Double = climb > 0 ? 24 : 0
            let wantedCurrent: Double = 1.2 + speed * 0.32 + pushing + climbLoad
            current += (wantedCurrent - current) * min(1, dt * 3)
            let volts = Double(cells) * (3.3 + 0.9 * percent / 100)
            percent = max(0, percent - volts * current * dt / 3600 / capacityWh * 100)
            trip += speed * dt / 3600
            total += speed * dt / 3600
        }
        let volts = Double(cells) * (3.3 + 0.9 * percent / 100) - current * 0.09
        let heat: Double = 30 + volts * max(0, current) / 120
        temperature += (heat - temperature) * dt * 0.02
        t.speed = speed
        t.voltage = volts
        t.current = current
        t.phaseCurrent = current * 1.6
        t.temperature = temperature
        let speedShare: Double = speed / (kmhPerVolt * volts) * 100
        let loadShare: Double = max(0, current) * 0.55 + (climb > 0 ? 14 : 0)
        t.pwm = min(99, speedShare + loadShare)
        t.tripDistance = trip
        t.totalDistance = total
        t.reportedLimit = limit
        t.lightOn = lightOn
        t.pedals = pedals
        let perCell: Double = volts / Double(cells)
        t.cellVoltages = (0..<cells).map { i -> Double in
            let wobble: Double = sin(Double(i) * 1.7) * 0.006
            let weak: Double = i == 22 ? 0.048 : 0
            return perCell + wobble - weak
        }
        t.timestamp = .now
        return t
    }
}

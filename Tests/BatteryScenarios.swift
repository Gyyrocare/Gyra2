import Foundation

@main
struct BatteryScenarios {
    @MainActor static func main() {
        let start = Date(timeIntervalSince1970: 1000)
        var wheel = KnownWheel(id: UUID(), name: "V8", brand: .inmotion, model: "V8",
                               cells: 36, capacityWh: 2400, serial: "", odometerKm: 0,
                               lastBattery: 0, lastSeen: start, kmhPerVolt: 0.6)
        wheel.applyPack(BatteryProfile.find(.inmotion, "V8")!)
        precondition(wheel.cells == 20 && wheel.capacityWh == 480)
        let model = BatteryModel()
        model.reset(capacityWh: wheel.capacityWh, seed: 33)
        var frame = Telemetry()
        frame.tripReceived = true
        frame.tripDistance = 1
        frame.speed = 36
        frame.current = 9
        frame.voltage = 80
        for second in 0...100 {
            frame.timestamp = start.addingTimeInterval(Double(second))
            model.ingest(frame, wheel: wheel, measured: true)
        }
        // 720 W pendant 100 secondes à 36 km/h donnent 20 Wh sur 1 km.
        let expected = wheel.voltagePercent(80) - 20 / 480.0 * 100
        precondition(abs(model.truePercent - expected) < 0.001)
        precondition(model.hasObservedConsumption && abs(model.whPerKm - 20) < 0.001)
        frame.timestamp = start.addingTimeInterval(200)
        model.ingest(frame, wheel: wheel, measured: true)
        precondition(abs(model.truePercent - wheel.voltagePercent(80)) < 0.001)
        let before = model.truePercent
        frame.speed = 0
        frame.current = -2
        frame.timestamp.addTimeInterval(1)
        model.ingest(frame, wheel: wheel, measured: true)
        precondition(model.truePercent > before && model.whPerKm < 20.001)
        print("PASS V8 frozen counter, elapsed energy, gap and charge")

        wheel.name = "P6"
        wheel.applyPack(BatteryProfile.find(.inmotion, "P6")!)
        precondition(wheel.cells == 56 && wheel.capacityWh == 4200)
        model.reset(capacityWh: wheel.capacityWh)
        precondition(!model.anchored && !model.hasObservedConsumption)
        wheel.rangeReserve = 10
        frame.voltage = wheel.fullVoltage
        frame.current = 0
        frame.timestamp.addTimeInterval(1)
        model.ingest(frame, wheel: wheel, measured: false)
        let full = model.rangeKm(temperature: 20, extraKg: 0, rain: false)
        precondition(abs(full - 189) < 0.001)
        frame.voltage = wheel.emptyVoltage
        frame.timestamp.addTimeInterval(40)
        model.ingest(frame, wheel: wheel, measured: false)
        precondition(model.rangeKm(temperature: 20, extraKg: 0, rain: false) == 0)
        precondition(!model.hasObservedConsumption && model.internalResistance == 0)
        print("PASS P6 voltage-only estimate, reserve and per-wheel reset")
    }
}

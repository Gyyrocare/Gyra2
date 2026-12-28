import Foundation
import CoreBluetooth

enum WheelBrand: String, Codable, CaseIterable {
    case leaperkim, nosfet, gotway, kingsong, inmotion, vesc, ninebot

    var displayName: String {
        switch self {
        case .leaperkim: "Leaperkim"
        case .nosfet: "Nosfet"
        case .gotway: "Begode"
        case .kingsong: "Kingsong"
        case .inmotion: "InMotion"
        case .ninebot: "Ninebot"
        case .vesc: "VESC"
        }
    }
    /// Famille de protocole, comme dans WheelLog.
    var protocolName: String {
        switch self {
        case .leaperkim: "Veteran"
        case .nosfet: "Nosfet"
        case .gotway: "Gotway"
        case .kingsong: "Kingsong"
        case .inmotion: "InMotion V2"
        case .ninebot: "Ninebot"
        case .vesc: "VESC"
        }
    }
}

enum PedalMode: String, Codable, CaseIterable { case soft, medium, hard }

/// Commandes envoyées à la roue.
enum WheelCommand: Equatable {
    case horn
    case light(Bool)
    case pedals(PedalMode)
    case setSpeedLimit(Int)      // km/h
    case requestSettings
    case lock(Bool)
    case keepAlive
}

enum KSHeadlight: UInt8, CaseIterable {
    case on = 18, off = 19, automatic = 20

    var title: String {
        switch self {
        case .on: return "Allumé"
        case .off: return "Éteint"
        case .automatic: return "Automatique"
        }
    }
}

struct KSHeadlightState: Equatable {
    let mode: KSHeadlight
    let voiceByte: UInt8
    let received: Date
}

enum KSDecoration: String, CaseIterable {
    case magic = "Magic Light"
    case spectra = "Spectra Light"

    var modeQuery: UInt8 { self == .magic ? 0x51 : 0x96 }
    var modeReply: UInt8 { self == .magic ? 0x52 : 0x4D }
    var modeCommand: UInt8 { self == .magic ? 0x50 : 0x97 }
    func label(_ mode: KSMode) -> String {
        switch mode {
        case .automatic: return "Automatique"
        case .first: return self == .magic ? "Rotation" : "Pulsation"
        case .second: return self == .magic ? "Défilement" : "Clignotement"
        case .breathing: return "Respiration"
        }
    }

    var query: UInt8 { self == .magic ? 0x6D : 0x80 }
    var reply: UInt8 { self == .magic ? 0x6E : 0x4A }
    var command: UInt8 { self == .magic ? 0x6C : 0x7D }
    func value(_ enabled: Bool) -> UInt8 { (self == .magic ? !enabled : enabled) ? 1 : 0 }
}

enum KSMode: UInt8, CaseIterable {
    case automatic = 0, first = 1, second = 2, breathing = 3
}

struct KSModeState: Equatable {
    let mode: KSMode
    let received: Date
}

struct KSPalette: Equatable {
    let colors: [Int]
    let received: Date

    func replacing(_ slot: Int, with rgb: Int) -> [Int]? {
        guard colors.count == 4, colors.indices.contains(slot), (0...0xFFFFFF).contains(rgb),
              colors[slot] != rgb else { return nil }
        var result = colors
        result[slot] = rgb
        return result
    }
}

struct KSDecorationState: Equatable {
    let enabled: Bool
    let received: Date
}

struct KSPackStatus: Equatable {
    let voltage: Double
    let current: Double
    let charge: Int?
    let health: Int?

    init?(_ bytes: Bytes) {
        guard bytes.count == 20, (1000...30000).contains(bytes.s16le(2)) else { return nil }
        voltage = Double(bytes.s16le(2)) / 100
        current = Double(bytes.s16le(4)) / 100
        let remaining = bytes.s16le(6)
        let full = bytes.s16le(8)
        let design = bytes.s16le(12)
        charge = full > 0 && remaining >= 0 && remaining <= full
            ? Int((100 * Double(remaining) / Double(full)).rounded()) : nil
        health = design > 0 && full > 0 && full <= design
            ? Int((100 * Double(full) / Double(design)).rounded()) : nil
    }
}

struct ControllerReference: Codable, Hashable {
    let captured: Date
    let model: String
    let firmware: String
    let profile: String
    let values: [String: String]

    init?(rows: [(String, String)], at date: Date = .now) {
        var fields = [String: String]()
        for (key, value) in rows {
            guard fields.updateValue(value, forKey: key) == nil else { return nil }
        }
        guard let model = fields.removeValue(forKey: "Modèle"), model != "Non identifié",
              let firmware = fields.removeValue(forKey: "Firmware"),
              let profile = fields.removeValue(forKey: "Protocole"), !fields.isEmpty else { return nil }
        self.model = model
        self.firmware = firmware
        self.profile = profile
        captured = date
        values = fields
    }

    var knownFirmware: Bool {
        !["", "0", "0.0.0", "Non reçu", "—"].contains(firmware.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func compare(with current: ControllerReference) -> (changes: [String], common: Int, missing: Int)? {
        guard knownFirmware, model == current.model, firmware == current.firmware, profile == current.profile else { return nil }
        var changes = [String]()
        var common = 0
        for key in values.keys.sorted() {
            guard let before = values[key], let after = current.values[key] else { continue }
            common += 1
            if before != after { changes.append("\(key) · \(before) → \(after)") }
        }
        return (changes, common, values.count - common)
    }
}

struct WheelWarnings: Codable, Hashable {
    var speed: Double
    var pwm: Double

    var valid: Bool { (15...70).contains(speed) && (60...90).contains(pwm) }

    func effectivePWM(winter: Bool, rain: Bool) -> Double {
        pwm - (winter ? 10 : 0) - (rain ? 10 : 0)
    }
}

struct SpeedWarning {
    private var active = false
    private var previousThreshold: Double?

    static func threshold(configured: Double, personal: Double?) -> Double {
        let base = (15...70).contains(configured) ? configured : 24
        guard let personal, (10...80).contains(personal) else { return base }
        return min(base, personal)
    }

    mutating func crossed(speed: Double, threshold: Double) -> Bool {
        guard speed.isFinite, speed >= 0, (10...70).contains(threshold) else { return false }
        if previousThreshold != threshold {
            previousThreshold = threshold
            active = false
        }
        if speed <= threshold - 2 { active = false }
        guard !active, speed >= threshold else { return false }
        active = true
        return true
    }
}

/// État de réception uniquement. Les cellules partielles restent dans le décodeur.
struct PackReception: Equatable {
    enum Issue: Equatable {
        case missingPage, timeout, truncated, invalidCell(Int)
    }
    let started: Date
    let received: Int
    let expected: Int
    var issue: Issue? = nil
}

/// Télémétrie normalisée, quelle que soit la marque.
struct Telemetry: Equatable {
    var packReception: [Int: PackReception] = [:]
    var lateralCutoff: Int?
    var pedalTiltDegrees: Double?
    var lateralReceived: Date?
    var tiltReceived: Date?
    var veteranStoppedTilt: VeteranStoppedTilt?
    var packStatus: [Int: KSPackStatus] = [:]
    var controllerSpeedAlarm: Double?
    var veteranSettings: VeteranSettings?
    var ksHeadlight: KSHeadlightState?
    var decorationModes: [KSDecoration: KSModeState] = [:]
    var ledPalette: KSPalette?
    var decorations: [KSDecoration: KSDecorationState] = [:]
    var headlightBrightness: Int?
    var brightnessReceived: Date?
    func advancesRide(from previous: Telemetry) -> Bool {
        sampleReceived && (!previous.sampleReceived || timestamp > previous.timestamp)
    }

    var reportedBatteryPercent: Int?
    var tripReceived = false
    var currentReceived = false
    var currentEstimated = false
    var controllerSerial: String?
    var firmwareVersion: String?
    var packCycles: [Int: Int] = [:]
    var packTemperatures: [Int: [Double]] = [:]
    var ksProbeNumbers: [Int: [Int]] = [:]

    func probeNumber(pack: Int, index: Int) -> Int {
        guard let numbers = ksProbeNumbers[pack], numbers.indices.contains(index) else { return index + 1 }
        return numbers[index]
    }

    var ksPackDifference: (volts: Double, chargePoints: Int?)? {
        guard let a = packStatus[0], let b = packStatus[1],
              let first = packInfoDates[0], let second = packInfoDates[1],
              abs(first.timeIntervalSince(second)) <= 10 else { return nil }
        let points = a.charge.flatMap { left in b.charge.map { abs(left - $0) } }
        return (abs(a.voltage - b.voltage), points)
    }
    var packCurrentMagnitude: [Int: Double] = [:]
    var packCurrentDate: Date?
    // No unit is assumed for NOSFET thermal samples. Do not mix them into
    // temperature histories, warnings or calculated pack health.
    var nosfetRawProbes: [Int: [Int]] = [:]

    var nosfetSeries: Int? {
        guard let code = firmwareCode, (501...504).contains(code / 1000),
              let identity = VeteranProtocol.identity(code), identity.model == controllerModel else { return nil }
        return identity.cells
    }

    var nosfetPackDifference: Double? {
        guard let count = nosfetSeries, let a = bms[0], let b = bms[1],
              a.count == count, b.count == count, let first = cellDates[0], let second = cellDates[1],
              abs(first.timeIntervalSince(second)) <= 10 else { return nil }
        return abs(a.reduce(0, +) - b.reduce(0, +))
    }
    var speedAlarms: [Int] = []
    var controllerModel: String?
    var firmwareCode: Int?
    var leaperKimBatteryHot: Bool?
    var leaperKimPose: Double?
    var leaperKimRideLevel: Int?
    var sampleReceived = false
    var pwmReceived = false
    var speed: Double = 0              // km/h (valeur absolue)
    var voltage: Double = 0            // V
    var current: Double = 0            // A batterie (négatif = charge)
    var phaseCurrent: Double = 0       // A moteur
    var temperature: Double = 0        // °C contrôleur
    var pwm: Double = 0                // 0…100 %
    var tripDistance: Double = 0       // km depuis l’allumage
    var totalDistance: Double = 0      // km compteur
    var limitReceived: Date?
    var reportedLimit: Double?         // km/h, si la roue la renvoie
    var bms: [Int: [Double]] = [:]
    var cellDates: [Int: Date] = [:]
    var packInfoDates: [Int: Date] = [:]
    var temperatureDates: [Int: Date] = [:]

    mutating func expirePacks(at now: Date) {
        func stale(_ stamp: Date) -> Bool { !(0...60).contains(now.timeIntervalSince(stamp)) }
        if let date = packCurrentDate, !(0...5).contains(now.timeIntervalSince(date)) {
            packCurrentDate = nil
            packCurrentMagnitude.removeAll()
        }
        for (pack, progress) in packReception {
            if stale(progress.started) { packReception[pack] = nil }
            else if progress.issue == nil && now.timeIntervalSince(progress.started) > 10 {
                packReception[pack]?.issue = .timeout
            }
        }
        let expired = cellDates.filter { stale($0.value) }.keys
        if !expired.isEmpty {
            for id in expired { bms[id] = nil; cellDates[id] = nil }
            cellPacks = bms.count
            cellVoltages = bms.keys.sorted().flatMap { bms[$0] ?? [] }
        }
        for id in packInfoDates.filter({ stale($0.value) }).keys {
            packStatus[id] = nil; packCycles[id] = nil; packInfoDates[id] = nil
        }
        for id in temperatureDates.filter({ stale($0.value) }).keys {
            ksProbeNumbers[id] = nil
            packTemperatures[id] = nil; nosfetRawProbes[id] = nil; temperatureDates[id] = nil
        }
    }

    var batteryPackIDs: [Int] {
        var ids = Set(bms.keys)
        ids.formUnion(packStatus.keys)
        ids.formUnion(packCycles.keys)
        ids.formUnion(packTemperatures.keys)
        if nosfetSeries == nil { ids.formUnion(packCurrentMagnitude.keys) }
        return ids.sorted()
    }

    // Only align graphs across packs measured in the same time window.
    var sharedCellRange: ClosedRange<Double>? {
        guard bms.count > 1, let count = bms.values.first?.count, count > 1,
              bms.values.allSatisfy({ $0.count == count }) else { return nil }
        let dates = bms.keys.compactMap { cellDates[$0] }
        guard dates.count == bms.count, let start = dates.min(), let end = dates.max(),
              end.timeIntervalSince(start) <= 10 else { return nil }
        let values = bms.values.flatMap { $0 }
        guard values.allSatisfy({ $0.isFinite && $0 > 0 }),
              let low = values.min(), let high = values.max() else { return nil }
        return low...high
    }

    var maximumCellGap: Double? {
        let groups = bms.isEmpty ? [cellVoltages] : Array(bms.values)
        return groups.compactMap { cells -> Double? in
            guard cells.count > 1, let low = cells.min(), let high = cells.max() else { return nil }
            return (high - low) * 1000
        }.max()
    }
    var cellVoltages: [Double] = []    // V par cellule (roues avec BMS intelligent), pack après pack
    var cellPacks: Int = 1             // nombre de packs (Nosfet : 2 BMS)
    var lightOn: Bool?
    var begodeSettings: BegodeSettings?
    var pedals: PedalMode?
    var errorCode: String?
    var timestamp: Date = .now

    var power: Double { voltage * current }
    var margin: Double { max(0, 100 - pwm) }
    var isCharging: Bool { current < -0.5 && speed < 0.5 }
}

/// Roue connue (enregistrée dans le garage).
struct PackSnapshot: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    var internalResistance: Double
    var whPerKmAt20: Double
    var capacityWh: Double
}

struct KnownWheel: Codable, Identifiable, Hashable {
    var id: UUID                // identifiant CoreBluetooth du périphérique
    var name: String            // nom annoncé en Bluetooth
    var brand: WheelBrand
    var model: String
    var cells: Int              // 10S…60S
    /// Vrai quand le propriétaire a choisi la tension (sinon détection automatique).
    var cellsChosen: Bool?
    var capacityWh: Double      // capacité nominale
    var serial: String
    var odometerKm: Double
    var lastBatteryAt: Date?
    var lastBattery: Double
    var lastSeen: Date
    var lastLatitude: Double?
    var lastLongitude: Double?
    /// km/h par volt à 100 % de PWM, pour estimer le PWM quand la roue ne l’envoie pas.
    var kmhPerVolt: Double

    var warnings: WheelWarnings?
    var profileWarnings: [String: WheelWarnings]?
    var lastProfile: String?
    var batteryHistory: [PackSnapshot]?
    /// Les anciennes fiches sans préférence gardent la reconnexion automatique.
    var automaticConnection: Bool?
    var dashboardFields: String?
    var workshopSeries: Int?
    var photoKey: String?
    var batteryModelID: String?
    var manualPackName: String?
    var manualCapacityOverride: Bool?
    var capacityChosen: Bool?
    var learnedWhPerKm: Double?
    var gaugeEmptyCV: Int?
    var gaugeFullCV: Int?
    var rangeReserve: Int?
    var rideLimits: RideLimits?
    var packChangedAt: Date?
    var controllerReference: ControllerReference?

    var fullVoltage: Double { Double(cells) * 4.2 }
    var emptyVoltage: Double { Double(cells) * 3.3 }
    /// Le nom choisi par le membre remplace le modèle deviné ; la marque n’est pas répétée s’il l’a déjà écrite.
    var displayName: String {
        model.lowercased().hasPrefix(brand.displayName.lowercased()) ? model : "\(brand.displayName) \(model)"
    }

    func voltagePercent(_ v: Double) -> Double {
        guard cells > 0 else { return 0 }
        return max(0, min(100, (v / Double(cells) - 3.3) / 0.9 * 100))
    }
}

enum WheelCatalog {
    static func discoveryName(local: String?, cached: String?, previous: String?, id: UUID) -> String {
        let fallback = "BLE " + String(id.uuidString.prefix(6))
        for value in [local, previous, cached] {
            if let name = value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty, name != "?", name != fallback { return name }
        }
        return fallback
    }

    static let begodePacks = [10, 16, 20, 24, 32, 36, 40, 50, 60]
    static let packs = [10, 13, 16, 20, 24, 30, 32, 36, 37, 40, 42, 50, 56, 60]

    // BLE labels are hints. They never substitute for a V1 controller identity.
    static func inMotionModel(_ name: String) -> String? {
        let n = name.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^IN[ _-]*MOTION[ _-]*"#, with: "", options: .regularExpression)
        let pattern = #"^(V12[ _-]*(PRO|HT|HS|S)|V13[ _-]*PRO|V11[ _-]*Y|V10[ _-]*(SF|FT|S|F|T)|V8[ _-]*(N|F|S)|V5F|E20L|E20|V10|V11|V12|V13|V14|V3|V5|V6|V8|V9|X1|P6|L6|L8|R1|GLIDE)(?=$|[ _-])"#
        guard let range = n.range(of: pattern, options: .regularExpression) else { return nil }
        let key = n[range].filter { $0.isLetter || $0.isNumber }
        switch key {
        case "V12PRO": return "V12 Pro"
        case "V13PRO": return "V13 Pro"
        case "V12HT": return "V12 HT"
        case "V12HS": return "V12 HS"
        default: return String(key)
        }
    }

    static func isInMotionV1(name: String) -> Bool {
        guard let model = inMotionModel(name) else { return false }
        return ["V3", "V5", "V8", "V10", "L6", "L8", "R1", "GLIDE"].contains { model.hasPrefix($0) }
    }

    static func guess(name: String) -> (brand: WheelBrand?, model: String) {
        let n = name.uppercased()
        if n.hasPrefix("NINEBOT") { return (.ninebot, name) }
        if n.hasPrefix("KS-") || n.hasPrefix("KSN") { return (.kingsong, String(name.dropFirst(3))) }
        // Nosfet (Apex, Aero, Aeon…) : nom Bluetooth « NF… ». Même protocole que Leaperkim, mais c’est une Nosfet.
        if n.hasPrefix("NF") || n.contains("NOSFET") { return (.nosfet, name) }
        if let model = inMotionModel(name) { return (.inmotion, model) }
        if n.contains("INMOTION") { return (.inmotion, name) }
        if n.contains("VESC") || n.contains("FLOAT") || n.hasPrefix("ADV") || n.hasPrefix("XR-V") { return (.vesc, name) }
        if n.contains("LYNX") || n.contains("SHERMAN") || n.contains("PATTON") || n.contains("ABRAMS") || n.contains("ORYX") || n.contains("LK") { return (.leaperkim, name) }
        if let model = BatteryProfile.begodeName(name) { return (.gotway, model) }
        if n.hasPrefix("GOTWAY") || n.hasPrefix("GW") || n.contains("BEGODE") || n.contains("MASTER") || n.contains("EXTREME") { return (.gotway, name) }
        return (nil, name)
    }
}

enum BLEIDs {
    /// Leaperkim/Veteran/Nosfet, Begode/Gotway/Extreme Bull, Kingsong : port série FFE0/FFE1.
    static let serialService = CBUUID(string: "FFE0")
    static let serialChar = CBUUID(string: "FFE1")
    /// InMotion V2 : Nordic UART.
    static let nusService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let nusWrite = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let nusNotify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    /// Anciennes InMotion (V5, V8, V10…) : réception FFE4 (service FFE0), envoi FFE9 (service FFE5).
    static let inmoNotify = CBUUID(string: "FFE4")
    static let inmoWriteService = CBUUID(string: "FFE5")
    static let inmoWrite = CBUUID(string: "FFE9")
}

/// Session-local comparison of a fresh readback with the rider's observation.
struct ControlCheck: Identifiable {
    let id = UUID()
    let date = Date()
    let device: UUID
    let model: String
    let version: String
    let profile: String
    let command: String
    let result: String
    let confirmed: Bool
    var observed: Bool? = nil

    init(request: WheelProposal, result: String, confirmed: Bool) {
        let identity = request.identity
        device = identity.device
        model = identity.model ?? "Modèle inconnu"
        version = identity.firmware ?? identity.firmwareCode.map { String($0) } ?? "Inconnu"
        profile = identity.profile.rawValue
        command = request.action.settingDescription
        self.result = result
        self.confirmed = confirmed
    }

    var observation: String {
        guard let observed else { return "Non vérifié" }
        return observed ? "Effet constaté" : "Effet différent"
    }

    var summary: String {
        [date.formatted(), model, profile, "Firmware " + version, command,
         confirmed ? "Retour conforme" : "Sans confirmation", result, observation].joined(separator: " · ")
    }
}

/// Caractéristiques nominales pour le calcul local uniquement. Aucune écriture BLE.
struct BatteryProfile {
    let brand: WheelBrand
    let model: String
    let series: Int
    let wh: Double?
    private static let standard: [BatteryProfile] = [
        .init(brand: .inmotion, model: "E20", series: 13, wh: nil),
        .init(brand: .inmotion, model: "E20L", series: 13, wh: nil),
        .init(brand: .inmotion, model: "V8", series: 20, wh: 480),
        .init(brand: .inmotion, model: "V8F", series: 20, wh: 518),
        .init(brand: .inmotion, model: "V8S", series: 20, wh: 728),
        .init(brand: .inmotion, model: "V9", series: 20, wh: 750),
        .init(brand: .inmotion, model: "V10", series: 20, wh: 650),
        .init(brand: .inmotion, model: "V10F", series: 20, wh: 960),
        .init(brand: .inmotion, model: "V10S", series: 20, wh: nil),
        .init(brand: .inmotion, model: "V10SF", series: 20, wh: nil),
        .init(brand: .inmotion, model: "V10T", series: 20, wh: nil),
        .init(brand: .inmotion, model: "V10FT", series: 20, wh: nil),
        .init(brand: .inmotion, model: "V11", series: 20, wh: 1500),
        .init(brand: .inmotion, model: "V11Y", series: 20, wh: 1500),
        .init(brand: .inmotion, model: "V12S", series: 20, wh: 1440),
        .init(brand: .inmotion, model: "V12", series: 24, wh: 1750),
        .init(brand: .inmotion, model: "V12 HT", series: 24, wh: 1750),
        .init(brand: .inmotion, model: "V12 HS", series: 24, wh: 1750),
        .init(brand: .inmotion, model: "V12 Pro", series: 24, wh: 1750),
        .init(brand: .inmotion, model: "V13", series: 30, wh: 3024),
        .init(brand: .inmotion, model: "V13 Pro", series: 30, wh: nil),
        .init(brand: .inmotion, model: "V14", series: 32, wh: 2400),
        .init(brand: .inmotion, model: "P6", series: 56, wh: 4200),
        .init(brand: .inmotion, model: "X1", series: 56, wh: nil),
        .init(brand: .nosfet, model: "Apex", series: 36, wh: 2700),
        .init(brand: .nosfet, model: "Aeon", series: 36, wh: 1300),
        .init(brand: .nosfet, model: "Aero", series: 30, wh: 1110),
        .init(brand: .nosfet, model: "Xeno", series: 30, wh: 2200),
        .init(brand: .leaperkim, model: "Sherman", series: 24, wh: nil),
        .init(brand: .leaperkim, model: "Sherman Max", series: 24, wh: nil),
        .init(brand: .leaperkim, model: "Abrams", series: 24, wh: nil),
        .init(brand: .leaperkim, model: "Sherman S", series: 24, wh: nil),
        .init(brand: .leaperkim, model: "Patton", series: 30, wh: 2220),
        .init(brand: .leaperkim, model: "Patton S", series: 30, wh: 2220),
        .init(brand: .leaperkim, model: "Lynx", series: 36, wh: 2700),
        .init(brand: .leaperkim, model: "Lynx S", series: 36, wh: 2700),
        .init(brand: .leaperkim, model: "Sherman L", series: 36, wh: 4000),
        .init(brand: .leaperkim, model: "Oryx", series: 42, wh: 4700),
        .init(brand: .leaperkim, model: "Sherman P", series: 42, wh: nil),
        .init(brand: .kingsong, model: "14S", series: 16, wh: nil),
        .init(brand: .kingsong, model: "14M", series: 16, wh: nil),
        .init(brand: .kingsong, model: "14D", series: 16, wh: nil),
        .init(brand: .kingsong, model: "16S", series: 16, wh: nil),
        .init(brand: .kingsong, model: "18S", series: 16, wh: nil),
        .init(brand: .kingsong, model: "16X", series: 20, wh: 1554),
        .init(brand: .kingsong, model: "18L", series: 20, wh: nil),
        .init(brand: .kingsong, model: "18XL", series: 20, wh: nil),
        .init(brand: .kingsong, model: "S16", series: 20, wh: nil),
        .init(brand: .kingsong, model: "S18", series: 20, wh: nil),
        .init(brand: .kingsong, model: "S19", series: 24, wh: nil),
        .init(brand: .kingsong, model: "S20", series: 30, wh: nil),
        .init(brand: .kingsong, model: "S22", series: 30, wh: nil),
        .init(brand: .kingsong, model: "S22 Pro", series: 30, wh: nil),
        .init(brand: .kingsong, model: "F18", series: 36, wh: nil),
        .init(brand: .kingsong, model: "F22", series: 37, wh: nil),
        .init(brand: .kingsong, model: "F22P", series: 42, wh: 3108),
        .init(brand: .gotway, model: "EX30", series: 32, wh: 3600),
        .init(brand: .gotway, model: "Blitz", series: 32, wh: 2400),
    ]

    private static let additionalSeries: [(String, Int)] = [
        ("A1", 10),
        ("A2", 20),
        ("A5", 20),
        ("ACM 16", 16),
        ("ACM S+", 20),
        ("Blitz Pro (134 V)", 32),
        ("Blitz Pro (168 V)", 40),
        ("C8", 20),
        ("Commander C30", 24),
        ("Commander C38", 24),
        ("Commander GT", 32),
        ("Commander Max", 40),
        ("Commander Mini", 32),
        ("Commander Mini Pro", 32),
        ("Commander Pro", 32),
        ("Commander Pro 50S", 32),
        ("EX", 24),
        ("EX Plus", 24),
        ("EX.N", 24),
        ("EX.N Plus", 24),
        ("EX.N C30", 24),
        ("EX.N C38", 24),
        ("EX20S C30", 24),
        ("EX20S C38", 24),
        ("EX30 C40", 32),
        ("Extreme", 32),
        ("ET Max", 40),
        ("Falcon", 24),
        ("Falcon Pro", 24),
        ("Future", 10),
        ("Griffin", 36),
        ("GT Pro", 40),
        ("GT Pro+", 40),
        ("Hero C30", 24),
        ("Hero C38", 24),
        ("Luffy", 16),
        ("Master", 32),
        ("Master Pro", 32),
        ("Master X", 32),
        ("MCM 3", 16),
        ("MCM 4", 16),
        ("MCM 4 HS", 16),
        ("MCM 4 Pro", 20),
        ("MCM 5 (67 V)", 16),
        ("MCM 5 (84 V)", 20),
        ("MCM 5 V2", 20),
        ("Monster (84 V)", 20),
        ("Monster (100 V)", 24),
        ("Monster Pro", 24),
        ("Monster Sport", 24),
        ("Monster V2 (84 V)", 20),
        ("Monster V2 (100 V)", 24),
        ("Monster V3 (84 V)", 20),
        ("Monster V3 (100 V)", 24),
        ("Monster V3 Plus", 24),
        ("Msuper 3 (67 V)", 16),
        ("Msuper 3 (84 V)", 20),
        ("Msuper Pro C30", 24),
        ("Msuper Pro C30 Plus", 24),
        ("Msuper Pro C38", 24),
        ("Msuper Pro C38 Plus", 24),
        ("Msuper Sport", 24),
        ("Msuper V3S+", 20),
        ("Msuper X (84 V)", 20),
        ("Msuper X (100 V)", 24),
        ("Msuper X Plus", 24),
        ("Mten 3 (67 V)", 16),
        ("Mten 3 (84 V)", 20),
        ("Mten 3 Plus", 20),
        ("Mten 4", 20),
        ("Mten 5", 20),
        ("Mten Mini", 10),
        ("Nikola", 20),
        ("Nikola Plus", 24),
        ("Nikola Plus Plus", 24),
        ("Panther", 40),
        ("RACE", 50),
        ("Rocket", 40),
        ("RS C30", 24),
        ("RS C30 Plus", 24),
        ("RS C38", 24),
        ("RS C38 Plus", 24),
        ("T4", 24),
        ("T4 Pro", 24),
        ("Tesla (67 V)", 16),
        ("Tesla (84 V)", 20),
        ("Tesla 2", 20),
        ("Tesla 2 Plus", 20),
        ("Tesla T3", 20),
        ("X-Max", 60),
        ("X-Men C30", 24),
        ("X-Men C38", 24),
        ("X-Way (134 V)", 32),
        ("X-Way (168 V)", 40),
    ]
    static let catalog: [BatteryProfile] = standard + additionalSeries.map { item in
        BatteryProfile(brand: .gotway, model: item.0, series: item.1, wh: nil)
    }

    private static func normalized(_ raw: String) -> String {
        raw.uppercased().components(separatedBy: CharacterSet(charactersIn: " -_()")).joined()
    }

    private static let lookup: [WheelBrand: [String: BatteryProfile]] = {
        var result: [WheelBrand: [String: BatteryProfile]] = [:]
        for profile in catalog {
            result[profile.brand, default: [:]][normalized(profile.model)] = profile
        }
        return result
    }()

    // A family label is useful for discovery, even when it cannot identify a pack.
    private static let begodeFamilies: [String: String] = {
        var result: [String: String] = [:]
        for item in catalog where item.brand == .gotway {
            let base = item.model.components(separatedBy: " (").first ?? item.model
            result[begodeKey(base)] = base
            let family = base.replacingOccurrences(of: #" C(30|38|40)$"#, with: "", options: .regularExpression)
            result[begodeKey(family)] = family
        }
        return result
    }()

    private static func begodeKey(_ name: String) -> String {
        var key = name.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        key = key.replacingOccurrences(of: #"^(EXTREME[ _-]*BULL|BEGODE|GOTWAY|GW)[ _-]*"#,
                                       with: "", options: .regularExpression)
        key = key.replacingOccurrences(of: #"[-_ ][A-F0-9]{4,16}$"#, with: "", options: .regularExpression)
        return normalized(key).replacingOccurrences(of: "EX.N", with: "EXN")
            .replacingOccurrences(of: "+", with: "PLUS")
    }

    private static let begodeLookup: [String: BatteryProfile] = {
        var result: [String: BatteryProfile] = [:]
        for item in catalog where item.brand == .gotway {
            result[begodeKey(item.model)] = item
        }
        return result
    }()

    static func begodeName(_ name: String) -> String? {
        let key = begodeKey(name)
        return begodeLookup[key]?.model ?? begodeFamilies[key]
    }

    func matchesSearch(_ raw: String) -> Bool {
        let q = Self.normalized(raw.replacingOccurrences(of: ",", with: "."))
        if brand == .gotway, !q.isEmpty {
            let alias = Self.begodeKey(raw)
            if !alias.isEmpty && Self.begodeKey(model).contains(alias) { return true }
        }
        return q.isEmpty || Self.normalized(model).contains(q) || q == "\(series)S" ||
            String(format: "%.1fV", Double(series) * 4.2).contains(q)
    }

    private static let byStoredName: [WheelBrand: [String: BatteryProfile]] = {
        var result: [WheelBrand: [String: BatteryProfile]] = [:]
        for item in catalog { result[item.brand, default: [:]][item.model] = item }
        return result
    }()

    static func stored(_ brand: WheelBrand, _ model: String?) -> BatteryProfile? {
        guard let model else { return nil }
        return byStoredName[brand]?[model]
    }

    static func find(_ brand: WheelBrand, _ name: String?) -> BatteryProfile? {
        guard var key = name?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        if brand == .gotway { return begodeLookup[begodeKey(key)] }
        let prefixes: [String]
        switch brand {
        case .inmotion: prefixes = ["INMOTION"]
        case .nosfet: prefixes = ["NOSFET", "NF"]
        case .leaperkim: prefixes = ["LEAPERKIM", "VETERAN", "LK"]
        case .kingsong: prefixes = ["KINGSONG", "KS"]
        default: return nil
        }
        let separators = CharacterSet(charactersIn: " -_")
        for prefix in prefixes where key.hasPrefix(prefix) {
            key = String(key.dropFirst(prefix.count)).trimmingCharacters(in: separators)
            break
        }
        guard let byName = lookup[brand] else { return nil }
        if let match = byName[normalized(key)] { return match }
        let base = key.replacingOccurrences(of: #"[-_ ][A-F0-9]{4,16}$"#, with: "", options: .regularExpression)
        return byName[normalized(base)]
    }
}

extension KnownWheel {
    var detectedPack: BatteryProfile? { BatteryProfile.stored(brand, batteryModelID) }
    func comparisonPercent(voltage: Double, series: Int) -> Double? {
        guard series > 0, voltage > 0 else { return nil }
        let empty = Double(gaugeEmptyCV ?? 330), full = Double(gaugeFullCV ?? 420)
        guard full > empty else { return nil }
        return max(0, min(100, (voltage * 100 / Double(series) - empty) * 100 / (full - empty)))
    }
    var effectiveSeries: Int { workshopSeries ?? cells }
    var seriesKnown: Bool {
        if brand == .gotway && !WheelCatalog.begodePacks.contains(effectiveSeries) { return false }
        return workshopSeries != nil || cellsChosen == true || detectedPack != nil
    }
    var savedPercent: Double? {
        guard let lastBatteryAt, lastBatteryAt >= (packChangedAt ?? .distantPast),
              (0...100).contains(lastBattery) else { return nil }
        return lastBattery
    }
    var energyKnown: Bool {
        if manualPackName != nil { return capacityChosen == true }
        return capacityChosen == true || (capacityChosen == nil && capacityWh != 2400) ||
            (detectedPack?.wh != nil && detectedPack?.series == cells)
    }

    mutating func applyPack(_ pack: BatteryProfile) {
        guard pack.brand == brand else { return }
        let oldCells = cells, oldWh = capacityWh
        if model == name || model == WheelCatalog.guess(name: name).model || model == batteryModelID {
            model = pack.model
        }
        if capacityChosen == nil { capacityChosen = capacityWh != 2400 }
        batteryModelID = pack.model
        if cellsChosen != true { cells = pack.series }
        if manualPackName == nil, capacityChosen != true { capacityWh = cells == pack.series ? (pack.wh ?? 2400) : 2400 }
        if cells != oldCells || capacityWh != oldWh {
            learnedWhPerKm = nil
            packChangedAt = .now
            lastBatteryAt = nil
        }
    }
}

/// Bilan depuis la connexion, indépendant de l’enregistrement GPS.
struct RideEnergy {
    private var previous: Date?
    private(set) var seconds = 0.0
    private(set) var rolling = 0.0
    private(set) var km = 0.0
    private(set) var drawn = 0.0
    private(set) var recovered = 0.0
    private(set) var peak = 0.0
    private(set) var estimated = false
    private(set) var coveredKm = 0.0
    private(set) var minMargin: Double?
    private(set) var maxSpeed = 0.0

    var net: Double { drawn - recovered }
    var average: Double { rolling > 0 ? km * 3600 / rolling : 0 }
    var consumption: Double? { coveredKm >= 0.1 ? net / coveredKm : nil }
    var coverage: Double { km > 0 ? coveredKm * 100 / km : 0 }

    // Keep the planned terrain and weather allowance. Only sustained excess
    // consumption can raise the forecast, without credit for a downhill start.
    func routeRate(planned: Double) -> Double {
        guard coveredKm >= 1, coverage >= 90, !estimated,
              let observed = consumption, observed.isFinite, observed > planned else { return planned }
        let weight = min(0.75, coveredKm / 4)
        return planned + (observed - planned) * weight
    }

    mutating func update(_ t: Telemetry, currentAvailable: Bool, marginAvailable: Bool) {
        defer { previous = t.timestamp }
        guard let previous else { return }
        let dt = t.timestamp.timeIntervalSince(previous)
        guard dt > 0, dt < 2, !t.isCharging else { return }
        seconds += dt
        guard t.speed >= 1 else { return }
        rolling += dt
        let delta = t.speed * dt / 3600
        km += delta
        maxSpeed = max(maxSpeed, t.speed)
        if marginAvailable { minMargin = min(minMargin ?? 100, t.margin) }
        guard currentAvailable, t.voltage > 0, t.power.isFinite else { return }
        estimated = estimated || t.currentEstimated
        coveredKm += delta
        peak = max(peak, t.power)
        let energy = t.power * dt / 3600
        drawn += max(0, energy)
        recovered += max(0, -energy)
    }
}

struct RideLimits: Codable, Hashable {
    var lowPercent = 0
    var lowSpeed = 0
    var sustainedAmps = 0
    var duration = 5
    var extraBands: [BatterySpeedBand]?
    var voltageFloor: Double?
    var voltageCeiling: Double?
}

struct BatterySpeedBand: Codable, Hashable {
    var percent = 0
    var speed = 0
}

/// Les avertissements sont locaux, indépendants des alarmes constructeur.
struct RideAdvisories {
    enum Event: Equatable { case low, speed, current, voltageLow, voltageHigh, band(Int) }
    private var lowVoltage = false
    private var highVoltage = false
    private var lowVoltageSince: Date?
    private var highVoltageSince: Date?
    private var bandSince: Date?
    private var bandLimit: Int?
    private var bandWarned = false
    private var low = false
    private var fast = false
    private var high = false
    private var previous: Date?
    private var since: Date?
    private var lowSince: Date?

    mutating func update(_ limits: RideLimits, at now: Date, percent: Double?, speed: Double, amps: Double?, voltage: Double? = nil) -> [Event] {
        var events: [Event] = []
        if let previous, !(0..<2).contains(now.timeIntervalSince(previous)) {
            since = nil
            lowSince = nil
            lowVoltageSince = nil
            highVoltageSince = nil
            bandSince = nil
        }
        previous = now
        if let v = voltage, v > 0, v.isFinite {
            if let floor = limits.voltageFloor, floor > 0, v <= floor {
                if lowVoltageSince == nil { lowVoltageSince = now }
                if !lowVoltage, let lowVoltageSince, now.timeIntervalSince(lowVoltageSince) >= 2 {
                    lowVoltage = true
                    events.append(.voltageLow)
                }
            } else {
                lowVoltageSince = nil
                if v >= (limits.voltageFloor ?? 0) + 0.5 { lowVoltage = false }
            }
            if let ceiling = limits.voltageCeiling, ceiling > 0, v >= ceiling {
                if highVoltageSince == nil { highVoltageSince = now }
                if !highVoltage, let highVoltageSince, now.timeIntervalSince(highVoltageSince) >= 2 {
                    highVoltage = true
                    events.append(.voltageHigh)
                }
            } else {
                highVoltageSince = nil
                if v <= (limits.voltageCeiling ?? 0) - 0.5 { highVoltage = false }
            }
        } else { lowVoltageSince = nil; highVoltageSince = nil }
        let limit: Int? = percent.flatMap { level in
            limits.extraBands?.filter { $0.speed > 0 && $0.percent > 0 && level <= Double($0.percent) }.map(\.speed).min()
        }
        if limit != bandLimit { bandLimit = limit; bandSince = nil; bandWarned = false }
        if let limit, speed >= 1 {
            if bandSince == nil { bandSince = now }
            if speed <= Double(limit - 2) { bandWarned = false }
            if !bandWarned, speed >= Double(limit), let bandSince, now.timeIntervalSince(bandSince) >= 5 {
                bandWarned = true
                events.append(.band(limit))
            }
        } else { bandSince = nil; bandWarned = false }
        if let percent, limits.lowPercent > 0 {
            let threshold = Double(limits.lowPercent)
            if percent <= threshold && speed >= 1 {
                if lowSince == nil { lowSince = now }
                if !low, let lowSince, now.timeIntervalSince(lowSince) >= 5 {
                    low = true
                    events.append(.low)
                }
            } else {
                lowSince = nil
                if percent >= threshold + 3 { low = false }
            }
            if low, limits.lowSpeed > 0, speed >= Double(limits.lowSpeed) {
                if !fast, !events.contains(.band(limits.lowSpeed)) { events.append(.speed) }
                fast = true
            } else if !low || speed < Double(limits.lowSpeed - 2) { fast = false }
        } else { lowSince = nil; low = false; fast = false }

        if let amps, limits.sustainedAmps > 0, amps >= Double(limits.sustainedAmps), speed >= 1 {
            if since == nil { since = now }
            if !high, let since, now.timeIntervalSince(since) >= Double(limits.duration) {
                high = true
                events.append(.current)
            }
        } else {
            since = nil
            if (amps ?? 0) < Double(limits.sustainedAmps) * 0.9 || speed < 1 { high = false }
        }
        return events
    }
}

struct CellReading: Codable, Identifiable {
    let id: UUID
    let time: Date
    let packs: [Int: [Double]]
    let cycles: [Int: Int]
    let temperatures: [Int: [Double]]
    let voltage: Double

    init?(_ t: Telemetry, now: Date) {
        guard t.speed < 1, t.voltage > 0, (0...6).contains(now.timeIntervalSince(t.timestamp)),
              !t.bms.isEmpty else { return nil }
        for (index, values) in t.bms {
            guard let stamp = t.cellDates[index], (0...60).contains(now.timeIntervalSince(stamp)),
                  values.count >= 2, values.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        }
        id = UUID()
        time = now
        packs = t.bms
        cycles = t.packCycles
        temperatures = t.packTemperatures
        voltage = t.voltage
    }

    func relativeChange(pack: Int, from other: CellReading) -> [Double]? {
        guard let a = other.packs[pack], let b = packs[pack], a.count == b.count, !a.isEmpty else { return nil }
        let meanShift = (b.reduce(0, +) - a.reduce(0, +)) / Double(a.count)
        return a.indices.map { (b[$0] - a[$0] - meanShift) * 1000 }
    }
}

enum JournalRow {
    static let header = "utc_epoch_s,speed_kmh,voltage_v,current_a,current_estimated,power_w,pwm_pct,controller_c,battery_pct,range_km,cell_low_v,cell_high_v,cell_gap_mv,pack_peak_c,charging,series,capacity_wh\n"
    static func encode(_ t: Telemetry, wheel: KnownWheel, profile: BLEProfile?, percent: Double?, range: Double?, series: Int?) -> String {
        let now = t.timestamp
        let available = t.hasCurrent(profile)
        let charging = available && !t.currentEstimated && t.isCharging
        let cells = t.cellVoltages.filter { $0 > 0 }
        var values: [Double?] = [now.timeIntervalSince1970, t.speed, t.voltage > 0 ? t.voltage : nil, available ? t.current : nil]
        values += [available ? (t.currentEstimated ? 1.0 : 0.0) : nil, available && t.voltage > 0 ? t.power : nil,
                   t.hasPWM(profile) && profile != .inMotionV1 ? t.pwm : nil, t.temperature, percent, range]
        values += [cells.min(), cells.max(), t.maximumCellGap, t.packTemperatures.values.flatMap { $0 }.max()]
        values += [available && !t.currentEstimated ? (charging ? 1.0 : 0.0) : nil,
                   series.map { Double($0) }, range != nil ? wheel.capacityWh : nil]
        return values.map { v in v.flatMap { $0.isFinite ? String($0) : nil } ?? "" }.joined(separator: ",")
    }
}

enum LinkEnd: String {
    case manual, switched, bluetoothUnavailable, lost, demo
    var unexpected: Bool { self == .lost || self == .bluetoothUnavailable }
}

struct LinkObservation: Codable, Identifiable {
    enum Kind: String, Codable {
        case connected, firstSample, silence, resumed, fault, cleared, manual, switched, bluetoothUnavailable, lost
        var title: String {
            switch self {
            case .connected: return "Connexion Bluetooth"
            case .firstSample: return "Première mesure"
            case .silence: return "Mesures interrompues"
            case .resumed: return "Mesures rétablies"
            case .fault: return "Code transmis par la roue"
            case .cleared: return "Code absent de la nouvelle mesure"
            case .manual: return "Déconnexion manuelle"
            case .switched: return "Changement de roue"
            case .bluetoothUnavailable: return "Bluetooth indisponible"
            case .lost: return "Connexion interrompue"
            }
        }
    }
    let id: UUID
    let time: Date
    let kind: Kind
    let code: String?
    let seconds: Double?
    let profile: String?
    let decoded: Int
    let rejected: Int
    let checksumErrors: Int
    let signalDBm: Int?
    let voltage: Double?
    let speed: Double?
}

struct LinkTransitions {
    private(set) var lastSample: Date?
    private(set) var interrupted = false
    private var code: String?
    private let start: Date

    init(start: Date) { self.start = start }

    mutating func check(at date: Date) -> Bool {
        guard !interrupted, let lastSample, date.timeIntervalSince(lastSample) > 3 else { return false }
        interrupted = true
        return true
    }

    mutating func sample(at date: Date, error: String?) -> [(LinkObservation.Kind, Double?)] {
        var result: [(LinkObservation.Kind, Double?)] = []
        if let lastSample {
            let gap = date.timeIntervalSince(lastSample)
            if interrupted || gap > 3 { result.append((.resumed, max(0, gap))) }
        } else { result.append((.firstSample, max(0, date.timeIntervalSince(start)))) }
        interrupted = false
        lastSample = date
        if error != code {
            result.append((error == nil ? .cleared : .fault, nil))
            code = error
        }
        return result
    }
}

enum DashboardLayout {
    static let standard = [0, 1, 2, 3, 4, 5]
    static let endurance = [0, 1, 5, 9, 10, 11, 12, 16, 19]
    static let diagnostic = [4, 3, 6, 8, 13, 14, 15, 17, 18]
    static func parse(_ raw: String) -> [Int] {
        var seen = Set<Int>()
        let ids = raw.split(separator: ",").compactMap { Int($0) }.filter { (0...19).contains($0) && seen.insert($0).inserted }
        return ids.isEmpty ? standard : ids
    }
}

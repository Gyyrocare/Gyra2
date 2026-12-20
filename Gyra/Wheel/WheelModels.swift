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

/// Télémétrie normalisée, quelle que soit la marque.
struct Telemetry: Equatable {
    var lateralCutoff: Int?
    var pedalTiltDegrees: Double?
    var lateralReceived: Date?
    var tiltReceived: Date?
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
    var speedAlarms: [Int] = []
    var controllerModel: String?
    var firmwareCode: Int?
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
    var reportedLimit: Double?         // km/h, si la roue la renvoie
    var bms: [Int: [Double]] = [:]
    var cellDates: [Int: Date] = [:]
    var packInfoDates: [Int: Date] = [:]
    var temperatureDates: [Int: Date] = [:]

    mutating func expirePacks(at now: Date) {
        func stale(_ stamp: Date) -> Bool { !(0...60).contains(now.timeIntervalSince(stamp)) }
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
            packTemperatures[id] = nil; temperatureDates[id] = nil
        }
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
    var cells: Int              // 16S…60S
    /// Vrai quand le propriétaire a choisi la tension (sinon détection automatique).
    var cellsChosen: Bool?
    var capacityWh: Double      // apprise au fil des charges
    var serial: String
    var odometerKm: Double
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

    /// Packs courants : le nombre de cellules est corrigé automatiquement à partir de la tension mesurée.
    static let packs = [16, 20, 24, 30, 32, 36, 40, 42, 50, 56, 60]

    /// Plus petit pack compatible avec une tension mesurée (une batterie pleine fait 4,2 V/cellule).
    static func guessCells(fromVoltage v: Double) -> Int {
        packs.first { Double($0) * 4.25 >= v } ?? 60
    }

    /// Anciennes InMotion (V5, V8, V10, L6, L8, R1, Glide) : protocole « V1 ».
    static func isInMotionV1(name: String) -> Bool {
        let n = name.uppercased().replacingOccurrences(of: "INMOTION ", with: "")
        if n.range(of: "^V1[1-4]", options: .regularExpression) != nil { return false }     // V11 à V14 : V2
        return ["V3", "V5", "V8", "V10", "L6", "L8", "R1", "GLIDE"].contains { n.hasPrefix($0) }
    }

    static func guess(name: String) -> (brand: WheelBrand?, model: String) {
        let n = name.uppercased()
        if n.hasPrefix("NINEBOT") { return (.ninebot, name) }
        if n.hasPrefix("KS-") || n.hasPrefix("KSN") { return (.kingsong, String(name.dropFirst(3))) }
        // Nosfet (Apex, Aero, Aeon…) : nom Bluetooth « NF… ». Même protocole que Leaperkim, mais c’est une Nosfet.
        if n.hasPrefix("NF") || n.contains("NOSFET") { return (.nosfet, name) }
        if n.hasPrefix("V6") || n.hasPrefix("V3") || n.hasPrefix("V1") || n.hasPrefix("V5") || n.hasPrefix("V8") || n.hasPrefix("L6") || n.hasPrefix("L8") || n.hasPrefix("R1")
            || n.hasPrefix("GLIDE") || n.hasPrefix("P6") || n.hasPrefix("V9") || n.contains("INMOTION") { return (.inmotion, name) }
        if n.contains("VESC") || n.contains("FLOAT") || n.hasPrefix("ADV") || n.hasPrefix("XR-V") { return (.vesc, name) }
        if n.contains("LYNX") || n.contains("SHERMAN") || n.contains("PATTON") || n.contains("ABRAMS") || n.contains("ORYX") || n.contains("LK") { return (.leaperkim, name) }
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

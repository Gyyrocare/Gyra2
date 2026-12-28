import Foundation

// Décodeurs des 4 familles de roues, d’après les adaptateurs open source de WheelLog.
//
// ⚠️ VALIDER SUR ROUE : les positions d’octets ci-dessous suivent WheelLog, mais certaines varient
// selon le firmware. Chaque endroit incertain est marqué « VALIDER ». L’écran Atelier › Diagnostic BLE
// affiche les trames brutes pour vérifier rapidement.

protocol WheelProtocol: AnyObject {
    var stats: DecoderStats { get }
    var brand: WheelBrand { get }
    /// La roue renvoie-t-elle sa limite de vitesse ? (InMotion P6 : non, on la réaffirme toutes les 15 s.)
    var reportsLimit: Bool { get }
    /// Ajoute des octets reçus ; retourne true si au moins une trame complète a mis `t` à jour.
    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool
    /// Trames à écrire pour une commande (écrites une par une, à 100 ms d’intervalle).
    func encode(_ cmd: WheelCommand) -> [Data]
    /// Trames à envoyer régulièrement (certaines roues ne parlent que si on les interroge).
    func pollFrames() -> [Data]
}

extension WheelProtocol {
    func pollFrames() -> [Data] { [] }
}

// MARK: - Lecture d’octets

struct Bytes {
    let b: [UInt8]
    init(_ b: [UInt8]) { self.b = b }
    subscript(i: Int) -> UInt8 { b[i] }
    var count: Int { b.count }
    func u16be(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
    func s16be(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(u16be(i)))) }
    func u16le(_ i: Int) -> Int { Int(b[i + 1]) << 8 | Int(b[i]) }
    func s16le(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(u16le(i)))) }
    func u32be(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
    /// Entier 32 bits aux mots de 16 bits inversés (Veteran : distance).
    func u32wordSwappedBE(_ i: Int) -> Int { Int(b[i + 2]) << 24 | Int(b[i + 3]) << 16 | Int(b[i]) << 8 | Int(b[i + 1]) }
    /// Entier 32 bits « Kingsong » : mots inversés, octets petit-boutiste.
    func u32ks(_ i: Int) -> Int { Int(b[i + 1]) << 24 | Int(b[i]) << 16 | Int(b[i + 3]) << 8 | Int(b[i + 2]) }
}

private func ascii(_ s: String) -> Data { Data(s.utf8) }

private extension Array where Element == UInt8 {
    func firstIndex(of pattern: [UInt8]) -> Int? {
        guard count >= pattern.count else { return nil }
        for i in 0...(count - pattern.count) where Array(self[i..<(i + pattern.count)]) == pattern { return i }
        return nil
    }
}

// MARK: - Leaperkim / Veteran (Lynx, Sherman, Patton, Abrams, Oryx, Nosfet)

/// A long GATT write is one application packet. Never split the controller frame.
struct VeteranWriteOptions {
    let direct: Int
    let acknowledged: Int
    enum Route { case direct, acknowledged }
    var maximum: Int { max(direct, acknowledged) }
    func route(bytes: Int) -> Route? {
        guard bytes > 0 else { return nil }
        if bytes <= direct { return .direct }
        if bytes <= acknowledged { return .acknowledged }
        return nil
    }
}

enum VeteranControl: String, CaseIterable {
    case lamp = "Phare"
    case brightness = "Rétroéclairage"
    case unit = "Unité de l’écran"
    case beeper = "Volume des bips"

    var length: Int {
        switch self {
        case .lamp: return 13
        case .brightness: return 20
        case .unit: return 23
        case .beeper: return 28
        }
    }

    enum Block: Equatable { case identity, stale, unavailable, channel(Int) }

    func blocked(_ t: Telemetry, writes: VeteranWriteOptions, now: Date) -> Block? {
        guard let code = t.firmwareCode, let identity = VeteranProtocol.identity(code),
              identity.model == t.controllerModel,
              t.nosfetSeries != nil || (3...10).contains(code / 1000) else { return .identity }
        guard let s = t.veteranSettings, s.firmware == t.firmwareCode,
              (0...15).contains(now.timeIntervalSince(s.received)) else { return .stale }
        let known: Bool
        switch self {
        case .lamp: known = s.light != nil
        case .brightness: known = s.brightness != nil
        case .unit: known = s.display != nil
        case .beeper: known = s.beeper != nil
        }
        guard known else { return .unavailable }
        return writes.route(bytes: length) == nil ? .channel(length) : nil
    }
}

/// A pair must span two separate notifications while stationary.
struct VeteranStoppedTilt: Equatable {
    let hundredths: Int
    let time: Date
    let previous: Date?

    init?(hundredths: Int, at now: Date, prior: VeteranStoppedTilt?) {
        guard (-800...800).contains(hundredths) else { return nil }
        self.hundredths = hundredths
        time = now
        if let prior, prior.hundredths == hundredths,
           now > prior.time, now.timeIntervalSince(prior.time) <= 15 {
            previous = prior.time
        } else { previous = nil }
    }
}

/// Keep angle references local to one peripheral and one firmware revision.
struct VeteranAngleReading {
    let isNosfet: Bool
    let model: String
    let storageKey: String
    let angle: Double?
    let stamp: Date?
    let canRecord: Bool
    let earlierReading: Date?

    init?(_ t: Telemetry, device: UUID, now: Date) {
        guard let code = t.firmwareCode, (501...504).contains(code / 1000) || (3...10).contains(code / 1000),
              let name = VeteranProtocol.identity(code)?.model, t.controllerModel == name else { return nil }
        model = name
        isNosfet = code / 1000 >= 501
        storageKey = (isNosfet ? "gyra.nosfet.angle." : "gyra.leaperkim.angle.") + device.uuidString + "." + String(code)
        stamp = t.tiltReceived
        if let date = t.tiltReceived, (0...15).contains(now.timeIntervalSince(date)),
           let value = t.pedalTiltDegrees, (-8...8).contains(value) {
            angle = value
        } else { angle = nil }
        if let pair = t.veteranStoppedTilt, let stamp, let angle, pair.time == stamp,
           Double(pair.hundredths) / 100 == angle {
            earlierReading = pair.previous
        } else { earlierReading = nil }
        canRecord = earlierReading != nil && t.sampleReceived && t.voltage > 0 && t.speed == 0 &&
            t.errorCode == nil && (0...1).contains(now.timeIntervalSince(t.timestamp))
    }
}

enum VeteranChange: Equatable {
    case hardness(from: Int, to: Int)
    case beeper(Int)
    case lamp(Bool)
    case brightness(Int)
    case display(Int)
}

struct VeteranSettings: Equatable {
    let firmware: Int
    let received: Date
    let light: Bool?
    let brightness: Int?
    let display: Int?
    let beeper: Int?
    let highSpeedMode: Bool?
    let transport: Bool?
    let pwmThreshold: Int?
    let sensitivity: Int?
    let assist: Int?
    let dip: Int?
    let stopSpeedKmh: Int?
    let chargeLimitV: Double?
    let nosfetLowSpeed: Bool?
    let veteranLowBattery: Bool?
    let voltageCorrectionPercent: Double?
    let brakeAlarmPercent: Int?

    init?(_ f: Bytes, firmware: Int, brand: WheelBrand) {
        let series = firmware / 1000
        guard f.count >= 73, f[46] == 8,
              (brand == .nosfet && (501...504).contains(series)) ||
              (brand == .leaperkim && (3...10).contains(series)) else { return nil }
        func percent(_ index: Int) -> Int? { f[index] <= 100 ? Int(f[index]) : nil }
        self.firmware = firmware
        received = .now
        light = f[47] <= 1 ? f[47] == 1 : nil
        brightness = percent(55)
        display = f[58] <= 1 ? Int(f[58]) : nil
        highSpeedMode = f[61] <= 1 ? f[61] == 1 : nil
        transport = f[57] <= 1 ? f[57] == 1 : nil
        beeper = percent(63)
        pwmThreshold = (30...100).contains(f[53]) ? Int(f[53]) : nil
        sensitivity = percent(50)
        assist = percent(66)
        dip = percent(68)
        let lk = brand == .leaperkim
        stopSpeedKmh = lk && (10...120).contains(f[52]) ? Int(f[52]) : nil
        // Do not infer a base voltage when the controller returns 0x80.
        let nf = brand == .nosfet && firmware % 100 != 0
        nosfetLowSpeed = nf && f[60] <= 1 ? f[60] == 1 : nil
        let knownLK = lk && [50, 60, 70].contains(firmware / 100) && firmware % 100 != 0
        veteranLowBattery = knownLK && f[60] <= 1 ? f[60] == 1 : nil
        let trim = Int(Int8(bitPattern: f[59]))
        voltageCorrectionPercent = (nf || knownLK) && (-15...15).contains(trim) ? Double(trim) / 10 : nil
        // NOSFET reports a whole-volt base and a decivolt offset. Use only
        // the reported base. This display value never alters the battery profile.
        if (lk || nf), f[64] <= 120, f[65] != 128, f[65] > 0,
           let cells = VeteranProtocol.identity(firmware)?.cells {
            let volts = Double(f[65]) + Double(f[64]) / 10
            let cell = volts / Double(cells)
            let plausible = nf ? (3.5...4.2).contains(cell) : (3.5...4.25).contains(cell)
            chargeLimitV = plausible ? volts : nil
        } else { chargeLimitV = nil }
        brakeAlarmPercent = lk && f.count >= 74 && (80...125).contains(f[69]) ? Int(f[69]) : nil
    }

    // LeaperKim hardware catalogue v9. Continuous adjustment is specific
    // to 0050, 0060 and 0070, not every controller using the same page.
    var continuousHardness: Int? {
        guard [50, 60, 70].contains(firmware / 100), firmware % 100 > 0 else { return nil }
        return sensitivity
    }

    func matches(_ change: VeteranChange) -> Bool {
        switch change {
        case .hardness(_, let target): return continuousHardness == target
        case .beeper(let value): return beeper == value
        case .lamp(let value): return light == value
        case .brightness(let value): return brightness == value
        case .display(let value): return display == value
        }
    }

    func packet(_ change: VeteranChange) -> Data? {
        guard (0...15).contains(Date().timeIntervalSince(received)), !matches(change) else { return nil }
        var channel: UInt8 = 0x64
        var payload: [UInt8]
        switch change {
        case .hardness(let original, let target):
            guard continuousHardness == original, (0...100).contains(target),
                  abs(target - original) <= 5 else { return nil }
            payload = [1, 2, 0x80, 0x80, 0x80, UInt8(target)]
        case .beeper(let level):
            guard let beeper, (1...100).contains(level), abs(level - beeper) <= 5 else { return nil }
            payload = [1, 2] + [UInt8](repeating: 0x80, count: 16) + [UInt8(level)]
        case .lamp(let on):
            guard light != nil else { return nil }
            let series = firmware / 1000
            let revision = firmware % 100
            let modern = (8...10).contains(series) || (series == 7 && revision > 1) ||
                         (series == 6 && revision > 6)
            channel = modern ? 0x64 : 0x6B
            payload = [1, modern ? 0 : 0x80, 0x80, on ? 1 : 0]
        case .brightness(let value):
            guard brightness != nil, (1...100).contains(value) else { return nil }
            payload = [1, 2] + [UInt8](repeating: 0x80, count: 8) + [UInt8(value)]
        case .display(let mode):
            guard display != nil, (0...1).contains(mode) else { return nil }
            payload = [1, 2] + [UInt8](repeating: 0x80, count: 11) + [UInt8(mode)]
        }
        var bytes: [UInt8] = [0x4C, channel, 0x41, 0x70, UInt8(payload.count + 9)]
        bytes += payload
        let crc = VeteranProtocol.crc32(bytes[...])
        for shift in [24,16,8,0] { bytes.append(UInt8(truncatingIfNeeded: crc >> shift)) }
        return Data(bytes)
    }
}

final class VeteranProtocol: WheelProtocol {
    private(set) var stats = DecoderStats()
    /// Leaperkim ou Nosfet (même protocole, marque affichée selon le nom Bluetooth).
    let brand: WheelBrand
    init(brand: WheelBrand = .leaperkim) { self.brand = brand }
    let reportsLimit = true
    private var buf: [UInt8] = []
    static func identity(_ raw: Int) -> (model: String, cells: Int?)? {
        switch raw / 1000 {
        case 1: return (raw % 1000 / 100 == 1 ? "Sherman Max" : "Sherman", nil)
        case 2: return ("Abrams", nil)
        case 3: return ("Sherman S", nil)
        case 4: return ("Patton", nil)
        case 5: return ("Lynx", 36)
        case 6: return ("Sherman L", 36)
        case 7: return ("Patton S", 30)
        case 8: return ("Oryx", 42)
        case 9: return ("Lynx S", 36)
        case 10: return ("Sherman P", 42)
        case 501: return ("Apex", 36)
        case 502: return ("Aero", 30)
        case 503: return ("Aeon", 36)
        case 504: return ("Xeno", 30)
        default: return nil
        }
    }

    // CRC-32/ISO-HDLC over header and payload, stored big-endian.
    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var crc = UInt32.max
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB88320 : 0)
            }
        }
        return ~crc
    }

    private let header: [UInt8] = [0xDC, 0x5A, 0x5C]
    /// Tensions des cellules par BMS (pack A, pack B), reçues par pages de 15.
    // Never expose the temporary buffer to the UI, history or imbalance alerts.
    private struct PackCycle {
        let start: Date
        var next = 1
        var cells: [Double]
    }
    private var cycles: [Int: PackCycle] = [:]
    // Only the offline recording reader installs this observer.
    var onRecordedPage: ((Bytes) -> Void)?
    var recordedPackTime: Date?
    var hasPartialPage: Bool { !buf.isEmpty }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        buf += data
        var updated = false
        let notificationTime = recordedPackTime ?? Date()
        while true {
            guard let h = buf.firstIndex(of: header) else { buf = Array(buf.suffix(2)); break }
            if h > 0 { buf.removeFirst(h) }
            guard buf.count >= 4 else { break }
            let total = 4 + Int(buf[3])
            guard total >= 36 else { stats.rejected += 1; buf.removeFirst(3); continue }
            guard buf.count >= total else { break }
            let f = Bytes(Array(buf[0..<total]))
            if total >= 51, Self.crc32(f.b.dropLast(4)) != UInt32(f.u32be(total - 4)) {
                stats.checksumFailure()
                buf.removeFirst(3)
                continue
            }
            buf.removeFirst(total)
            t.voltage = Double(f.u16be(4)) / 100
            t.speed = abs(Double(f.s16be(6)) / 10)
            t.tripReceived = true
            t.tripDistance = Double(f.u32wordSwappedBE(8)) / 1000
            t.totalDistance = Double(f.u32wordSwappedBE(12)) / 1000
            let raw = Int(f[30]) << 16 | f.u16be(28)
            if t.firmwareCode != raw || total < 51 || t.voltage <= 0 || t.speed != 0 || t.errorCode != nil {
                t.veteranStoppedTilt = nil
            }
            if let previous = t.firmwareCode, previous != raw {
                cycles.removeAll()
                t.packReception.removeAll()
                t.packCurrentMagnitude.removeAll()
                t.packCurrentDate = nil
                t.packTemperatures.removeAll()
                t.nosfetRawProbes.removeAll()
                t.temperatureDates.removeAll()
                t.bms.removeAll()
                t.cellDates.removeAll()
                t.cellVoltages = []
                t.cellPacks = 0
            }
            if t.firmwareCode != raw || total < 51 || t.voltage <= 0 {
                t.lateralCutoff = nil
                t.pedalTiltDegrees = nil
                t.lateralReceived = nil
                t.tiltReceived = nil
                t.veteranSettings = nil
                t.lightOn = nil
            }
            if total >= 54, t.voltage > 0, Self.identity(raw) != nil {
                if f[46] == 2 {
                    t.lateralCutoff = (35...75).contains(f[47]) ? Int(f[47]) : nil
                    t.lateralReceived = .now
                } else if (f[46] == 0 || f[46] == 4), total >= 73 {
                    let hundredths = f.s16be(67)
                    t.pedalTiltDegrees = (-800...800).contains(hundredths) ? Double(hundredths) / 100 : nil
                    let measured = notificationTime
                    t.tiltReceived = measured
                    if (brand == .nosfet && (501...504).contains(raw / 1000)) ||
                        (brand == .leaperkim && (3...10).contains(raw / 1000)), t.speed == 0, t.errorCode == nil {
                        t.veteranStoppedTilt = VeteranStoppedTilt(hundredths: hundredths, at: measured, prior: t.veteranStoppedTilt)
                    }
                }
            }
            if total >= 51, t.voltage > 0, f[46] == 8 {
                t.veteranSettings = VeteranSettings(f, firmware: raw, brand: brand)
                t.lightOn = t.veteranSettings?.light
            }
            t.controllerModel = Self.identity(raw)?.model
            t.firmwareVersion = t.controllerModel == nil ? nil : "\(raw / 1000).\(raw / 100 % 10).\(raw % 100)"
            let alarm = f.u16be(24)
            t.controllerSpeedAlarm = t.controllerModel != nil && (1...1999).contains(alarm) ? Double(alarm) / 10 : nil
            switch t.controllerModel == nil ? 0 : f[31] {
            case 1: t.pedals = .soft
            case 2: t.pedals = .medium
            case 3: t.pedals = .hard
            default: t.pedals = nil
            }
            // LK ride level, physical attitude and battery status belong to the
            // main frame, independently of the pedal setting on pages 0 and 4.
            t.leaperKimPose = nil
            t.leaperKimBatteryHot = nil
            t.leaperKimRideLevel = nil
            if brand == .leaperkim, (3...10).contains(raw / 1000), raw % 100 != 0,
               total >= 51, t.voltage > 0 {
                let pose = f.s16be(32)
                if (-18000...18000).contains(pose) { t.leaperKimPose = Double(pose) / 100 }
                switch f.u16be(36) {
                case 111: t.leaperKimBatteryHot = false
                case 100, 101, 110: t.leaperKimBatteryHot = true
                default: break
                }
                if [50, 60, 70].contains(raw / 100), (100...200).contains(Int(f[31])) {
                    t.leaperKimRideLevel = Int(f[31]) - 100
                }
            }
            t.firmwareCode = raw
            t.phaseCurrent = Double(f.s16be(16)) / (raw / 1000 >= 3 ? -10 : 10)
            t.temperature = Double(f.s16be(18)) / 100
            t.limitReceived = total >= 51 && t.voltage > 0 ? notificationTime : nil
            let tiltback = f.u16be(26)
            t.reportedLimit = (1...1999).contains(tiltback) ? Double(tiltback) / 10 : nil
            // Byte 30 belongs to the identity, not to the pedal setting.
            t.pwmReceived = f.u16be(34) > 0
            t.pwm = min(100, Double(f.u16be(34)) / 100)
            // Le courant batterie n’est pas envoyé : estimation à partir du courant moteur.
            t.currentEstimated = true
            t.current = t.phaseCurrent * t.pwm / 100
            onRecordedPage?(f)
            let packTime = recordedPackTime ?? Date()
            readPackSensors(f, into: &t, now: packTime)
            readCells(f, total: total, into: &t, now: packTime)
            t.sampleReceived = true
            t.timestamp = .now
            stats.decoded += 1; updated = true
        }
        return updated
    }

    // These are absolute pack readings, separate from signed traction current.
    private func readPackSensors(_ f: Bytes, into t: inout Telemetry, now: Date) {
        guard let code = t.firmwareCode, t.voltage > 0, f.count >= 63 else { return }
        let nosfet = brand == .nosfet && t.nosfetSeries != nil
        guard nosfet || (brand == .leaperkim && [50, 60, 70].contains(code / 100)) else { return }
        switch f[46] {
        case 0, 4:
            guard f.count >= 77 else { return }
            t.packCurrentMagnitude.removeAll()
            for pack in 0...1 {
                let raw = f.s16be(69 + pack * 2)
                if raw != -32768 && raw != 32767 {
                    t.packCurrentMagnitude[pack] = Double(abs(raw)) / 100
                }
            }
            t.packCurrentDate = t.packCurrentMagnitude.isEmpty ? nil : now
        case 3, 7:
            let pack = Int(f[46]) / 4
            let raw = (0..<6).map { f.s16be(47 + 2 * $0) }
            if nosfet {
                let usable = raw.contains(where: { $0 != 0 }) &&
                    raw.allSatisfy { $0 != -32768 && $0 != 32767 }
                t.nosfetRawProbes[pack] = usable ? raw : nil
                t.temperatureDates[pack] = usable ? now : nil
                return
            }
            guard raw.contains(where: { $0 != 0 }), raw.allSatisfy({ (-5000...12500).contains($0) }) else {
                t.packTemperatures[pack] = nil
                t.temperatureDates[pack] = nil
                return
            }
            t.packTemperatures[pack] = raw.map { Double($0) / 100 }
            t.temperatureDates[pack] = now
        default: break
        }
    }

    /// Trames longues (BMS intelligent, vérifié sur Nosfet NF8550) : l’octet 46 donne la page.
    /// Pages 1/2 et 5/6 à partir de 53, pages 3/7 à partir de 59.
    /// Priorité au modèle. Le repli à l’octet 52 reste à confirmer selon le firmware.
    private func readCells(_ f: Bytes, total: Int, into t: inout Telemetry, now: Date) {
        guard total >= 51 else { return }
        let page = Int(f[46])
        guard [1, 2, 3, 5, 6, 7].contains(page) else { return }
        let pack = page / 4
        let part = page % 4
        let knownCount = Self.identity(t.firmwareCode ?? 0)?.cells
        if let n = knownCount, (part - 1) * 15 >= n { return }
        if part == 1 {
            cycles[pack] = nil
            t.packReception[pack] = nil
            let n = knownCount ?? (total >= 57 ? Int(f[52]) : 0)
            guard (8...42).contains(n) else { return }
            cycles[pack] = PackCycle(start: now, cells: Array(repeating: 0, count: n))
            t.packReception[pack] = PackReception(started: now, received: 0, expected: n)
        }
        // Consume once. A duplicate tail, an extra page on 30S or a broken
        // sequence must never refresh the age of a previous measurement.
        guard var cycle = cycles.removeValue(forKey: pack) else {
            if let n = knownCount, t.packReception[pack] == nil, t.bms[pack] == nil {
                t.packReception[pack] = PackReception(started: now, received: 0, expected: n, issue: .missingPage)
            }
            return
        }
        guard cycle.next == part else {
            t.packReception[pack]?.issue = .missingPage
            return
        }
        guard (0...10).contains(now.timeIntervalSince(cycle.start)) else {
            t.packReception[pack]?.issue = .timeout
            return
        }
        let base = (part - 1) * 15
        let offset = part == 3 ? 59 : 53
        let length = min(15, cycle.cells.count - base)
        guard length > 0, offset + 2 * length <= total - 4 else {
            t.packReception[pack]?.issue = .truncated
            stats.rejected += 1
            return
        }
        for k in 0..<length {
            let mv = f.u16be(offset + 2 * k)
            guard (2001...4499).contains(mv) else {
                t.packReception[pack]?.issue = .invalidCell(base + k + 1)
                stats.rejected += 1
                return
            }
            cycle.cells[base + k] = Double(mv) / 1000
        }
        if base + length < cycle.cells.count {
            t.packReception[pack] = PackReception(started: cycle.start, received: base + length, expected: cycle.cells.count)
            cycle.next += 1
            cycles[pack] = cycle
            return
        }
        t.packReception[pack] = nil
        t.bms[pack] = cycle.cells
        t.cellDates[pack] = now
        let full = t.bms.keys.sorted().compactMap { t.bms[$0] }
        t.cellVoltages = full.flatMap { $0 }
        t.cellPacks = full.count
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        switch cmd {
        case .horn: return [ascii("b")]
        case .light: return [] // Explicit page 8 commands only.
        case .pedals(let m): return [ascii(["hard": "SETh", "medium": "SETm", "soft": "SETs"][m.rawValue]!)]
        case .setSpeedLimit(let kmh):
            // VALIDER : reprendre ici la trame exacte de bridage utilisée par LynxDash pour Leaperkim.
            // Ce gabarit (commande texte + valeur ×10) est un point de départ à confirmer sur la Lynx S.
            return [ascii(String(format: "SETSPEED%03d", kmh * 10))]
        case .requestSettings, .keepAlive, .lock: return []
        }
    }
}

// MARK: - Begode / Gotway / Extreme Bull

/// Collect consecutive cell pages independently for each pack. Incomplete
/// cycles never replace complete readings or refresh their timestamp.
private struct CellPageBuffer {
    private struct Cycle {
        let start: Date
        let count: Int
        var voltages: [Double] = []
    }
    private var pending: [Int: Cycle] = [:]

    mutating func accept(pack: Int, base: Int, count: Int, mv: [Int],
                         time: Date, into t: inout Telemetry) {
        if base == 0 {
            pending[pack] = Cycle(start: time, count: count)
            t.packReception[pack] = PackReception(started: time, received: 0, expected: count)
        }
        guard var cycle = pending.removeValue(forKey: pack) else {
            if t.bms[pack] == nil && t.packReception[pack] == nil {
                t.packReception[pack] = PackReception(started: time, received: 0, expected: count, issue: .missingPage)
            }
            return
        }
        guard cycle.count == count, cycle.voltages.count == base else {
            t.packReception[pack]?.issue = .missingPage
            return
        }
        guard (0...10).contains(time.timeIntervalSince(cycle.start)) else {
            t.packReception[pack]?.issue = .timeout
            return
        }
        for value in mv {
            guard (2001...4499).contains(value) else {
                t.packReception[pack]?.issue = .invalidCell(cycle.voltages.count + 1)
                return
            }
            cycle.voltages.append(Double(value) / 1000)
        }
        guard cycle.voltages.count == count else {
            pending[pack] = cycle
            t.packReception[pack] = PackReception(started: cycle.start, received: cycle.voltages.count, expected: count)
            return
        }
        t.packReception[pack] = nil
        t.bms[pack] = cycle.voltages
        t.cellDates[pack] = cycle.start
        t.cellVoltages = t.bms.keys.sorted().flatMap { t.bms[$0] ?? [] }
        t.cellPacks = t.bms.count
    }
}

struct BegodeSettings: Equatable {
    let received = Date()
    let deviceType: Int
    let displayMiles: Bool
    let alarmProfile: Int?
    var alarmDescription: String? {
        switch alarmProfile {
        case 0: return "Toutes activées"
        case 1: return "Niveau 1 désactivé"
        case 2: return "Niveau 2 désactivé"
        default: return nil
        }
    }
    let tiltLevel: Int?
    let ambientMode: Int?
    let tiltbackSpeed: Int?
    let lightMode: UInt8?

    func lampPacket(device: Int, on: Bool, now: Date) -> Data? {
        guard deviceType == device, (1...32767).contains(device), device != 8, device != 205,
              (0...3).contains(now.timeIntervalSince(received)),
              let mode = lightMode, mode <= 2, on == (mode == 0) else { return nil }
        return Data([on ? 0x51 : 0x45])
    }

    init?(_ f: Bytes) {
        guard f.count == 24, f[18] == 4, f[19] == 24 else { return nil }
        deviceType = f.u16be(16)
        displayMiles = f[7] & 1 != 0
        let alarm = (f.u16be(6) >> 10) & 3
        alarmProfile = alarm < 3 ? alarm : nil
        let level = (f.u16be(6) >> 7) & 3
        tiltLevel = level < 3 ? level : nil
        let band = f.u16be(12)
        ambientMode = band <= 9 ? band : nil
        let speed = f.u16be(10)
        tiltbackSpeed = (1...100).contains(speed) ? speed : nil
        lightMode = deviceType != 8 && f[15] <= 3 ? f[15] : nil
    }
}

final class GotwayProtocol: WheelProtocol {
    private(set) var stats = DecoderStats()
    private var packPages = CellPageBuffer()
    var recordedPackTime: Date?
    private var lastElectrical: Date?
    let brand = WheelBrand.gotway
    let reportsLimit = true
    private var buf: [UInt8] = []

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        buf += data
        var updated = false
        while buf.count >= 24 {
            guard let h = buf.firstIndex(of: [0x55, 0xAA]) else { buf = Array(buf.suffix(1)); break }
            if h > 0 { buf.removeFirst(h); continue }
            let f = Bytes(Array(buf[0..<24]))
            guard f[20] == 0x5A, f[21] == 0x5A, f[22] == 0x5A, f[23] == 0x5A else { stats.rejected += 1; buf.removeFirst(2); continue }
            buf.removeFirst(24)
            // Les Begode envoient la tension d’un pack 16S (67,2 V) : on la remet à l’échelle du vrai pack.
            let scale = Double(cells == 10 ? 10 : max(16, cells)) / 16
            switch f[18] {
            case 0x00:
                let rawVoltage = Double(f.u16be(2)) / 100
                let temp = Double(f.s16be(12)) / 340 + 36.53
                guard (40...72).contains(rawVoltage), abs(Double(f.s16be(4)) * 0.036) <= 200,
                      abs(f.s16be(10)) <= 30000, (-20...90).contains(temp) else {
                    stats.rejected += 1
                    continue
                }
                t.voltage = rawVoltage * scale
                t.speed = abs(Double(f.s16be(4)) * 3.6 / 100)
                t.tripReceived = true
                t.tripDistance = Double(f.u16be(8)) / 1000
                t.phaseCurrent = Double(f.s16be(10)) / 100
                t.temperature = temp     // capteur MPU6050 ; VALIDER pour MPU6500
                // Offset 14 is a bit field on some firmware. Only use type 7 here.
                if let lastElectrical, Date().timeIntervalSince(lastElectrical) > 3 {
                    t.pwmReceived = false
                    t.currentReceived = false
                }
                t.sampleReceived = true
                t.timestamp = .now
                stats.decoded += 1; updated = true
            case 2, 3, 5, 6:
                let pack = Int(f[18]) - (f[18] < 4 ? 2 : 3)
                let base = Int(f[19]) * 8
                guard (8...60).contains(cells), base < cells else { stats.rejected += 1; continue }
                let values = (0..<min(8, cells - base)).map { f.u16be(2 + 2 * $0) }
                packPages.accept(pack: pack, base: base, count: cells, mv: values,
                                 time: recordedPackTime ?? Date(), into: &t)
                stats.decoded += 1
                updated = true
            case 7:
                t.current = Double(f.s16be(2)) / 100
                t.currentReceived = true
                let duty = abs(f.s16be(8))
                t.pwmReceived = duty <= 100 && (duty > 0 || t.pwmReceived)
                if t.pwmReceived { t.pwm = Double(duty) }
                lastElectrical = .now
                stats.decoded += 1
                updated = true
            case 0x04:
                t.totalDistance = Double(f.u32be(2)) / 1000
                let settings = f.u16be(6)
                t.begodeSettings = BegodeSettings(f)
                if let page = t.begodeSettings {
                    t.pedals = [PedalMode.soft, .medium, .hard][safe: settings >> 13]
                    t.lightOn = page.lightMode.map { $0 != 0 }
                } else {
                    t.pedals = [PedalMode.hard, .medium, .soft][safe: (settings >> 13) & 0x3]
                    t.lightOn = nil
                }
                // Limit interpretation needs the firmware identifier.
                stats.decoded += 1; updated = true
            default: break
            }
        }
        return updated
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        switch cmd {
        case .horn: return [ascii("b")]
        case .light(let on): return [ascii(on ? "Q" : "E")]
        case .pedals(let m): return [ascii(["hard": "h", "medium": "f", "soft": "s"][m.rawValue]!)]
        case .setSpeedLimit(let kmh):
            let k = max(1, min(99, kmh))
            return [ascii("W"), ascii("Y"), Data([UInt8(48 + k / 10)]), Data([UInt8(48 + k % 10)]), ascii("b")]
        case .requestSettings, .keepAlive, .lock: return []
        }
    }
}

// MARK: - Kingsong

final class KingsongProtocol: WheelProtocol {
    private(set) var stats = DecoderStats()
    let brand = WheelBrand.kingsong
    let reportsLimit = true
    private var buf: [UInt8] = []
    private var packPages = CellPageBuffer()
    private var validSamples = 0
    private var askedName = false
    private var requestedDetails = false
    private(set) var identified = false
    private var nextReads: [UInt8] = []
    private var pendingReplies: [UInt8: Date] = [:]
    private static let supported = Set(["KS-14S", "KS-14M", "KS-14D", "KS-18L", "KS-18XL",
                                        "KS-16X", "KS-S16", "KS-S18", "KS-S19", "KS-S22",
                                        "KS-F18", "KS-F22", "KS-F22P"])

    func refreshDetails() {
        guard identified, validSamples >= 2 else { return }
        nextReads = [0x98, KSDecoration.magic.query, KSDecoration.spectra.query, 0x5B,
                     KSDecoration.magic.modeQuery, KSDecoration.spectra.modeQuery, 0x54]
        requestedDetails = true
    }

    func pollFrames() -> [Data] {
        guard validSamples >= 2 else { return [] }
        if !askedName {
            askedName = true
            if !identified { return [frame(0x9B)] }
        }
        guard identified else { return [] }
        if !requestedDetails { refreshDetails() }
        guard !nextReads.isEmpty else { return [] }
        let query = nextReads.removeFirst()
        return [query == 0x54 ? frame(0x54, [15: 0xF2]) : frame(query)]
    }

    // Only the transport (or offline replay) can mark a query as sent.
    func didSend(_ packet: Data, at time: Date) {
        guard identified else { return }
        if packet == frame(0x54, [15: 0xF2]) { pendingReplies[0x54] = time }
        if packet == frame(0x5B) { pendingReplies[0x5C] = time }
        for kind in KSDecoration.allCases {
            if packet == frame(kind.query) { pendingReplies[kind.reply] = time }
            if packet == frame(kind.modeQuery) { pendingReplies[kind.modeReply] = time }
        }
    }

    func decorationPacket(_ kind: KSDecoration, enabled: Bool, sample: Telemetry) -> Data? {
        guard identified, validSamples >= 2, let state = sample.decorations[kind],
              state.enabled != enabled, (0...30).contains(Date().timeIntervalSince(state.received)) else { return nil }
        return frame(kind.command, [2: kind.value(enabled)])
    }

    func palettePacket(_ original: KSPalette, slot: Int, rgb: Int, sample: Telemetry) -> Data? {
        guard identified, validSamples >= 2, sample.ledPalette == original,
              (0...30).contains(Date().timeIntervalSince(original.received)),
              let colors = original.replacing(slot, with: rgb) else { return nil }
        var result = frame(0x59)
        for (index, color) in colors.enumerated() {
            result[2 + 3 * index] = UInt8(truncatingIfNeeded: color >> 16)
            result[3 + 3 * index] = UInt8(truncatingIfNeeded: color >> 8)
            result[4 + 3 * index] = UInt8(truncatingIfNeeded: color)
        }
        return result
    }

    func voicePacket(_ enabled: Bool, preserving mode: KSHeadlight, sample: Telemetry) -> Data? {
        let target: UInt8 = enabled ? 0 : 1
        guard identified, validSamples >= 2, let current = sample.ksHeadlight,
              current.mode == mode, current.voiceByte <= 1, current.voiceByte != target,
              (0...3).contains(Date().timeIntervalSince(current.received)) else { return nil }
        return frame(0x73, [2: mode.rawValue, 3: target])
    }

    func headlightPacket(_ target: KSHeadlight, preserving voice: UInt8, sample: Telemetry) -> Data? {
        guard identified, validSamples >= 2, let current = sample.ksHeadlight,
              voice <= 1, current.voiceByte == voice, current.mode != target,
              (0...3).contains(Date().timeIntervalSince(current.received)) else { return nil }
        return frame(0x73, [2: target.rawValue, 3: voice])
    }

    func modePacket(_ kind: KSDecoration, target: KSMode, sample: Telemetry) -> Data? {
        guard identified, validSamples >= 2, let current = sample.decorationModes[kind],
              target != current.mode, (0...30).contains(Date().timeIntervalSince(current.received)) else { return nil }
        return frame(kind.modeCommand, [2: target.rawValue])
    }

    func requestMode(_ kind: KSDecoration) {
        nextReads.removeAll { $0 == kind.modeQuery }
        nextReads.insert(kind.modeQuery, at: 0)
        pendingReplies[kind.modeReply] = nil
    }

    func requestBrightness() {
        nextReads.removeAll { $0 == 0x54 }
        nextReads.insert(0x54, at: 0)
        pendingReplies[0x54] = nil
    }

    func brightnessPacket(_ target: Int, from original: Int, sample: Telemetry) -> Data? {
        guard identified, validSamples >= 2, sample.headlightBrightness == original,
              let read = sample.brightnessReceived, (0...30).contains(Date().timeIntervalSince(read)),
              (1...100).contains(target), (1...5).contains(abs(target - original)) else { return nil }
        return frame(0x54, [4: UInt8(target), 14: 1, 15: 0xF2])
    }

    func requestPalette() {
        nextReads.removeAll { $0 == 0x5B }
        nextReads.insert(0x5B, at: 0)
        pendingReplies[0x5C] = nil
    }

    func requestReadback(_ kind: KSDecoration) {
        nextReads.removeAll { $0 == kind.query }
        nextReads.insert(kind.query, at: 0)
        pendingReplies[kind.reply] = nil
    }

    private var outputReceived: Date?
    private var alarms: (UInt8, UInt8, UInt8) = (0, 0, 0)

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        feed(data, into: &t, cells: cells, at: .now)
    }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int, at now: Date) -> Bool {
        buf += data
        var updated = false
        while buf.count >= 20 {
            guard let h = buf.firstIndex(of: [0xAA, 0x55]) else { buf = Array(buf.suffix(1)); break }
            if h > 0 { buf.removeFirst(h); continue }
            let f = Bytes(Array(buf[0..<20]))
            buf.removeFirst(20)
            switch f[16] {
            case 0x52, 0x4D:
                guard let kind = KSDecoration.allCases.first(where: { $0.modeReply == f[16] }),
                      identified, let mode = KSMode(rawValue: f[2]), f[18] == 90, f[19] == 90,
                      let sent = pendingReplies.removeValue(forKey: f[16]),
                      (0...3).contains(now.timeIntervalSince(sent)) else {
                    stats.rejected += 1
                    continue
                }
                t.decorationModes[kind] = KSModeState(mode: mode, received: now)
                stats.decoded += 1
                updated = true
            case 0x5C:
                guard identified, f[18] == 90, f[19] == 90,
                      let sent = pendingReplies.removeValue(forKey: 0x5C),
                      (0...3).contains(now.timeIntervalSince(sent)) else {
                    stats.rejected += 1
                    continue
                }
                var colors: [Int] = []
                for i in stride(from: 2, through: 11, by: 3) {
                    colors.append((Int(f[i]) << 16) | (Int(f[i + 1]) << 8) | Int(f[i + 2]))
                }
                t.ledPalette = KSPalette(colors: colors, received: now)
                stats.decoded += 1
                updated = true
            case 0x6E, 0x4A:
                guard let kind = KSDecoration.allCases.first(where: { $0.reply == f[16] }),
                      identified, f[2] <= 1, f[18] == 0x5A, f[19] == 0x5A,
                      let sent = pendingReplies.removeValue(forKey: f[16]),
                      (0...3).contains(now.timeIntervalSince(sent)) else {
                    stats.rejected += 1
                    continue
                }
                t.decorations[kind] = KSDecorationState(enabled: f[2] == kind.value(true), received: now)
                stats.decoded += 1
                updated = true
            case 0x54:
                guard identified, (1...100).contains(f[4]), f[14] == 0, f[17] == 20, f[18] == 90, f[19] == 90,
                      let sent = pendingReplies.removeValue(forKey: 0x54),
                      (0...3).contains(now.timeIntervalSince(sent)) else { stats.rejected += 1; continue }
                t.brightnessReceived = now
                t.headlightBrightness = Int(f[4])
                stats.decoded += 1
                updated = true
            case 0xBB:
                let name = String(decoding: f.b[2..<16].prefix(while: { $0 != 0 }), as: UTF8.self)
                let parts = name.split(separator: "-")
                guard parts.count == 3, parts[0] == "KS", let code = Int(parts[2]), (0...9999).contains(code) else {
                    stats.rejected += 1
                    continue
                }
                let model = "KS-" + String(parts[1])
                let known = Self.supported.contains(model) && code > 0 && f[18] == 0x5A && f[19] == 0x5A
                let version = String(format: "%d.%02d", code / 100, code % 100)
                if let old = t.controllerModel, old != model || version != t.firmwareVersion {
                    packPages = CellPageBuffer()
                    t.bms.removeAll()
                    t.packReception.removeAll()
                    t.cellDates.removeAll()
                    t.cellVoltages.removeAll()
                    t.cellPacks = 0
                    t.packInfoDates.removeAll()
                    t.packStatus.removeAll()
                    t.packCycles.removeAll()
                    t.temperatureDates.removeAll()
                    t.packTemperatures.removeAll()
                    t.ksProbeNumbers.removeAll()
                }
                if !known || model != t.controllerModel || version != t.firmwareVersion {
                    outputReceived = nil
                    t.pwmReceived = false
                    t.pwm = 0
                    alarms = (0, 0, 0)
                    t.headlightBrightness = nil
                    t.brightnessReceived = nil
                    t.speedAlarms = []
                    t.reportedLimit = nil
                    t.limitReceived = nil
                    t.ksHeadlight = nil
                    t.decorationModes.removeAll()
                    t.ledPalette = nil
                    t.decorations.removeAll()
                    pendingReplies.removeAll()
                    nextReads.removeAll()
                    requestedDetails = false
                }
                identified = known
                t.controllerModel = model
                t.firmwareVersion = version
                stats.decoded += 1
                updated = true
            case 0xB3:
                let bytes = Array(f.b[2..<16]) + Array(f.b[17..<20])
                let serial = bytes.prefix(while: { $0 != 0 })
                guard !serial.isEmpty, serial.allSatisfy({ (32...126).contains($0) }) else {
                    stats.rejected += 1
                    continue
                }
                t.controllerSerial = String(decoding: serial, as: UTF8.self)
                stats.decoded += 1
                updated = true
            case 0xF1, 0xF2:
                let pack = Int(f[16]) - 0xF1
                let page = Int(f[17])
                switch page {
                case 0:
                    t.packInfoDates[pack] = now
                    t.packStatus[pack] = KSPackStatus(f)
                    let cycles = f.s16le(10)
                    t.packCycles[pack] = cycles >= 0 ? cycles : nil
                case 1:
                    let values = (0..<6).map { Double(f.s16le(2 + 2 * $0) - 2730) / 10 }
                    let valid = values.indices.filter { (-50...125).contains(values[$0]) }
                    t.temperatureDates[pack] = valid.isEmpty ? nil : now
                    t.ksProbeNumbers[pack] = valid.isEmpty ? nil : valid.map { $0 + 1 }
                    t.packTemperatures[pack] = valid.isEmpty ? nil : valid.map { values[$0] }
                case 2...6:
                    let base = (page - 2) * 7
                    guard (8...35).contains(cells), base < cells else { continue }
                    let values = (0..<min(7, cells - base)).map { f.u16le(2 + 2 * $0) }
                    packPages.accept(pack: pack, base: base, count: cells, mv: values, time: now, into: &t)
                default: continue
                }
                stats.decoded += 1
                updated = true
            case 0xA9:
                guard (1000...30000).contains(f.u16le(2)), abs(f.s16le(4)) <= 20000 else {
                    stats.rejected += 1
                    continue
                }
                if f[17] == 20 && f[18] == 90 && f[19] == 90 { validSamples = min(2, validSamples + 1) }
                t.voltage = Double(f.u16le(2)) / 100
                if let outputReceived, !(0...3).contains(now.timeIntervalSince(outputReceived)) {
                    t.pwmReceived = false
                    t.pwm = 0
                    self.outputReceived = nil
                }
                t.speed = abs(Double(f.s16le(4)) / 100)
                t.totalDistance = Double(f.u32ks(6)) / 1000
                t.current = Double(f.s16le(10)) / 100
                t.temperature = Double(f.s16le(12)) / 100
                t.sampleReceived = true
                t.timestamp = now
                stats.decoded += 1; updated = true
            case 0xB9:
                t.tripReceived = true
                t.tripDistance = Double(f.u32ks(2)) / 1000
                t.lightOn = f[10] == 18 ? true : (f[10] == 19 ? false : nil)
                if identified, let mode = KSHeadlight(rawValue: f[10]), f[11] <= 1,
                   f[18] == 90, f[19] == 90 {
                    t.ksHeadlight = KSHeadlightState(mode: mode, voiceByte: f[11], received: now)
                } else { t.ksHeadlight = nil }
                stats.decoded += 1; updated = true
            case 0xF5:
                guard f[17] == 20, f[18] == 90, f[19] == 90, f[15] <= 100 else {
                    stats.rejected += 1
                    continue
                }
                outputReceived = now
                t.pwmReceived = true
                t.pwm = Double(f[15])
                stats.decoded += 1; updated = true
            case 0xA4, 0xB5:
                guard identified, f[17] == 20, f[18] == 90, f[19] == 90,
                      [4,6,8,10].allSatisfy({ f[$0] != 255 }) else { stats.rejected += 1; continue }
                t.speedAlarms = [Int(f[4]), Int(f[6]), Int(f[8])]
                alarms = (f[4], f[6], f[8])
                t.limitReceived = now
                t.reportedLimit = Double(f[10])
                stats.decoded += 1; updated = true
            default: break
            }
        }
        return updated
    }

    private func frame(_ cmd: UInt8, _ payload: [Int: UInt8] = [:]) -> Data {
        var f = [UInt8](repeating: 0, count: 20)
        f[0] = 0xAA; f[1] = 0x55
        for (i, v) in payload { f[i] = v }
        f[16] = cmd; f[17] = 0x14; f[18] = 0x5A; f[19] = 0x5A
        return Data(f)
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        switch cmd {
        case .horn: return [frame(0x88)]
        case .light: return [] // Requires a recent B9 to preserve voice settings.
        case .pedals(let m): return [frame(0x87, [2: ["hard": 0, "medium": 1, "soft": 2][m.rawValue]!, 3: 0xE0])]
        case .setSpeedLimit(let kmh):
            let k = UInt8(max(1, min(99, kmh)))
            let a1 = min(alarms.0 == 0 ? k : alarms.0, k), a2 = min(alarms.1 == 0 ? k : alarms.1, k), a3 = min(alarms.2 == 0 ? k : alarms.2, k)
            return [frame(0x85, [2: a1, 4: a2, 6: a3, 8: k])]
        case .requestSettings: return [frame(0x98)]
        case .keepAlive, .lock: return []
        }
    }
}

// MARK: - InMotion V2 (V11, V12, V13, V14, P6)

enum P6LightChange: Equatable {
    case logo(Int)
    case tail(Bool)
    case indicators(Int)

    static let indicatorNames = ["Clignotants", "Feux de détresse", "Toujours allumés", "Toujours éteints", "Avec le feu arrière"]
    var title: String {
        switch self {
        case .logo(let level): return "Logo à \(level) %"
        case .tail(let solid): return solid ? "Feu arrière intense" : "Feux de détresse arrière"
        case .indicators(let mode): return Self.indicatorNames[safe: mode] ?? "Mode inconnu"
        }
    }
}

struct InMotionPedals: Equatable {
    let mode: Int?
    let sensitivity: Int?

    init(_ body: Bytes, offset: Int) {
        let value = Int(body[offset] & 15)
        mode = value <= 1 ? value : nil
        let level = body[offset + 1 + min(value, 1)]
        sensitivity = value <= 1 && level <= 100 ? Int(level) : nil
    }
}

struct P6Settings: Equatable {
    let pedals: InMotionPedals
    let logo: Int?
    let tail: Bool
    let indicators: Int?
    func control(_ change: P6LightChange) -> [UInt8]? {
        guard (0...15).contains(Date().timeIntervalSince(received)) else { return nil }
        switch change {
        case .logo(let value):
            guard let logo, logo != value, (0...100).contains(value) else { return nil }
            return [0x44, UInt8(value)]
        case .tail(let value):
            guard value != tail else { return nil }
            return [0x3B, value ? 1 : 0]
        case .indicators(let value):
            guard let indicators, indicators != value, (0...4).contains(value) else { return nil }
            return [0x30, UInt8(value)]
        }
    }
    func matches(_ change: P6LightChange) -> Bool {
        switch change {
        case .logo(let level): return logo == level
        case .tail(let solid): return tail == solid
        case .indicators(let mode): return indicators == mode
        }
    }

    let received: Date
    let daytime: Bool
    let volume: Int?
    let pedalAngle: Double
    let split: Bool
    let acceleration: Int
    let braking: Int
    let handleButton: Bool
    let motorSound: Bool
    let transport: Bool
    let tiltback: Double?
    let alarm: Double
    let pwmAlarm1: Double?
    let pwmAlarm2: Double?
    let dynamicPWM: Double?

    // Offsets include A0 20. Never use these values to enforce a speed limit.
    init?(_ b: Bytes) {
        guard b.count >= 51, b[0] == 0xA0, b[1] == 0x20 else { return nil }
        received = .now
        logo = b[42] <= 100 ? Int(b[42]) : nil
        tail = b[50] & 4 != 0
        let mode = Int(b[49] >> 7) | (Int(b[50] & 3) << 1)
        indicators = mode <= 4 ? mode : nil
        daytime = b[49] & 32 != 0
        volume = b[29] <= 100 ? Int(b[29]) : nil
        pedals = InMotionPedals(b, offset: 26)
        pedalAngle = Double(b.s16le(22)) / 100
        split = b[49] & 1 != 0
        acceleration = Int(b[38])
        braking = Int(b[39])
        handleButton = b[47] & 4 != 0
        motorSound = b[48] & 4 != 0
        transport = b[47] & 64 != 0
        tiltback = b.u16le(10) == 20000 ? nil : Double(b.u16le(10)) / 100
        alarm = Double(b.u16le(12)) / 100
        func pwm(_ index: Int) -> Double? {
            let raw = b.u16le(index)
            return (1...10000).contains(raw) ? Double(raw) / 100 : nil
        }
        dynamicPWM = pwm(16)
        pwmAlarm1 = pwm(18)
        pwmAlarm2 = pwm(20)
    }
}

struct WheelControlIdentity: Equatable {
    let device: UUID
    let connection: UUID
    let profile: BLEProfile
    let model: String?
    let firmware: String?
    let firmwareCode: Int?
}

struct WheelProposal: Equatable {
    let action: WheelManualAction
    let identity: WheelControlIdentity
    let stoppedSince: Date?
    let originalLevel: Int?
    let packet: Data
    let created: Date

    enum ReadbackState: Equatable {
        case waiting, eligible, expired, changed, interrupted
    }

    /// The GATT callback and the matching controller value can arrive in either order.
    /// Eligibility only allows a comparison. It is not a successful controller reply.
    func readback(identity current: WheelControlIdentity?, stoppedSince stop: Date?,
                  sample: Telemetry, subscribed: Bool, awaitingWrite: Bool,
                  sent: Date, now: Date) -> ReadbackState {
        guard identity == current else { return .changed }
        guard subscribed, sample.sampleReceived, sample.errorCode == nil, sample.voltage > 0,
              sample.speed.isFinite, sample.speed >= 0,
              action.isHeadlightSwitch || (stop != nil && stop == stoppedSince && sample.speed == 0)
        else { return .interrupted }
        let timeout: Double
        if case .veteran = action { timeout = 12 } else { timeout = 3 }
        guard sent >= created, (0...timeout).contains(now.timeIntervalSince(sent)) else { return .expired }
        guard !awaitingWrite, (0...1).contains(now.timeIntervalSince(sample.timestamp)) else { return .waiting }
        return .eligible
    }

    func valid(identity current: WheelControlIdentity?, stoppedSince stop: Date?,
               level: Int?, packet candidate: Data?, at now: Date) -> Bool {
        identity == current && (action.isHeadlightSwitch || (stop != nil && stoppedSince == stop)) && originalLevel == level &&
        candidate == packet && (0...15).contains(now.timeIntervalSince(created))
    }
}

enum WheelManualAction: Equatable {
    case p6Light(P6LightChange)
    case veteran(Int, VeteranChange)
    case begodeLamp(Int, Bool)
    case ksVoice(Bool, KSHeadlight)
    case ksBrightness(Int, Int)
    case ksHeadlight(KSHeadlight, UInt8)
    case mode(KSDecoration, KSMode)
    case palette(KSPalette, Int, Int)
    case decoration(KSDecoration, Bool)
    case legacyLEDs(Bool)
    case volume(Int)
    case headlight(Bool)
    case daytime(Bool)

    // Only explicit front-lamp on/off requests may cross a stop or start.
    var isHeadlightSwitch: Bool {
        switch self {
        case .begodeLamp, .headlight, .veteran(_, .lamp), .ksHeadlight(.on, _), .ksHeadlight(.off, _): return true
        default: return false
        }
    }

    var switchesOff: Bool {
        switch self {
        case .begodeLamp(_, false), .headlight(false), .veteran(_, .lamp(false)), .ksHeadlight(.off, _): return true
        default: return false
        }
    }

    func permitted(_ sample: Telemetry, since stopped: Date?, at now: Date) -> Bool {
        if !isHeadlightSwitch { return Self.allowed(sample, since: stopped, at: now) }
        return sample.sampleReceived && sample.errorCode == nil && sample.voltage > 0 &&
            sample.speed.isFinite && sample.speed >= 0 && (0...1).contains(now.timeIntervalSince(sample.timestamp))
    }

    static func allowed(_ sample: Telemetry, since stopped: Date?, at now: Date) -> Bool {
        guard let stopped, sample.sampleReceived, sample.errorCode == nil,
              sample.speed == 0, sample.voltage > 0 else { return false }
        return sample.timestamp.timeIntervalSince(stopped) >= 1 &&
            (0...1).contains(now.timeIntervalSince(sample.timestamp))
    }

    static func matches(_ name: String) -> Bool {
        name.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^(INMOTION[ _-]*)?P6($|[ _-][A-Z0-9_-]+$)"#, options: .regularExpression) != nil
    }
}

struct InMotionVSettings: Equatable {
    let pedals: InMotionPedals
    let pedalAngle: Double?
    let tiltback: Double?
    let speedAlarm: Double?
    let volume: Int?
    let daytime: Bool?
    let received: Date
    init?(_ body: Bytes, model: String) {
        guard body.count >= 40, body[0] == 0xA0, body[1] == 0x20,
              ["V11Y", "V13", "V14"].contains(model) else { return nil }
        pedals = InMotionPedals(body, offset: 12)
        let angle = body.s16le(10)
        pedalAngle = (-1500...1500).contains(angle) ? Double(angle) / 100 : nil
        let speed = body.u16le(2)
        tiltback = (1...19999).contains(speed) ? Double(speed) / 100 : nil
        let alarm = body.u16le(4)
        speedAlarm = model == "V14" && (1...19999).contains(alarm) ? Double(alarm) / 100 : nil
        volume = model != "V11Y" && body[17] <= 100 ? Int(body[17]) : nil
        let day = (body[32] >> 2) & 3
        daytime = day <= 1 ? day == 1 : nil
        received = .now
    }
}

final class InMotionV2Protocol: WheelProtocol {
    let vModel: String?
    private(set) var receivedLightingStatus = false
    private(set) var vSettings: InMotionVSettings?
    let isP6: Bool

    private(set) var settings: P6Settings?
    private var nextRead = Date.distantPast
    func refreshSettings() { nextRead = .distantPast }

    // Dedicated explicit actions. The generic automatic command path stays closed.
    func lightingPacket(_ request: WheelManualAction) -> Data? {
        guard receivedLightingStatus else { return nil }
        switch request {
        case .p6Light(let change):
            guard isP6, let bytes = settings?.control(change) else { return nil }
            return message(.control, bytes)
        case .legacyLEDs, .decoration, .palette, .mode, .ksHeadlight, .ksBrightness, .ksVoice, .begodeLamp, .veteran: return nil
        case .headlight(let enabled):
            let value: UInt8 = enabled ? 1 : 0
            return message(.control, isP6 ? [0x50, value, value] : [0x50, value])
        case .volume(let level):
            guard let current = settings?.volume ?? vSettings?.volume, let read = settings?.received ?? vSettings?.received, (1...100).contains(level),
                  (1...5).contains(abs(current - level)),
                  (0...15).contains(Date().timeIntervalSince(read)) else { return nil }
            return message(.control, [0x26, UInt8(level)])
        case .daytime(let enabled):
            if !isP6 {
                guard let snapshot = vSettings, let day = snapshot.daytime, enabled != day,
                      (0...15).contains(Date().timeIntervalSince(snapshot.received)) else { return nil }
                return message(.control, [0x2D, enabled ? 1 : 0])
            }
            guard let settings, settings.daytime != enabled,
                  (0...15).contains(Date().timeIntervalSince(settings.received)) else { return nil }
            return message(.control, [0x4E, enabled ? 1 : 0])
        }
    }

    private(set) var stats = DecoderStats()
    let brand = WheelBrand.inmotion
    /// La P6 ne renvoie pas de limite. Aucune écriture automatique.
    let reportsLimit: Bool
    private var buf: [UInt8] = []

    // Offsets relative to response opcode 0x84, not to the BLE notification.
    struct Layout {
        let minimum: Int
        let speed: Int
        let pwm: Int
        let temperature: Int

        static func select(_ model: String) -> Layout? {
            guard let name = WheelCatalog.inMotionModel(model) else { return nil }
            switch name {
            case "V11Y", "V12S", "V13", "V13 Pro", "P6":
                return Layout(minimum: 87, speed: 9, pwm: 15, temperature: 59)
            case "V14": return Layout(minimum: 88, speed: 9, pwm: 15, temperature: 59)
            case "V12", "V12 HT", "V12 HS", "V12 Pro", "V6":
                return Layout(minimum: 67, speed: 5, pwm: 9, temperature: 41)
            case "V11": return Layout(minimum: 69, speed: 5, pwm: 9, temperature: 43)
            case "X1", "V9": return Layout(minimum: 67, speed: 9, pwm: 15, temperature: 59)
            default: return nil
            }
        }
    }
    let layout: Layout?
    init(model: String) {
        isP6 = WheelManualAction.matches(model)
        let normalized = model.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let detected = WheelCatalog.inMotionModel(model)
        vModel = ["V11Y", "V13", "V14"].first { candidate in
            detected == candidate &&
            normalized.range(of: "^(INMOTION[ _-]*)?" + candidate + "($|[ _-][A-Z0-9_-]+$)", options: .regularExpression) != nil
        }
        layout = Layout.select(model)
        reportsLimit = !isP6
    }

    private enum Cmd: UInt8 { case mainInfo = 0x02, realTime = 0x04, settings = 0x20, control = 0x60 }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        buf += data
        var updated = false
        while let frame = nextFrame() {
            guard frame.count >= 3 else { continue }
            let prefix = frame[0] == 0x12 ? 1 : ([0x13, 0x16].contains(frame[0]) ? 2 : 0)
            let body = Bytes(Array(frame.dropFirst(2 + prefix)))
            if receivedLightingStatus, body.count >= 2, body[0] == 0xA0, body[1] == 0x20 {
                if let vModel, let snapshot = InMotionVSettings(body, model: vModel) { vSettings = snapshot }
                else if isP6, let snapshot = P6Settings(body) { settings = snapshot }
                else { stats.rejected += 1 }
                continue
            }
            guard body.count > 0, body[0] == 0x84 else { continue }
            guard let layout, body.count >= layout.minimum else {
                stats.rejected += 1
                continue
            }
            let voltage = Double(body.u16le(1)) / 100
            let speed = abs(Double(body.s16le(layout.speed))) / 100
            let duty = abs(Double(body.s16le(layout.pwm))) / 100
            let temp = Double(Int8(bitPattern: body[layout.temperature])) + 80
            guard voltage > 0, voltage < 300, speed <= 200, duty <= 110, temp <= 150 else {
                stats.rejected += 1
                continue
            }
            if isP6 || vModel != nil, body.count >= 87 {
                receivedLightingStatus = true
                if let vModel { t.controllerModel = vModel }
                t.lightOn = body[77] & 0x02 != 0
                let errors = UInt32(body.u16le(79)) | (UInt32(body.u16le(81)) << 16)
                t.errorCode = errors == 0 ? nil : String(format: "0x%08X", errors)
            }
            t.voltage = voltage
            t.current = Double(body.s16le(3)) / 100
            t.speed = speed
            t.pwm = min(100, duty)
            t.temperature = temp
            t.sampleReceived = true
            t.timestamp = .now
            stats.decoded += 1
            updated = true
        }
        return updated
    }

    /// Extrait une trame AA AA … en retirant les échappements A5 et en vérifiant le XOR.
    private func nextFrame() -> [UInt8]? {
        // An unescaped AA may be the first half of a new header split over BLE notifications.
        scan: while true {
            guard let h = buf.firstIndex(of: [0xAA, 0xAA]) else {
                buf = buf.last == 0xAA ? [0xAA] : []
                return nil
            }
            if h > 0 { buf.removeFirst(h) }
            var out: [UInt8] = []
            var i = 2, escaped = false
            while i < buf.count {
                let c = buf[i]
                if !escaped && c == 0xA5 { escaped = true; i += 1; continue }
                if !escaped && c == 0xAA {
                    guard i + 1 < buf.count else { return nil }
                    if buf[i + 1] == 0xAA {
                        buf.removeFirst(i)
                        stats.rejected += 1
                        continue scan
                    }
                }
                out.append(c); escaped = false; i += 1
                if out.count >= 2, out.count == Int(out[1]) + 3 {
                    buf.removeFirst(i)
                    let check = out.dropLast().reduce(0, ^)
                    guard check == out.last else { stats.checksumFailure(); continue scan }
                    return Array(out.dropLast())
                }
            }
            return nil
        }
    }

    private func message(_ cmd: Cmd, _ data: [UInt8] = [], flags: UInt8 = 0x14) -> Data {
        var body: [UInt8] = [flags, UInt8(data.count + 1), cmd.rawValue] + data
        body.append(body.reduce(0, ^))
        var escaped: [UInt8] = []
        for c in body { if c == 0xAA || c == 0xA5 { escaped.append(0xA5) }; escaped.append(c) }
        return Data([0xAA, 0xAA] + escaped)
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        switch cmd {
        case .horn: return [message(.control, [0x41, 0x18, 0x01])]             // VALIDER : son n°0x18
        case .light: return [] // Only explicit, model-specific lighting requests.
        case .pedals(let m): return [message(.control, [0x2C, ["soft": 0, "medium": 1, "hard": 2][m.rawValue]!])]  // VALIDER
        case .setSpeedLimit(let kmh):
            let v = UInt16(max(1, min(99, kmh)) * 100)
            return [message(.control, [0x21, UInt8(v & 0xFF), UInt8(v >> 8)])]
        case .lock(let on): return [message(.control, [0x31, on ? 1 : 0])]
        case .requestSettings: return receivedLightingStatus ? [message(.settings, [0x20])] : []
        case .keepAlive: return pollFrames()
        }
    }

    func pollFrames() -> [Data] {
        guard layout != nil else { return [] }
        var frames = [message(.realTime)]
        if receivedLightingStatus, Date() >= nextRead {
            nextRead = Date().addingTimeInterval(10)
            frames += encode(.requestSettings)
        }
        return frames
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension WheelManualAction {
    var settingDescription: String {
        switch self {
        case .p6Light(let change): return change.title
        case .veteran(_, .hardness(_, let target)): return "Dureté des pédales à \(target) %"
        case .veteran(_, .beeper(let value)): return "Volume des bips à \(value) %"
        case .veteran(_, .lamp(let on)): return on ? "Allumer le phare" : "Éteindre le phare"
        case .veteran(_, .brightness(let value)): return "Rétroéclairage à \(value) %"
        case .veteran(_, .display(let mode)): return mode == 0 ? "Afficher en km/h" : "Afficher en mph"
        case .ksVoice(let on, _): return on ? "Activer les annonces vocales" : "Désactiver les annonces vocales"
        case .ksBrightness(_, let value): return "Luminosité du phare à \(value) %"
        case .ksHeadlight(let mode, _): return "Phare · " + mode.title
        case .mode(let kind, let target): return kind.rawValue + " · " + kind.label(target)
        case .palette(_, let index, let rgb):
            return String(format: "Couleur %d → #%06X", index + 1, rgb)
        case .decoration(let kind, let on): return (on ? "Activer " : "Désactiver ") + kind.rawValue
        case .legacyLEDs(let on): return on ? "Activer les LED" : "Désactiver les LED"
        case .volume(let value): return "Régler le volume à \(value) %"
        case .begodeLamp(_, let on), .headlight(let on): return on ? "Allumer le phare" : "Éteindre le phare"
        case .daytime(let on): return on ? "Activer les feux de jour" : "Désactiver les feux de jour"
        }
    }
}

/// Local alert only. Never changes the controller or workshop locks.
struct HelmetAlertPolicy {
    private(set) var normal = false
    private(set) var pending = false
    private var since: Date?
    private var last: Date?
    private var warned = false

    static func matches(_ name: String) -> Bool {
        name.uppercased().range(of: #"(^|[^A-Z0-9])X1[ _-]*PLUS($|[^A-Z0-9])"#, options: .regularExpression) != nil
    }

    mutating func update(_ t: Telemetry, connected: Bool, now: Date) -> Bool {
        pending = connected != normal
        guard t.sampleReceived, t.errorCode == nil, t.voltage > 0, t.speed.isFinite,
              (0...1).contains(now.timeIntervalSince(t.timestamp)) else {
            since = nil
            return false
        }
        let gap = t.timestamp.timeIntervalSince(last ?? .distantPast)
        if gap <= 0 || gap > 1 { since = nil }
        last = t.timestamp
        if pending && t.speed == 0 {
            if since == nil { since = t.timestamp }
            if let start = since, t.timestamp.timeIntervalSince(start) >= 3 {
                normal = connected
                pending = false
                since = nil
            }
        } else { since = nil }
        if abs(t.speed) < 23 || normal { warned = false }
        if !normal && !warned && abs(t.speed) >= 25 {
            warned = true
            return true
        }
        return false
    }
}


/// Passive controller observations. Neither an alarm nor a PWM threshold is a speed reading.
struct TiltbackObservation: Equatable {
    let speed: Double
    let received: Date
    let variant: Int?

    static func read(_ profile: BLEProfile, _ t: Telemetry, legacy: InMotionV1Settings? = nil,
                     p6: P6Settings? = nil, modern: InMotionVSettings? = nil) -> Self? {
        let value: Double?
        let time: Date?
        var device: Int?
        switch profile {
        case .nosfet, .veteran:
            guard let code = t.firmwareCode, code % 100 != 0,
                  (profile == .nosfet ? 501...504 : 3...10).contains(code / 1000),
                  let model = VeteranProtocol.identity(code)?.model, t.controllerModel == model else { return nil }
            value = t.reportedLimit
            time = t.limitReceived
        case .kingsong:
            guard t.speedAlarms.count == 3, t.controllerModel != nil else { return nil }
            value = t.reportedLimit
            time = t.limitReceived
        case .gotway:
            guard let page = t.begodeSettings, page.deviceType > 0,
                  let speed = page.tiltbackSpeed, speed != 100 else { return nil }
            value = Double(speed)
            device = page.deviceType
            time = page.received
        case .inMotionV1:
            value = legacy?.tiltback
            time = legacy?.received
        case .inMotionV2:
            guard p6 == nil || modern == nil else { return nil }
            value = p6?.tiltback ?? modern?.tiltback
            time = p6?.received ?? modern?.received
        case .ninebotLegacy, .vesc: return nil
        }
        guard let value, value > 0, value < 200, let time else { return nil }
        return Self(speed: value, received: time, variant: device)
    }
}

struct TiltbackMonitor {
    private var identity: WheelControlIdentity?
    // A reference is observational only. A connection ID changes at every reconnection.
    var referenceKey: String? {
        guard let wheel = identity, confirmed != nil, let model = wheel.model, !model.isEmpty else { return nil }
        let revision: String
        if let code = wheel.firmwareCode, code > 0 { revision = String(code) }
        else if let version = wheel.firmware, !version.isEmpty, version != "0.0.0" { revision = version }
        else { return nil }
        let parts = [wheel.device.uuidString, wheel.profile.rawValue, model, revision,
                     String(confirmed?.variant ?? 0)]
        return "gyra.tiltback.reference." + parts.map { String($0.utf8.count) + ":" + $0 }.joined()
    }
    private var first: TiltbackObservation?
    private(set) var confirmed: TiltbackObservation?

    mutating func record(_ sample: TiltbackObservation?, for wheel: WheelControlIdentity?,
                         stoppedSince: Date?, now: Date) {
        guard let sample, let wheel, let stoppedSince,
              sample.received.timeIntervalSince(stoppedSince) >= 3,
              (0...15).contains(now.timeIntervalSince(sample.received)) else {
            self = Self()
            return
        }
        if identity != wheel || first?.variant != sample.variant || first?.speed != sample.speed ||
            (first?.received ?? .distantPast) < stoppedSince ||
            sample.received.timeIntervalSince(first?.received ?? .distantPast) > 15 ||
            sample.received < (confirmed?.received ?? first?.received ?? .distantPast) {
            identity = wheel
            first = sample
            confirmed = nil
            return
        }
        if let prior = first, sample.received.timeIntervalSince(prior.received) >= 0.2 {
            confirmed = sample
            first = sample
        }
    }
}


/// Only a confirmed reduction in this connection may be reversed.
struct HelmetTiltback {
    enum Phase: Equatable {
        case idle, waiting(Int, Date), reduced, failed
    }
    private(set) var phase: Phase = .idle
    private var original: Int?
    private var identity: WheelControlIdentity?
    private var reducedAt: Date?

    mutating func update(identity id: WheelControlIdentity, value: Int, received: Date,
                         helmet: Bool, now: Date) -> Int? {
        guard id.profile == .veteran, let code = id.firmwareCode,
              (5...10).contains(code / 1000), code % 100 != 0,
              let name = VeteranProtocol.identity(code)?.model, id.model == name,
              (10...120).contains(value), (0...3).contains(now.timeIntervalSince(received))
        else { return nil }
        if identity != id { self = Self(); identity = id }
        switch phase {
        case .idle:
            guard !helmet, value > 25 else { return nil }
            original = value
            return 25
        case .waiting(let target, let sent):
            guard now.timeIntervalSince(sent) <= 12 else { phase = .failed; return nil }
            guard received > sent else { return nil }
            if value == target {
                if target == 25 { phase = .reduced; reducedAt = now }
                else { phase = .idle; original = nil; reducedAt = nil }
            } else if target == 25 ? (original != value) : (value != 25) { phase = .failed }
            return nil
        case .reduced:
            guard value == 25 else { phase = .failed; return nil }
            guard helmet, let reducedAt, received > reducedAt else { return nil }
            return original
        case .failed: return nil
        }
    }

    mutating func sent(_ target: Int, at: Date) { phase = .waiting(target, at) }

    mutating func interrupt() {
        if case .waiting = phase { phase = .failed }
    }

    static func packet(_ target: Int) -> Data? {
        guard (25...120).contains(target) else { return nil }
        var bytes: [UInt8] = [76, 100, 65, 112, 17, 1, 2, 128, 128, 128, 128, 128, UInt8(target)]
        let crc = VeteranProtocol.crc32(bytes[...])
        for shift in [24,16,8,0] { bytes.append(UInt8(truncatingIfNeeded: crc >> shift)) }
        return Data(bytes)
    }
}

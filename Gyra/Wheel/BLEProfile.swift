import Foundation

struct DecoderStats {
    var decoded = 0
    var rejected = 0
    var checksumErrors = 0
    mutating func checksumFailure() { rejected += 1; checksumErrors += 1 }
}

enum BLEProfile: String, Codable, CaseIterable {
    case veteran, nosfet, gotway, kingsong, inMotionV1, inMotionV2, vesc, ninebotLegacy

    func decoder(name: String) -> WheelProtocol {
        switch self {
        case .veteran: return VeteranProtocol()
        case .nosfet: return VeteranProtocol(brand: .nosfet)
        case .gotway: return GotwayProtocol()
        case .kingsong: return KingsongProtocol()
        case .inMotionV1: return InMotionV1Protocol(model: name)
        case .inMotionV2: return InMotionV2Protocol(model: name)
        case .vesc: return VescProtocol()
        case .ninebotLegacy: return NinebotLegacyProtocol()
        }
    }

    // Only read requests already used by Gyra. No validated controller settings yet.
    func permits(_ command: WheelCommand) -> Bool {
        switch command {
        case .keepAlive: return [.inMotionV1, .inMotionV2, .vesc].contains(self)
        case .requestSettings: return false
        default: return false
        }
    }

    static func serial(_ bytes: [UInt8], name: String) -> BLEProfile? {
        for i in bytes.indices {
            let b = bytes[i...]
            if b.starts(with: [0xDC,0x5A,0x5C]), b.count >= 31, b[i+3] >= 32 {
                let raw = Int(b[i+30]) << 16 | Int(b[i+28]) << 8 | Int(b[i+29])
                if (501...504).contains(raw / 1000) { return .nosfet }
                if (1...10).contains(raw / 1000) { return .veteran }
                return WheelCatalog.guess(name: name).brand == .nosfet ? .nosfet : .veteran
            }
            if b.starts(with: [0x55,0xAA]), b.count >= 8, b[i+3] == 9 {
                let size = Int(b[i+2]) + 6
                if size >= 8, b.count >= size, NinebotLegacyProtocol.valid(Array(b.prefix(size))) { return .ninebotLegacy }
            }
            if b.starts(with: [0x55,0xAA]), b.count >= 24,
               b[(i + 20)...].starts(with: [0x5A,0x5A,0x5A,0x5A]), [0,2,3,4,5,6,7].contains(b[i+18]) { return .gotway }
            if b.starts(with: [0xAA,0x55]), b.count >= 20,
               [0xA9,0xB9,0xF5,0xA4,0xB5,0xBB,0xB3,0xF1,0xF2].contains(b[i+16]) { return .kingsong }
        }
        return nil
    }
}

struct BLERecording: Codable {
    struct Frame: Codable { let t: Int; let d: String; let hex: String }
    let profile: BLEProfile?
    let name: String
    let cells: Int
    let frames: [Frame]

    enum Failure: Error { case invalid, unknown }
    func replay() throws -> (Telemetry, DecoderStats) {
        let reading = try inspect()
        return (reading.telemetry, reading.stats)
    }

    // A trace can demonstrate correspondence, never authorize live writes.
    struct TiltEvidence: Equatable {
        let firmware: Int
        let originalHundredths: Int
        let targetTenths: Int
        let delayMS: Int
    }

    private struct TiltAudit {
        var before: (code: Int, angle: Int, time: Int)?
        var command: (tenths: Int, time: Int)?
        var firstMatch: Int?
        var result: TiltEvidence?
        var excluded = false
        var sawWrite = false
        var attempted = false

        var family: BLEProfile?
        mutating func write(_ bytes: [UInt8], time: Int, split: Bool) {
            if bytes.count == 16 || bytes.count == 32 { sawWrite = true }
            defer { attempted = true }
            guard !attempted, !split, let before, time > before.time, time - before.time <= 3000 else {
                excluded = true
                return
            }
            func valid(_ packet: [UInt8], modern: Bool) -> Bool {
                let header: [UInt8] = [76, modern ? 100 : 107, 65, 112, 16, 1, modern ? 0 : 128, 128, 128, 128, 128]
                return packet.count == 16 && packet.starts(with: header) &&
                    VeteranProtocol.crc32(packet.dropLast(4)) == UInt32(Bytes(packet).u32be(12))
            }
            let series = before.code / 1000
            let revision = before.code % 100
            let modern = (8...10).contains(series) || (series == 7 && revision > 1) || (series == 6 && revision > 6)
            if bytes.count == 32, family == .veteran, series != 4 {
                guard valid(Array(bytes.prefix(16)), modern: false), valid(Array(bytes.suffix(16)), modern: true),
                      bytes[11] == bytes[27] else { excluded = true; return }
            } else if !valid(bytes, modern: modern) {
                excluded = true
                return
            }
            let target = Int(Int8(bitPattern: bytes[11]))
            guard (-80...80).contains(target), before.angle != target * 10 else {
                excluded = true
                return
            }
            command = (target, time)
        }

        mutating func page(_ f: Bytes, time: Int) {
            guard !excluded else { return }
            // No unit conversion is attempted for a different protocol revision.
            let code = Int(f[30]) << 16 | f.u16be(28)
            let supported = family == .nosfet ? (501...504).contains(code / 1000) : (3...10).contains(code / 1000)
            guard f.count >= 51, supported, code % 100 != 0,
                  f.u16be(4) > 0, f.s16be(6) == 0,
                  before == nil || before?.code == code else {
                excluded = true
                return
            }
            guard f[46] == 0 || f[46] == 4 else { return }
            guard f.count >= 73, (-800...800).contains(f.s16be(67)) else { excluded = true; return }
            let angle = f.s16be(67)
            guard let command, let before else {
                self.before = (code, angle, time)
                return
            }
            guard time > command.time else { return }
            if angle != command.tenths * 10 {
                if firstMatch != nil || angle != before.angle { excluded = true }
                return
            }
            guard result == nil, time - command.time <= 12000 else { return }
            if let firstMatch {
                guard time > firstMatch else { return }
                result = TiltEvidence(firmware: code, originalHundredths: before.angle,
                                      targetTenths: command.tenths, delayMS: time - command.time)
            } else { firstMatch = time }
        }
    }

    // Offline only. Match a recorded write against a known packet and a later
    // change of state. Never treat transport acknowledgements as a readback.
    struct SettingObservation {
        let title: String
        let delayMS: Int?
    }

    private struct SettingAudit {
        typealias Check = (Telemetry, WheelProtocol) -> Bool
        var check: Check?
        var sent = 0
        var title = ""
        var model: String?
        var firmware: String?
        var prefix: (time: Int, bytes: [UInt8], old: InMotionV1Settings)?
        var observations: [SettingObservation] = []
        var lastRX: Int?
        var invalidWrite = false

        mutating func finish(_ delay: Int? = nil) {
            guard check != nil else { return }
            observations.append(SettingObservation(title: title, delayMS: delay))
            check = nil
        }

        mutating func receive(_ t: Telemetry, decoder: WheelProtocol, time: Int) {
            let legacy = (decoder as? InMotionV1Protocol)?.settings
            // A fast telemetry notification can arrive between the two V1 writes.
            if let part = prefix {
                let old = part.old
                if !(0...1000).contains(time - part.time) || t.errorCode != nil ||
                    legacy?.model != old.model || legacy?.firmware != old.firmware ||
                    legacy?.headlight != old.headlight || legacy?.leds != old.leds ||
                    legacy?.volume != old.volume { prefix = nil }
            }
            lastRX = time
            guard let check else { return }
            guard time - sent <= 12000, model == (legacy?.model ?? t.controllerModel),
                  firmware == (legacy?.firmware ?? t.firmwareVersion), t.errorCode == nil else {
                finish()
                return
            }
            if time > sent && check(t, decoder) { finish(time - sent) }
        }

        mutating func write(_ raw: [UInt8], sample t: Telemetry, decoder: WheelProtocol, time: Int) {
            guard let lastRX, time - lastRX <= 15000, !raw.isEmpty, t.errorCode == nil else { return }
            var b = raw
            if let legacy = decoder as? InMotionV1Protocol {
                if let partial = prefix, time - partial.time <= 1000, raw == [85,85] {
                    b = partial.bytes + raw
                }
                prefix = nil
                if b.count == 19, b.starts(with: [170,170]), let old = legacy.settings {
                    prefix = (time, b, old)
                    return
                }
            }
            guard b.count <= 32 else { return }
            let packet = Data(b)
            var found: (WheelManualAction, Check)?
            if let d = decoder as? InMotionV1Protocol, let old = d.settings, b.count == 21 {
                let level = Bytes(b).u16le(6) / 100
                if d.headlightPacket(!old.headlight) == packet {
                    found = (.headlight(!old.headlight), { _, p in
                        (p as? InMotionV1Protocol)?.settings?.headlight == !old.headlight })
                } else if let leds = old.leds, d.ledPacket(!leds) == packet {
                    found = (.legacyLEDs(!leds), { _, p in (p as? InMotionV1Protocol)?.settings?.leds == !leds })
                } else if d.volumePacket(level) == packet {
                    found = (.volume(level), { _, p in (p as? InMotionV1Protocol)?.settings?.volume == level })
                }
            } else if let d = decoder as? InMotionV2Protocol, b.count >= 8,
                      b.starts(with: [170,170,20]), b[4] == 0x60 {
                let value = Int(b[6])
                let on = value == 1
                let action: WheelManualAction
                switch b[5] {
                case 0x50: guard t.lightOn == !on else { return }; action = .headlight(on)
                case 0x26: action = .volume(value)
                case 0x4E, 0x2D: action = .daytime(on)
                case 0x44: action = .p6Light(.logo(value))
                case 0x30: action = .p6Light(.indicators(value))
                case 0x3B: action = .p6Light(.tail(on))
                default: return
                }
                if d.lightingPacket(action) == packet {
                    found = (action, { live, p in
                        guard let v = p as? InMotionV2Protocol else { return false }
                        switch action {
                        case .headlight: return live.lightOn == on
                        case .volume: return (v.settings?.volume ?? v.vSettings?.volume) == value
                        case .daytime: return (v.settings?.daytime ?? v.vSettings?.daytime) == on
                        case .p6Light(let target): return v.settings?.matches(target) == true
                        default: return false
                        }
                    })
                }
            } else if decoder is GotwayProtocol, let page = t.begodeSettings, b.count == 1 {
                let on = b[0] == 0x51
                let device = page.deviceType
                if page.lampPacket(device: device, on: on, now: page.received) == packet {
                    found = (.begodeLamp(device, on), { live, _ in
                        live.begodeSettings?.deviceType == device && live.begodeSettings?.lightMode == (on ? 1 : 0) })
                }
            } else if decoder is VeteranProtocol, let s = t.veteranSettings, b.count >= 13 {
                let value = Int(b[b.count - 5])
                let change: VeteranChange
                switch b.count {
                case 13: change = .lamp(value == 1)
                case 15: guard let old = s.continuousHardness else { return }; change = .hardness(from: old, to: value)
                case 20: change = .brightness(value)
                case 23: change = .display(value)
                case 28: change = .beeper(value)
                default: return
                }
                if s.packet(change) == packet {
                    found = (.veteran(s.firmware, change), { live, _ in
                        live.firmwareCode == s.firmware && live.veteranSettings?.matches(change) == true })
                }
            } else if let ks = decoder as? KingsongProtocol, ks.identified, b.count == 20, b.starts(with: [170,85]),
                      b.suffix(3).elementsEqual([20,90,90]), t.controllerModel != nil {
                if b[16] == 0x73, b[4..<16].allSatisfy({ $0 == 0 }), let prior = t.ksHeadlight,
                   let mode = KSHeadlight(rawValue: b[2]), b[3] <= 1 {
                    let voice = b[3]
                    guard (prior.mode == mode) != (prior.voiceByte == voice) else { return }
                    let action: WheelManualAction = mode == prior.mode ? .ksVoice(voice == 0, mode) : .ksHeadlight(mode, voice)
                    found = (action, { live, _ in live.ksHeadlight?.mode == mode && live.ksHeadlight?.voiceByte == voice })
                } else if b[16] == 0x54, b[14] == 1, b[15] == 0xF2, let old = t.headlightBrightness,
                          b[2] == 0, b[3] == 0, b[5..<14].allSatisfy({ $0 == 0 }) {
                    let level = Int(b[4])
                    guard (1...100).contains(level), (1...5).contains(abs(level - old)) else { return }
                    found = (.ksBrightness(old, level), { live, _ in live.headlightBrightness == level })
                } else if b[16] == 0x59, b[14] == 0, b[15] == 0, let old = t.ledPalette, old.colors.count == 4 {
                    var colors = [Int]()
                    for i in stride(from: 2, through: 11, by: 3) {
                        let rgb = Int(b[i]) * 65536 + Int(b[i+1]) * 256 + Int(b[i+2])
                        colors.append(rgb)
                    }
                    let changed = colors.indices.filter { colors[$0] != old.colors[$0] }
                    guard changed.count == 1, let slot = changed.first else { return }
                    let expected = colors
                    found = (.palette(old, slot, colors[slot]), { live, _ in live.ledPalette?.colors == expected })
                } else if b[3..<16].allSatisfy({ $0 == 0 }) {
                    for kind in KSDecoration.allCases {
                        if b[16] == kind.command, let old = t.decorations[kind], b[2] == kind.value(!old.enabled) {
                            found = (.decoration(kind, !old.enabled), { live, _ in live.decorations[kind]?.enabled == !old.enabled })
                        } else if b[16] == kind.modeCommand, let old = t.decorationModes[kind],
                                  let mode = KSMode(rawValue: b[2]), old.mode != mode {
                            found = (.mode(kind, mode), { live, _ in live.decorationModes[kind]?.mode == mode })
                        }
                    }
                }
            }
            guard let (action, verify) = found else { return }
            finish()
            check = verify
            sent = time
            title = action.settingDescription
            let legacy = (decoder as? InMotionV1Protocol)?.settings
            model = legacy?.model ?? t.controllerModel
            firmware = legacy?.firmware ?? t.firmwareVersion
        }
    }

    struct Reading {
        let observations: [SettingObservation]
        let tiltEvidence: TiltEvidence?
        let tiltWriteSeen: Bool
        let telemetry: Telemetry
        let stats: DecoderStats
        let profile: BLEProfile?
        let legacy: InMotionV1Settings?
        let p6: P6Settings?
        let modern: InMotionVSettings?
    }

    func inspect() throws -> Reading {
        guard frames.count <= 6000, (1...100).contains(cells) else { throw Failure.invalid }
        var selected = profile
        var decoder = selected?.decoder(name: name)
        var pending = [UInt8]()
        var t = Telemetry()
        var last = 0
        var audit = TiltAudit()
        var settings = SettingAudit()
        for frame in frames {
            guard frame.t >= last, ["<",">"].contains(frame.d), frame.hex.utf8.count <= 3072 else { throw Failure.invalid }
            last = frame.t
            let time = Date(timeIntervalSinceReferenceDate: Double(frame.t) / 1000)
            if frame.d == ">", frame.hex.isEmpty || !frame.hex.split(separator: " ").allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isHexDigit } }) {
                settings.invalidWrite = true
                audit.sawWrite = decoder is VeteranProtocol
                audit.excluded = true
                continue
            }
            if frame.d == ">", decoder == nil || selected == .vesc || selected == .ninebotLegacy {
                if selected == nil { audit.excluded = true }
                continue
            }
            let bytes = try frame.hex.split(separator: " ").map { token -> UInt8 in
                guard token.count == 2, let value = UInt8(token, radix: 16) else { throw Failure.invalid }
                return value
            }
            if frame.d == ">" {
                if let decoder { settings.write(bytes, sample: t, decoder: decoder, time: frame.t) }
                if let veteran = decoder as? VeteranProtocol {
                    audit.family = selected
                    audit.write(bytes, time: frame.t, split: veteran.hasPartialPage)
                }
                (decoder as? KingsongProtocol)?.didSend(Data(bytes), at: time)
                continue
            }
            pending += bytes
            if decoder == nil {
                selected = BLEProfile.serial(pending, name: name)
                decoder = selected?.decoder(name: name)
            }
            guard let decoder else { pending = Array(pending.suffix(260)); continue }
            if selected == .kingsong || selected == .gotway { t.expirePacks(at: time) }
            if let bg = decoder as? GotwayProtocol {
                bg.recordedPackTime = time
                _ = bg.feed(Data(pending), into: &t, cells: cells)
                bg.recordedPackTime = nil
            } else if let nine = decoder as? NinebotLegacyProtocol {
                _ = nine.feed(Data(pending), into: &t, cells: cells, at: time)
            } else if let ks = decoder as? KingsongProtocol {
                _ = ks.feed(Data(pending), into: &t, cells: cells, at: time)
            } else {
                if let veteran = decoder as? VeteranProtocol {
                    audit.family = selected
                    t.expirePacks(at: time)
                    veteran.recordedPackTime = time
                    veteran.onRecordedPage = { audit.page($0, time: frame.t) }
                    _ = veteran.feed(Data(pending), into: &t, cells: cells)
                    veteran.onRecordedPage = nil
                    veteran.recordedPackTime = nil
                } else {
                    _ = decoder.feed(Data(pending), into: &t, cells: cells)
                }
            }
            settings.receive(t, decoder: decoder, time: frame.t)
            pending.removeAll()
        }
        guard let decoder else { throw Failure.unknown }
        if selected == .nosfet || selected == .veteran || selected == .kingsong || selected == .gotway {
            t.expirePacks(at: Date(timeIntervalSinceReferenceDate: Double(last) / 1000))
        }
        let v2 = decoder as? InMotionV2Protocol
        let usable = !audit.excluded && decoder.stats.rejected == 0 && decoder.stats.checksumErrors == 0
        settings.finish()
        let observations = decoder.stats.rejected == 0 && !settings.invalidWrite ? settings.observations :
            settings.observations.map { SettingObservation(title: $0.title, delayMS: nil) }
        return Reading(observations: observations, tiltEvidence: usable ? audit.result : nil, tiltWriteSeen: audit.sawWrite,
                       telemetry: t, stats: decoder.stats, profile: selected,
                       legacy: (decoder as? InMotionV1Protocol)?.settings,
                       p6: v2?.settings, modern: v2?.vSettings)
    }
}

// Legacy 55 AA only. Enable reads after a recognized register response.
final class NinebotLegacyProtocol: WheelProtocol {
    let brand = WheelBrand.ninebot
    let reportsLimit = false
    private(set) var stats = DecoderStats()
    private var buffer = [UInt8]()
    static func valid(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 8, bytes.starts(with: [0x55,0xAA]),
              bytes.count == Int(bytes[2]) + 6, bytes[3] == 9 else { return false }
        let sum = bytes.dropFirst(2).dropLast(2).reduce(0) { $0 + Int($1) }
        return Bytes(bytes).u16le(bytes.count - 2) == 65535 - sum
    }
    private var confirmed = false
    private var cursor = 0
    private var pending = Telemetry()
    private var electricalAt = Date.distantPast
    private static let reads: [(UInt8, UInt8)] = [
        (0xBC, 6), (0xB4, 4), (0xB7, 6), (0xB4, 4), (0xBB, 2), (0xB4, 4)
    ]

    func pollFrames() -> [Data] {
        guard confirmed else { return [] }
        let (register, count) = Self.reads[cursor]
        cursor = (cursor + 1) % Self.reads.count
        return [Self.read(register, count)]
    }

    static var initialRead: Data { read(0xBC, 6) }

    private static func read(_ register: UInt8, _ count: UInt8) -> Data {
        let request: [UInt8] = [3, 9, 1, register, count]
        let sum = 65535 - request.reduce(0) { $0 + Int($1) }
        return Data([0x55, 0xAA] + request + [UInt8(sum & 255), UInt8(sum >> 8)])
    }

    private func consume(_ frame: [UInt8], into t: inout Telemetry, at now: Date) -> Bool {
        guard frame[4] == 1, Self.reads.contains(where: {
            $0.0 == frame[5] && Int($0.1) == frame.count - 8
        }) else { return false }
        let b = Bytes(frame)
        switch frame[5] {
        case 0xBC:
            let volts = Double(b.u16le(6)) / 100
            guard volts > 0, volts < 150 else {
                electricalAt = .distantPast
                stats.rejected += 1
                return false
            }
            pending.voltage = volts
            pending.current = Double(b.s16le(8)) / 100
            pending.currentReceived = true
            electricalAt = now
        case 0xB7:
            pending.totalDistance = Double(b.u16le(6) + (b.u16le(8) << 16)) / 1000
            pending.tripDistance = Double(b.u16le(10)) / 100
            pending.tripReceived = true
        case 0xBB:
            pending.temperature = Double(b.s16le(6)) / 10
        case 0xB4:
            guard b.u16le(6) <= 100 else { stats.rejected += 1; return false }
            confirmed = true
            guard (0...3).contains(now.timeIntervalSince(electricalAt)) else { return false }
            pending.reportedBatteryPercent = b.u16le(6)
            pending.speed = Double(b.u16le(8)) / 1000
            pending.sampleReceived = true
            pending.timestamp = now
            t = pending
            return true
        default: return false
        }
        confirmed = true
        return false
    }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        feed(data, into: &t, cells: cells, at: .now)
    }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int, at now: Date) -> Bool {
        var updated = false
        buffer += data
        while buffer.count >= 4 {
            guard buffer.starts(with: [0x55,0xAA]), buffer[2] >= 2, buffer[3] == 9 else {
                buffer.removeFirst()
                continue
            }
            let n = Int(buffer[2]) + 6
            guard buffer.count >= n else { break }
            if Self.valid(Array(buffer.prefix(n))) {
                if consume(Array(buffer.prefix(n)), into: &t, at: now) { updated = true }
                stats.decoded += 1
                buffer.removeFirst(n)
            } else {
                stats.checksumFailure()
                buffer.removeFirst()
            }
        }
        return updated
    }
    func encode(_ cmd: WheelCommand) -> [Data] { [] }
}

struct GarageReconnect {
    static func enabled(_ wheels: [KnownWheel]) -> [UUID] {
        var seen = Set<UUID>()
        return wheels.sorted { $0.lastSeen > $1.lastSeen }.compactMap { wheel in
            guard seen.insert(wheel.id).inserted, wheel.automaticConnection != false else { return nil }
            return wheel.id
        }
    }

    static func needsScan(known: [UUID], saved: Bool, pending: Set<UUID>) -> Bool {
        !saved || known.contains { !pending.contains($0) }
    }

    static func candidates(known: [UUID], available: Set<UUID>, pending: Set<UUID>,
                           active: UUID?, paused: Bool) -> [UUID] {
        guard active == nil, !paused else { return [] }
        var seen = pending
        return known.filter { available.contains($0) && seen.insert($0).inserted }
    }

    static func accept(_ id: UUID, known: [UUID], pending: Set<UUID>, active: UUID?, paused: Bool) -> Bool {
        !paused && active == nil && pending.contains(id) && known.contains(id)
    }
}

struct BLESession {
    private(set) var target: UUID?
    private(set) var pendingSince: Date?
    private(set) var discoverySince: Date?
    private(set) var manual = false

    mutating func select(_ id: UUID) {
        self = BLESession()
        target = id
    }
    mutating func stop() {
        self = BLESession()
        manual = true
    }
    mutating func discover(at now: Date) { discoverySince = now }
    mutating func subscribed() { discoverySince = nil }
    mutating func wrote(at now: Date?) { pendingSince = now }
    func timedOut(at now: Date) -> Bool {
        if let pendingSince, now.timeIntervalSince(pendingSince) > 5 { return true }
        if let discoverySince, now.timeIntervalSince(discoverySince) > 15 { return true }
        return false
    }
    func shouldReconnect(_ id: UUID) -> Bool { !manual && target == id }
}


extension Telemetry {
    func hasPWM(_ profile: BLEProfile?) -> Bool {
        switch profile {
        case .gotway, .kingsong, .nosfet, .veteran: return pwmReceived
        case .ninebotLegacy: return false
        default: return true
        }
    }

    func hasCurrent(_ profile: BLEProfile?) -> Bool {
        if profile == .gotway { return currentReceived }
        if currentEstimated { return hasPWM(profile) }
        return true
    }
}

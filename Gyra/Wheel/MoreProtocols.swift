import Foundation

// MARK: - InMotion V1 (V5, V8, V10, L6, L8, R1, Glide)
//
// V1 status is a separate extended response. It never advances the ride clock.
struct InMotionV1Settings: Equatable {
    let pedalSensitivity: Int?
    let ridingMode: Int?
    let model: String?
    let firmware: String
    let pedalAngle: Double
    let tiltback: Double
    let volume: Int?
    let leds: Bool?
    let headlight: Bool
    let handleButton: Bool?
    let received: Date

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= 81 else { return nil }
        let b = Bytes(bytes)
        let models = [80: "V8", 86: "V8F", 87: "V8S", 100: "V10S", 101: "V10SF",
                      140: "V10", 141: "V10F", 142: "V10T", 143: "V10FT"]
        if bytes.count >= 108 {
            let code: Int? = b[107] > 0 ? Int("\(b[107])\(b[104])") : Int(b[104])
            model = code.flatMap { models[$0] }
        } else { model = nil }
        firmware = "\(b[27]).\(b[26]).\(b.u16le(24))"
        pedalAngle = Double(b.s16le(58)) + Double(b.u16le(56)) / 65536
        tiltback = Double(b.u16le(60)) / 1000
        headlight = b[80] & 1 != 0
        pedalSensitivity = bytes.count > 124 && (64...128).contains(b[124])
            ? Int((Double(Int(b[124]) - 64) * 1.5625).rounded()) : nil
        ridingMode = bytes.count > 132 && b[132] <= 1 ? Int(b[132]) : nil
        volume = bytes.count >= 127 && b.u16le(125) <= 10000 ? b.u16le(125) / 100 : nil
        leds = bytes.count >= 131 ? (b[130] & 1 != 0) : nil
        handleButton = bytes.count >= 130 ? (b[129] & 1 != 0) : nil
        received = .now
    }
}

final class InMotionV1Protocol: WheelProtocol {
    private(set) var stats = DecoderStats()
    let brand = WheelBrand.inmotion
    let reportsLimit = false
    private var buf: [UInt8] = []
    private let speedFactor: Double
    private var nextStatus = Date.distantPast
    private var hasValues = false
    private(set) var settings: InMotionV1Settings?

    init(model: String) { speedFactor = WheelCatalog.inMotionModel(model) == "R1" ? 1000 : 3812 }

    private func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    private func s32(_ b: [UInt8], _ i: Int) -> Int { Int(Int32(bitPattern: le32(b, i))) }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        buf += data
        var updated = false
        while let msg = nextMessage() {
            guard msg.count >= 16 else { continue }
            let id = le32(msg, 0)
            guard msg[12] == 0xFE, msg[14] == 1 else { stats.rejected += 1; continue }
            let ex = Array(msg.dropFirst(16))
            if id == 0x0F55_0114 {
                guard let snapshot = InMotionV1Settings(ex) else { stats.rejected += 1; continue }
                settings = snapshot
                stats.decoded += 1
                continue
            }
            if id == 0x0F55_0113 {
                guard ex.count >= 48, (1...30000).contains(le32(ex, 24)),
                      abs(Double(s32(ex, 12) + s32(ex, 16))) * 3.6 <= 200 * speedFactor * 2 else {
                    stats.rejected += 1
                    continue
                }
                hasValues = true
                if let settings {
                    t.controllerModel = settings.model
                    t.firmwareVersion = settings.firmware
                    t.lightOn = settings.headlight
                }
                t.speed = abs(Double(s32(ex, 12) + s32(ex, 16))) * 3.6 / (speedFactor * 2)
                t.current = Double(s32(ex, 20)) / 100
                t.voltage = Double(le32(ex, 24)) / 100
                t.temperature = Double(Int8(bitPattern: ex[32]))
                t.totalDistance = Double(le32(ex, 44)) / 1000
                if ex.count >= 52 {
                    t.tripReceived = true
                    t.tripDistance = Double(le32(ex, 48)) / 1000
                }
                t.pwm = min(100, abs(t.current) * 2.5)       // pas de PWM envoyé : estimation (VALIDER)
                t.sampleReceived = true
                t.timestamp = .now
                stats.decoded += 1; updated = true
            }
        }
        return updated
    }

    private func nextMessage() -> [UInt8]? {
        guard let h = firstIndex([0xAA, 0xAA]) else { buf = Array(buf.suffix(1)); return nil }
        if h > 0 { buf.removeFirst(h) }
        var out: [UInt8] = []
        var i = 2
        while i < buf.count {
            let c = buf[i]
            if c == 0xA5 { guard i + 1 < buf.count else { return nil }; out.append(buf[i + 1]); i += 2; continue }
            if c == 0x55, i + 1 < buf.count, buf[i + 1] == 0x55 {
                buf.removeFirst(i + 2)
                guard out.count >= 17 else { return nextMessage() }
                let check = out.removeLast()
                guard UInt8(truncatingIfNeeded: out.reduce(0) { $0 + Int($1) }) == check else { stats.checksumFailure(); return nextMessage() }
                return out
            }
            if c == 0xAA, i + 1 < buf.count, buf[i + 1] == 0xAA { buf.removeFirst(i); return nextMessage() }
            out.append(c); i += 1
        }
        if buf.count > 4096 { buf.removeAll() }
        return nil
    }

    private func firstIndex(_ p: [UInt8]) -> Int? {
        guard buf.count >= p.count else { return nil }
        for i in 0...(buf.count - p.count) where Array(buf[i..<(i + p.count)]) == p { return i }
        return nil
    }

    func refreshSettings() { nextStatus = .distantPast }

    func headlightPacket(_ target: Bool) -> Data? {
        guard hasValues, let settings, settings.model != nil, settings.headlight != target,
              (0...15).contains(Date().timeIntervalSince(settings.received)) else { return nil }
        var body: [UInt8] = [0x0D, 1, 0x55, 0x0F, target ? 1 : 0, 0, 0, 0, 0, 0, 0, 0, 8, 5, 0, 0]
        body.append(body.reduce(UInt8(0), &+))
        return Data([0xAA, 0xAA] + body + [0x55, 0x55])
    }

    // Keep the entire delimiter for the second write. Never fragment arbitrary controls.
    func controlFragments(_ packet: Data, maximum: Int) -> [Data]? {
        guard maximum == 20, packet.count == 21 else { return nil }
        let bytes = Bytes(Array(packet))
        let volume = bytes.u16le(6) / 100
        guard packet == headlightPacket(true) || packet == headlightPacket(false) ||
              packet == ledPacket(true) || packet == ledPacket(false) ||
              packet == volumePacket(volume) else { return nil }
        return [Data(packet.prefix(19)), Data(packet.suffix(2))]
    }

    func ledPacket(_ target: Bool) -> Data? {
        guard hasValues, let settings, settings.model != nil, let current = settings.leds,
              current != target, (0...15).contains(Date().timeIntervalSince(settings.received)) else { return nil }
        var body: [UInt8] = [0x16, 1, 0x55, 0x0F, 0xB2, 0, 0, 0, target ? 15 : 16, 0, 0, 0, 8, 5, 0, 0]
        body.append(body.reduce(UInt8(0), &+))
        return Data([0xAA, 0xAA] + body + [0x55, 0x55])
    }

    func volumePacket(_ target: Int) -> Data? {
        guard hasValues, let settings, settings.model != nil, let level = settings.volume,
              (0...15).contains(Date().timeIntervalSince(settings.received)),
              (1...100).contains(target), (1...5).contains(abs(target - level)) else { return nil }
        let value = target * 100
        var body: [UInt8] = [0x0A, 0x06, 0x55, 0x0F, UInt8(value & 255), UInt8(value >> 8),
                             0, 0, 0, 0, 0, 0, 8, 5, 0, 0]
        body.append(body.reduce(UInt8(0), &+))
        return Data([0xAA, 0xAA] + body + [0x55, 0x55])
    }

    // Fixed-size read requests. The identifier contains a single literal 55.
    private static func read(status: Bool) -> Data {
        var body: [UInt8] = [status ? 0x14 : 0x13, 0x01, 0x55, 0x0F]
        body += [UInt8](repeating: 0xFF, count: 8)
        body += [0xFE, 5, 0, status ? 1 : 0]
        body.append(body.reduce(UInt8(0), &+))
        return Data([0xAA, 0xAA] + body + [0x55, 0x55])
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        if case .keepAlive = cmd { return pollFrames() }
        return []
    }

    func pollFrames() -> [Data] {
        if hasValues, Date() >= nextStatus {
            nextStatus = Date().addingTimeInterval(10)
            return [Self.read(status: true)]
        }
        return [Self.read(status: false)]
    }

    func fragments(for packet: Data, maximum: Int) -> [Data]? {
        guard maximum >= 20, packet == Self.read(status: false) || packet == Self.read(status: true) else { return nil }
        if packet.count <= maximum { return [packet] }
        return [Data(packet.prefix(maximum)), Data(packet.dropFirst(maximum))]
    }
}

// MARK: - VESC
//
// Protocole public du projet VESC : 02 <len> <données> <CRC16 XMODEM> 03. COMM_GET_VALUES (4), valeurs grand-boutiste.
// Vitesse = tours moteur ÷ (pôles/2) × circonférence. Pôles et diamètre : valeurs par défaut (VALIDER par engin).

final class VescProtocol: WheelProtocol {
    private(set) var stats = DecoderStats()
    let brand = WheelBrand.vesc
    let reportsLimit = false
    private var buf: [UInt8] = []
    let poles: Int, wheelDiameter: Double

    init(poles: Int = 30, wheelDiameter: Double = 0.28) { self.poles = poles; self.wheelDiameter = wheelDiameter }

    static func crc16(_ d: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0
        for b in d {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    static func packet(_ payload: [UInt8]) -> Data {
        let crc = crc16(payload)
        let head: [UInt8] = payload.count < 256 ? [0x02, UInt8(payload.count)] : [0x03, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        return Data(head + payload + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0x03])
    }

    func feed(_ data: Data, into t: inout Telemetry, cells: Int) -> Bool {
        buf += data
        var updated = false
        while !buf.isEmpty {
            let start = buf[0]
            guard start == 0x02 || start == 0x03 else { buf.removeFirst(); continue }
            let hl = start == 0x02 ? 2 : 3
            guard buf.count >= hl else { break }
            let len = start == 0x02 ? Int(buf[1]) : Int(buf[1]) << 8 | Int(buf[2])
            guard len > 0, len <= 1024 else { buf.removeFirst(); continue }
            let total = hl + len + 3
            guard buf.count >= total else { break }
            let pkt = Array(buf[0..<total])
            let payload = Array(pkt[hl..<(hl + len)])
            let crc = UInt16(pkt[hl + len]) << 8 | UInt16(pkt[hl + len + 1])
            guard pkt[total - 1] == 0x03, Self.crc16(payload) == crc else { stats.checksumFailure(); buf.removeFirst(); continue }
            buf.removeFirst(total)
            if payload[0] == 4, payload.count >= 54 {
                let f = Bytes(payload)
                func s32(_ i: Int) -> Int { Int(Int32(bitPattern: UInt32(f.u32be(i)))) }
                guard poles > 0, poles.isMultiple(of: 2), wheelDiameter.isFinite, wheelDiameter > 0,
                      f.s16be(27) > 0, abs(f.s16be(21)) <= 1000, s32(49) >= 0 else {
                    stats.rejected += 1
                    continue
                }
                let circ = Double.pi * wheelDiameter
                let rpm = Double(s32(23)) / (Double(poles) / 2)
                t.temperature = Double(f.s16be(1)) / 10
                t.phaseCurrent = Double(s32(5)) / 100
                t.current = Double(s32(9)) / 100
                t.pwm = min(100, abs(Double(f.s16be(21)) / 1000) * 100)
                t.speed = abs(rpm * circ * 60 / 1000)
                t.voltage = Double(f.s16be(27)) / 10
                t.tripReceived = true
                t.tripDistance = Double(s32(49)) / (Double(poles) * 3) * circ / 1000
                t.sampleReceived = true
                t.timestamp = .now
                stats.decoded += 1; updated = true
            }
        }
        return updated
    }

    func encode(_ cmd: WheelCommand) -> [Data] {
        if case .keepAlive = cmd { return pollFrames() }
        return []      // lecture seule : aucun réglage n’est écrit sur un VESC
    }
    func pollFrames() -> [Data] { [Self.packet([4])] }
}

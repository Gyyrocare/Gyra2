import Foundation

// Synthetic fixtures only. Run with tools/test-ble.sh on macOS.
func check(_ ok: Bool, _ label: String) {
    precondition(ok, label)
    print("PASS", label)
}
check(VescProtocol.crc16(Array("123456789".utf8)) == 0x31C3, "XMODEM check vector")
var t = Telemetry()
var gw = [UInt8](repeating: 0, count: 20) + [0x5A,0x5A,0x5A,0x5A]
gw[0] = 0x55
gw[1] = 0xAA
gw[2] = 0x17
gw[3] = 0x70
gw[5] = 100
for cut in 1..<24 {
    let decoder = GotwayProtocol()
    check(!decoder.feed(Data(gw.prefix(cut)), into: &t, cells: 32), "partial \(cut)")
    check(decoder.feed(Data(gw.dropFirst(cut)), into: &t, cells: 32) && t.voltage == 120 && t.speed == 3.6, "split \(cut)")
}
var bad = gw
bad[23] = 0
check(!GotwayProtocol().feed(Data(bad), into: &t, cells: 32), "bad footer")
var second = gw
second[3] = 0
check(GotwayProtocol().feed(Data(bad + gw + second), into: &t, cells: 16) && t.voltage == 58.88, "resync and multiple")
check(WheelCatalog.guess(name: "NF8550").brand == .nosfet, "NF name hint")
check(InMotionV2Protocol(model: "P6").pollFrames() == [Data([0xAA,0xAA,0x14,1,4,0x11])], "V2 read XOR")
check(BLEProfile.serial(gw, name: "?") == .gotway, "anonymous serial")
check(BLEProfile.serial(bad, name: "GW") == nil, "header alone insufficient")
var impossible = gw
impossible[2] = 0
check(!GotwayProtocol().feed(Data(impossible), into: &t, cells: 16), "implausible voltage")
for profile in BLEProfile.allCases {
    check(!profile.permits(.setSpeedLimit(25)) && !profile.permits(.lock(true)), "no unverified writes")
}
let hex = gw.map { String(format: "%02X", $0) }.joined(separator: " ")
let recording = BLERecording(profile: nil, name: "?", cells: 16, frames: [
    .init(t: 0, d: ">", hex: hex), .init(t: 5, d: "<", hex: hex)])
let replay = try JSONDecoder().decode(BLERecording.self, from: JSONEncoder().encode(recording)).replay()
check(replay.1.decoded == 1 && replay.0.voltage == 60, "JSON RX only")
var page = [UInt8](repeating: 0, count: 87)
page.replaceSubrange(0..<4, with: [0xDC,0x5A,0x5C,83])
page[46] = 5
page[52] = 16
for i in 0..<15 { page[53 + i*2] = 15; page[54 + i*2] = 160 }
func seal(_ bytes: inout [UInt8]) {
    let crc = VeteranProtocol.crc32(bytes.dropLast(4))
    bytes.replaceSubrange((bytes.count-4)..., with: [24,16,8,0].map { UInt8(truncatingIfNeeded: crc >> $0) })
}
check(VeteranProtocol.crc32(Array("123456789".utf8)[...]) == 0xCBF43926, "CRC32 check vector")
seal(&page)
let nf = VeteranProtocol(brand: .nosfet)
_ = nf.feed(Data(page), into: &t, cells: 16)
check(t.bms.isEmpty, "no partial packs")
page[46] = 6
check(!nf.feed(Data(page), into: &t, cells: 16) && nf.stats.checksumErrors == 1, "reject mutated BMS")
seal(&page)
_ = nf.feed(Data(page), into: &t, cells: 16)
check(t.bms[0] == nil && t.bms[1] == Array(repeating: 4.0, count: 16), "pack B identity")
var vesc = VescProtocol.packet([4])
vesc[3] ^= 1
let v = VescProtocol()
check(!v.feed(vesc, into: &t, cells: 16) && v.stats.checksumErrors == 1, "bad CRC")

var ks = [UInt8](repeating: 0, count: 20)
ks[0] = 0xAA
ks[1] = 0x55
ks[2] = 0xD0
ks[3] = 0x20
ks[4] = 0x9C
ks[5] = 0xFF
ks[16] = 0xA9
check(KingsongProtocol().feed(Data(ks), into: &t, cells: 20) && t.speed == 1, "signed KS reverse")

for (raw, n) in [(5000,36), (8000,42), (501000,36), (504000,30)] {
    let decoder = VeteranProtocol()
    var sample = Telemetry()
    var frame = page
    frame[28] = UInt8(truncatingIfNeeded: raw >> 8)
    frame[29] = UInt8(truncatingIfNeeded: raw)
    frame[30] = UInt8(truncatingIfNeeded: raw >> 16)
    for part in 1...3 {
        frame[46] = UInt8(part)
        seal(&frame)
        check(BLEProfile.serial(frame, name: "?") == (raw >= 501000 ? .nosfet : .veteran), "controller family")
        _ = decoder.feed(Data(frame), into: &sample, cells: n)
    }
    check(sample.bms[0]?.count == n, "BMS page count")
}
let legacy: [UInt8] = [0x55,0xAA,2,9,1,2,0xF1,0xFF]
check(BLEProfile.serial(legacy, name: "?") == .ninebotLegacy, "Ninebot envelope")
let nine = NinebotLegacyProtocol()
_ = nine.feed(Data(legacy.prefix(3)), into: &t, cells: 16)
_ = nine.feed(Data(legacy.dropFirst(3) + legacy), into: &t, cells: 16)
check(nine.stats.decoded == 2 && nine.pollFrames().isEmpty, "passive Ninebot")

var session = BLESession()
let a = UUID(), b = UUID(), now = Date()
session.select(a)
session.discover(at: now)
check(session.timedOut(at: now.addingTimeInterval(16)), "discovery timeout")
session.subscribed()
session.wrote(at: now)
check(session.timedOut(at: now.addingTimeInterval(6)), "write timeout")
session.select(b)
check(!session.timedOut(at: now.addingTimeInterval(60)) && !session.shouldReconnect(a), "switch resets timers")
check(session.shouldReconnect(b), "current target reconnects")
session.stop()
check(!session.shouldReconnect(b), "manual stop")
var body = [UInt8](repeating: 0, count: 66)
body[0] = 0x10
body[1] = 0x27
body[40] = 196
body[4] = 200
var payload: [UInt8] = [0x14,67,0x84] + body
payload.append(payload.reduce(0, ^))
let v2 = InMotionV2Protocol(model: "V12")
check(v2.feed(Data([0xAA,0xAA] + payload), into: &t, cells: 24) && t.voltage == 100 && t.temperature == 20 && t.speed == 2, "V2 synthetic layout")
payload[5] ^= 1
check(!v2.feed(Data([0xAA,0xAA] + payload), into: &t, cells: 24) && v2.stats.checksumErrors == 1, "V2 corrupt XOR")
let v1 = InMotionV1Protocol(model: "V8")
var read = v1.pollFrames()[0]
read[2] ^= 1
check(!v1.feed(read, into: &t, cells: 20) && v1.stats.checksumErrors == 1, "V1 corrupt sum")

var pack = gw
pack[18] = 3
for i in 0..<8 { pack[2+i*2] = 15; pack[3+i*2] = 160 }
var battery = Telemetry()
let begode = GotwayProtocol()
_ = begode.feed(Data(pack), into: &battery, cells: 16)
check(battery.bms.isEmpty, "Begode partial pack")
pack[19] = 1
_ = begode.feed(Data(pack), into: &battery, cells: 16)
check(battery.bms[1]?.count == 16 && battery.bms[0] == nil, "Begode pack B")
pack[18] = 7
pack[2] = 255
pack[3] = 156
pack[8] = 0
pack[9] = 42
_ = begode.feed(Data(pack), into: &battery, cells: 16)
check(battery.current == -1 && battery.pwm == 42, "Begode electrical")

let king = KingsongProtocol()
var info = Telemetry()
var msg = [UInt8](repeating: 0, count: 20)
msg[0] = 0xAA
msg[1] = 0x55
msg[16] = 0xBB
let model = Array("KS-S22-0123".utf8)
msg.replaceSubrange(2..<(2 + model.count), with: model)
_ = king.feed(Data(msg), into: &info, cells: 14)
check(info.controllerModel == "KS-S22" && info.firmwareVersion == "1.23", "KS firmware")
msg[16] = 0xF1
msg[17] = 1
msg[2] = 0xA4
msg[3] = 0x0B
_ = king.feed(Data(msg), into: &info, cells: 14)
check(info.packTemperatures[0]?.first == 25, "KS temperature")
for i in 0..<7 { msg[2+i*2] = 160; msg[3+i*2] = 15 }
for i in 2...3 {
    msg[17] = UInt8(i)
    _ = king.feed(Data(msg), into: &info, cells: 14)
}
do {
    var sample = Telemetry()
    let time = Date()
    sample.bms = [0: [3.8, 3.9], 1: [3.7, 4.0]]
    sample.cellDates = [0: time]
    check(sample.sharedCellRange == nil, "missing timestamp isolates BMS scales")
    sample.cellDates[1] = time.addingTimeInterval(10)
    check(sample.sharedCellRange == (3.7...4.0), "synchronous BMS scale")
    sample.cellDates[1] = time.addingTimeInterval(11)
    check(sample.sharedCellRange == nil, "unsynchronized BMS scales")
    sample.cellDates[1] = time
    sample.bms[1] = [3.7, 4.0, 3.9]
    check(sample.sharedCellRange == nil, "different series counts")
    sample.packTemperatures[3] = [25]
    sample.temperatureDates[3] = time.addingTimeInterval(5)
    check(sample.batteryPackIDs == [0,1,3], "include temperature-only packs")
    sample.expirePacks(at: time.addingTimeInterval(61))
    check(sample.batteryPackIDs == [3] && sample.sharedCellRange == nil, "expire cell pages independently")
}
check(info.bms[0]?.count == 14, "KS two pages")
do {
    var frame = msg
    let start = Date()
    var sample = info
    let original = sample.cellDates[0]
    func receivePage(_ page: UInt8, _ offset: Double) {
        frame[17] = page
        _ = king.feed(Data(frame), into: &sample, cells: 14, at: start.addingTimeInterval(offset))
    }
    receivePage(3, 0)
    check(sample.cellDates[0] == original, "KS duplicate tail cannot renew cells")
    receivePage(2, 1)
    check(sample.bms[0] == info.bms[0], "KS last complete pack remains visible")
    receivePage(3, 12)
    check(sample.cellDates[0] == original && sample.packReception[0]?.issue == .timeout, "KS stale cycle")
    receivePage(2, 13)
    receivePage(3, 14)
    check(sample.cellDates[0] == start.addingTimeInterval(13), "KS complete cycle recovery")
}

var can = [UInt8](repeating: 0, count: 16 + 52)
can.replaceSubrange(0..<4, with: [0x13,1,0x55,0x0F])
can[12] = 0xFE
can[14] = 1
can[28] = 0xE4
can[29] = 0x0E
can[32] = 0xE4
can[33] = 0x0E
can.replaceSubrange(36..<40, with: [156,255,255,255])
can[40] = 0x40
can[41] = 0x1F
can[60] = 0xD0
can[61] = 7
can[64] = 0xE8
can[65] = 3
can.append(can.reduce(UInt8(0)) { $0 &+ $1 })
var wire: [UInt8] = [0xAA,0xAA]
for byte in can {
    if [0xAA,0x55,0xA5].contains(byte) { wire.append(0xA5) }
    wire.append(byte)
}
wire += [0x55,0x55]
var motion = Telemetry()
check(v1.feed(Data(wire), into: &motion, cells: 20), "InMotion extended")
check(abs(motion.speed - 3.6) < 0.0001 && motion.current == -1 && motion.tripDistance == 1 && motion.totalDistance == 2, "InMotion V1 units")
check(InMotionV2Protocol(model: "?").pollFrames().isEmpty, "no unknown polling")
for name in ["E20", "E20L", "V3", "V5", "V5F", "V8", "V8N", "V8F", "V8S", "V10", "V10F", "V10S", "V10SF", "V10T", "V10FT", "L6", "L8", "R1", "Glide"] {
    let label = "InMotion_" + name + "-1234"
    check(WheelCatalog.guess(name: label).brand == .inmotion, "IM brand " + name)
    check(WheelCatalog.isInMotionV1(name: label) == !name.hasPrefix("E20"), "V1 family " + name)
    check(InMotionV2Protocol(model: label).pollFrames().isEmpty, "no speculative V2 read " + name)
}
for name in ["P60", "V130", "V110", "V120", "X10", "V90", "V140"] {
    check(InMotionV2Protocol(model: name).layout == nil, "reject prefix collision " + name)
}
check(WheelCatalog.guess(name: "X1-1234").brand == .inmotion, "X1 discovery")
check(InMotionV2Protocol(model: "InMotion_V12-S-1234").layout?.speed == 9, "V12 S layout")
check(InMotionV2Protocol(model: "V12_HT-1234").layout?.speed == 5, "V12 HT layout")
check(InMotionV2Protocol(model: "V13 Pro").vModel == nil, "V13 Pro has independent controls")
for modelName in ["V11","V11Y","V12","V12S","V12 HT","V12 HS","V12 Pro","V13","V13 Pro","V14","P6","V9","X1","V6"] {
    let source = InMotionV2Protocol(model: modelName)
    let layout = source.layout!
    var block = [UInt8](repeating: 0, count: layout.minimum)
    block[0] = 0x84
    block[1] = 0x10
    block[2] = 0x27
    block[layout.speed] = 100
    block[layout.temperature] = 196
    var wrapped: [UInt8] = [0x12, UInt8(block.count + 1), 0x01] + block
    wrapped.append(wrapped.reduce(0, ^))
    check(source.feed(Data([0xAA,0xAA] + wrapped), into: &motion, cells: 24) && motion.speed == 1, "V2 layout " + modelName)
}

let scanID = UUID(uuidString: "ABC12300-0000-0000-0000-000000000000")!
let anonymous = WheelCatalog.discoveryName(local: nil, cached: nil, previous: nil, id: scanID)
check(anonymous == "BLE ABC123", "anonymous scan result")
for advertised in ["V8F-001", "V10-002", "INMOTION V10F"] {
    let found = WheelCatalog.discoveryName(local: advertised, cached: nil, previous: anonymous, id: scanID)
    check(WheelCatalog.guess(name: found).brand == .inmotion && WheelCatalog.isInMotionV1(name: found), "legacy discovery")
    check(WheelCatalog.discoveryName(local: "", cached: nil, previous: found, id: scanID) == found, "preserve name")
}

let p6 = InMotionV2Protocol(model: "P6-1234")
check(p6.lightingPacket(.headlight(true)) == nil, "no command before P6 telemetry")
check(!WheelManualAction.matches("P60") && !WheelManualAction.matches("V10") && WheelManualAction.matches("InMotion P6"), "P6 name boundary")
var response = [UInt8](repeating: 0, count: 87)
response[0] = 0x84
response[1] = 0x10
response[2] = 0x27
response[59] = 196
response[77] = 2
func statusPacket(_ block: [UInt8]) -> Data {
    var frame: [UInt8] = [0x14, UInt8(block.count)] + block
    frame.append(frame.reduce(0, ^))
    var bytes: [UInt8] = [0xAA,0xAA]
    for b in frame {
        if b == 0xAA || b == 0xA5 { bytes.append(0xA5) }
        bytes.append(b)
    }
    return Data(bytes)
}
var stationary = Telemetry()
check(p6.feed(statusPacket(response), into: &stationary, cells: 24) && stationary.lightOn == true, "P6 status bit")
check(p6.lightingPacket(.headlight(true)) == Data([0xAA,0xAA,0x14,4,0x60,0x50,1,1,0x20]), "P6 headlight on")
check(p6.lightingPacket(.headlight(false)) == Data([0xAA,0xAA,0x14,4,0x60,0x50,0,0,0x20]), "P6 headlight off")
check(p6.lightingPacket(.daytime(true)) == nil && p6.lightingPacket(.daytime(false)) == nil, "P6 no blind daytime")
check(p6.encode(.light(true)).isEmpty && !BLEProfile.inMotionV2.permits(.light(true)), "no automatic light")
let instant = stationary.timestamp
let stop = instant.addingTimeInterval(-2)
check(WheelManualAction.allowed(stationary, since: stop, at: instant), "stationary")
check(!WheelManualAction.allowed(stationary, since: stop, at: instant.addingTimeInterval(2)), "stale")
stationary.speed = 2
check(!WheelManualAction.allowed(stationary, since: stop, at: instant), "moving")
response[79] = 1
response[77] = 0
_ = p6.feed(statusPacket(response), into: &stationary, cells: 24)
check(stationary.lightOn == false && !WheelManualAction.allowed(stationary, since: stop, at: stationary.timestamp), "controller fault")

let legacyRead = v1.pollFrames()[0]
let partsV1 = v1.fragments(for: legacyRead, maximum: 20) ?? []
check(partsV1.map { $0.count } == [20, 1] && Data(partsV1.joined()) == legacyRead, "V1 serial MTU")
check(v1.fragments(for: read, maximum: 20) == nil, "V1 reject unrelated fragment")
check(v1.fragments(for: legacyRead, maximum: 22) == [legacyRead], "V1 full write")

let settingsRead = Data([0xAA,0xAA,0x14,2,0x20,0x20,0x16])
check(p6.pollFrames().last == settingsRead && p6.pollFrames().count == 1, "P6 limited settings reads")
check(p6.lightingPacket(.volume(70)) == nil, "no volume without readback")
var configP6 = [UInt8](repeating: 0, count: 51)
configP6[0] = 0xA0
configP6[1] = 0x20
configP6[22] = 156
configP6[23] = 255
configP6[29] = 65
configP6[49] = 33
let configFrame = statusPacket(configP6)
let previousTime = stationary.timestamp
_ = p6.feed(statusPacket(Array(configP6.dropLast())), into: &stationary, cells: 24)
check(p6.settings == nil, "short settings ignored")
_ = p6.feed(configFrame.prefix(18), into: &stationary, cells: 24)
check(!p6.feed(configFrame.dropFirst(18), into: &stationary, cells: 24) && stationary.timestamp == previousTime, "settings do not refresh motion")
check(p6.settings?.daytime == true && p6.settings?.split == true && p6.settings?.pedalAngle == -1, "P6 flags and signed angle")
check(p6.lightingPacket(.daytime(false)) == Data([0xAA,0xAA,0x14,3,0x60,0x4E,0,0x39]), "P6 daytime off")
check(p6.lightingPacket(.daytime(true)) == nil, "P6 no duplicate daytime command")
var daytimeOffConfig = configP6
daytimeOffConfig[49] &= 0xDF
_ = p6.feed(statusPacket(daytimeOffConfig), into: &stationary, cells: 24)
check(p6.lightingPacket(.daytime(true)) == Data([0xAA,0xAA,0x14,3,0x60,0x4E,1,0x38]), "P6 daytime on")
_ = p6.feed(configFrame, into: &stationary, cells: 24)
check(p6.settings?.volume == 65 && p6.lightingPacket(.volume(70)) == Data([0xAA,0xAA,0x14,3,0x60,0x26,70,0x17]), "volume packet")
check(p6.lightingPacket(.volume(0)) == nil && p6.lightingPacket(.volume(101)) == nil, "volume limits")

func ninebotReply(_ reg: UInt8, _ payload: [UInt8]) -> Data {
    var bytes: [UInt8] = [0x55, 0xAA, UInt8(payload.count + 2), 9, 1, reg] + payload
    let checksum = ~bytes.dropFirst(2).reduce(UInt16(0)) { $0 &+ UInt16($1) }
    bytes.append(UInt8(truncatingIfNeeded: checksum))
    bytes.append(UInt8(checksum >> 8))
    return Data(bytes)
}
var nineSample = Telemetry()
let speedReply = ninebotReply(0xB4, [80,0,0x10,0x27])
check(!nine.feed(speedReply, into: &nineSample, cells: 15), "no speed without voltage")
check(nine.pollFrames() == [Data([0x55,0xAA,3,9,1,0xBC,6,0x30,0xFF])], "legacy electrical query")
let nineInfo = ninebotReply(0xBC, [0x70,0x17,156,255,0,0]) + ninebotReply(0xBB, [250,0]) + ninebotReply(0xB7, [232,3,0,0,50,0])
check(!nine.feed(nineInfo, into: &nineSample, cells: 15), "no synthetic speed")
check(nine.feed(speedReply, into: &nineSample, cells: 15), "legacy sample")
check(nineSample.current == -1 && nineSample.voltage == 60 && nineSample.temperature == 25, "legacy electrical")
check(nineSample.speed == 10 && nineSample.reportedBatteryPercent == 80, "legacy speed")
check(nineSample.totalDistance == 1 && nineSample.tripDistance == 0.5, "legacy distance")

check(p6.lightingPacket(.volume(80)) == nil, "no large volume jumps")
check(nine.encode(.requestSettings).isEmpty, "no Ninebot settings writes")
check(NinebotLegacyProtocol.initialRead == Data([0x55,0xAA,3,9,1,0xBC,6,0x30,0xFF]), "legacy manual read")
do {
    let source = NinebotLegacyProtocol()
    let start = Date(timeIntervalSinceReferenceDate: 100)
    var sample = Telemetry()
    _ = source.feed(nineInfo, into: &sample, cells: 15, at: start)
    check(source.feed(speedReply, into: &sample, cells: 15, at: start.addingTimeInterval(3)), "Ninebot accepts three seconds")
    check(!source.feed(speedReply, into: &sample, cells: 15, at: start.addingTimeInterval(3.01)), "Ninebot stale electrical sample")
    let next = start.addingTimeInterval(4)
    _ = source.feed(nineInfo, into: &sample, cells: 15, at: next)
    _ = source.feed(ninebotReply(0xBC, [0,0,0,0,0,0]), into: &sample, cells: 15, at: next)
    check(!source.feed(speedReply, into: &sample, cells: 15, at: next), "Ninebot invalid voltage cancels pending sample")
    let controller = VescProtocol()
    var values = [UInt8](repeating: 0, count: 54)
    values[0] = 4
    values[27] = 2; values[28] = 88
    values[21] = 1; values[22] = 244
    var ride = Telemetry()
    check(controller.feed(VescProtocol.packet(values), into: &ride, cells: 16) && ride.voltage == 60 && ride.pwm == 50, "VESC electrical sample")
    values[21] = 4
    check(!controller.feed(VescProtocol.packet(values), into: &ride, cells: 16) && ride.pwm == 50, "VESC excessive duty rejected")
    values[21] = 1; values[27] = 0; values[28] = 0
    check(!controller.feed(VescProtocol.packet(values), into: &ride, cells: 16), "VESC zero voltage rejected")
}
let badNine = NinebotLegacyProtocol()
var badResponse = speedReply
badResponse[7] ^= 0x80
_ = badNine.feed(badResponse, into: &nineSample, cells: 15)
check(badNine.pollFrames().isEmpty && badNine.stats.checksumErrors == 1, "bad checksum cannot trigger polls")

let valuesV1 = InMotionV1Protocol(model: "V10").pollFrames()[0]
check(valuesV1 == Data([0xAA,0xAA,0x13,1,0x55,15,255,255,255,255,255,255,255,255,254,5,0,0,0x73,85,85]), "V1 values request")
check(legacyRead[2] == 0x14 && legacyRead[17] == 1 && legacyRead[18] == 0x75, "V1 remote status")
check(v1.volumePacket(65) == nil, "V1 no volume without status")
var statusV1 = [UInt8](repeating: 0, count: 131)
statusV1[27] = 2
statusV1[26] = 5
statusV1[24] = 7
statusV1[58] = 255
statusV1[59] = 255
statusV1[60] = 0x30
statusV1[61] = 0x75
statusV1[80] = 1
statusV1[104] = 1
statusV1[107] = 14
statusV1[125] = 0x70
statusV1[126] = 0x17
statusV1[129] = 1
var slowBody: [UInt8] = [0x14,1,0x55,15,131,0,0,0,0,0,0,0,254,5,1,0] + statusV1
slowBody.append(slowBody.reduce(UInt8(0), &+))
var slowWire: [UInt8] = [170,170]
for byte in slowBody {
    if [170,85,165].contains(byte) { slowWire.append(165) }
    slowWire.append(byte)
}
slowWire += [85,85]
let beforeStatus = motion.timestamp
for byte in slowWire {
    check(!v1.feed(Data([byte]), into: &motion, cells: 20), "status must not generate speed")
}
check(motion.timestamp == beforeStatus && v1.settings?.model == "V10F" && v1.settings?.firmware == "2.5.7", "V1 identification")
check(v1.settings?.volume == 60 && v1.settings?.pedalAngle == -1 && v1.settings?.tiltback == 30, "V1 settings")
check(v1.settings?.headlight == true && v1.settings?.handleButton == true, "V1 switch bits")
check(v1.volumePacket(65) == Data([170,170,10,6,85,15,100,25,0,0,0,0,0,0,8,5,0,0,254,85,85]), "V1 volume")
check(v1.volumePacket(0) == nil && v1.volumePacket(80) == nil, "V1 volume bounds")
statusV1[107] = 8
statusV1[104] = 6
check(InMotionV1Settings(statusV1)?.model == "V8F", "V8F model")
check(InMotionV1Settings(Array(statusV1.prefix(80))) == nil, "truncated status")

check(v1.ledPacket(true) == Data([170,170,22,1,85,15,178,0,0,0,15,0,0,0,8,5,0,0,73,85,85]), "V1 decorative LEDs")
check(v1.ledPacket(false) == nil && p6.lightingPacket(.legacyLEDs(true)) == nil, "LED capability gate")

func ksFrame(_ opcode: UInt8, _ payload: [UInt8] = []) -> Data {
    var frame = [UInt8](repeating: 0, count: 20)
    frame[0] = 170
    frame[1] = 85
    frame.replaceSubrange(2..<(2 + payload.count), with: payload)
    frame.replaceSubrange(16..<20, with: [opcode, 20, 90, 90])
    return Data(frame)
}
let ksReader = KingsongProtocol()
var ksLive = Telemetry()
let ksMotion = ksFrame(0xA9, [0xD0,0x20])
check(ksReader.pollFrames().isEmpty, "no blind KS polling")
_ = ksReader.feed(ksMotion, into: &ksLive, cells: 20)
check(ksReader.pollFrames().isEmpty, "one KS sample insufficient")
_ = ksReader.feed(ksMotion, into: &ksLive, cells: 20)
check(ksReader.pollFrames() == [ksFrame(0x9B)], "KS identify")
let ksBefore = ksLive
_ = ksReader.feed(ksFrame(0xBB, Array("KS-S22-234".utf8)), into: &ksLive, cells: 20)
check(ksReader.identified && ksReader.pollFrames() == [ksFrame(0x98)], "KS alarm request")
_ = ksReader.feed(ksFrame(0xB5, [0,0,15,0,20,0,25,0,30]), into: &ksLive, cells: 20)
check(ksLive.speedAlarms == [15,20,25] && ksLive.reportedLimit == 30, "KS thresholds")
_ = ksReader.feed(ksFrame(0xB5, [0,0,15,0,20,0,25,0,255]), into: &ksLive, cells: 20)
check(ksLive.reportedLimit == 30, "invalid limit ignored")
check(ksReader.decorationPacket(.magic, enabled: true, sample: ksLive) == nil, "no blind LED write")
check(ksReader.pollFrames() == [ksFrame(0x6D)], "KS magic request")
ksReader.didSend(ksFrame(0x6D), at: .now)
_ = ksReader.feed(ksFrame(0x6E, [1]), into: &ksLive, cells: 20)
check(ksLive.decorations[.magic]?.enabled == false, "KS magic inverted")
check(ksReader.decorationPacket(.magic, enabled: true, sample: ksLive) == ksFrame(0x6C, [0]), "KS magic on")
check(ksReader.pollFrames() == [ksFrame(0x80)], "KS spectra request")
ksReader.didSend(ksFrame(0x80), at: .now)
_ = ksReader.feed(ksFrame(0x4A, [1]), into: &ksLive, cells: 20)
check(ksReader.decorationPacket(.spectra, enabled: false, sample: ksLive) == ksFrame(0x7D, [0]), "KS spectra off")
check(ksReader.pollFrames() == [ksFrame(0x5B)], "KS palette request")
ksReader.didSend(ksFrame(0x5B), at: .now)
var ksB9 = ksFrame(0xB9)
ksB9[10] = 20
for voice: UInt8 in [0,1] {
    ksB9[11] = voice
    _ = ksReader.feed(ksB9, into: &ksLive, cells: 20)
    for mode in [KSHeadlight.on, .off] {
        check(ksReader.headlightPacket(mode, preserving: voice, sample: ksLive) == ksFrame(0x73, [mode.rawValue,voice]), "KS automatic to manual keeps voice")
    }
    check(ksReader.headlightPacket(.on, preserving: 1 - voice, sample: ksLive) == nil, "KS reject stale voice in automatic mode")
}
ksB9[10] = 18
ksB9[11] = 0
_ = ksReader.feed(ksB9, into: &ksLive, cells: 20)
check(ksReader.headlightPacket(.automatic, preserving: 0, sample: ksLive) == ksFrame(0x73, [20,0]), "preserve voice enabled")
check(ksReader.voicePacket(false, preserving: .on, sample: ksLive) == ksFrame(0x73, [18,1]), "disable voice preserves lamp")
check(ksReader.voicePacket(false, preserving: .off, sample: ksLive) == nil, "changed lamp blocks voice")
check(ksReader.voicePacket(true, preserving: .on, sample: ksLive) == nil, "unchanged voice")
ksB9[11] = 1
_ = ksReader.feed(ksB9, into: &ksLive, cells: 20)
check(ksReader.headlightPacket(.off, preserving: 0, sample: ksLive) == nil, "changed voice blocks write")
check(ksReader.headlightPacket(.off, preserving: 1, sample: ksLive) == ksFrame(0x73, [19,1]), "preserve voice disabled")
check(ksReader.voicePacket(true, preserving: .on, sample: ksLive) == ksFrame(0x73, [18,0]), "enable voice preserves lamp")
check(ksReader.encode(.light(true)).isEmpty, "no generic KS light writes")
let ksColors: [UInt8] = [255,0,0, 0,255,0, 0,0,255, 18,52,86]
_ = ksReader.feed(ksFrame(0x5C, ksColors), into: &ksLive, cells: 20)
guard let originalKS = ksLive.ledPalette else { fatalError("missing palette") }
check(originalKS.colors == [0xFF0000,0x00FF00,0x0000FF,0x123456], "RGB order")
let changedKS = ksReader.palettePacket(originalKS, slot: 1, rgb: 0xABCDEF, sample: ksLive)
check(changedKS == ksFrame(0x59, [255,0,0,171,205,239,0,0,255,18,52,86]), "preserve other slots")
check(ksReader.palettePacket(originalKS, slot: 4, rgb: 0, sample: ksLive) == nil, "invalid palette slot")
ksReader.requestPalette()
check(ksReader.pollFrames() == [ksFrame(0x5B)], "palette readback")
ksReader.didSend(ksFrame(0x5B), at: .now)
_ = ksReader.feed(ksFrame(0x5C, [UInt8](repeating: 1, count: 12)), into: &ksLive, cells: 20)
check(ksReader.palettePacket(originalKS, slot: 1, rgb: 0xABCDEF, sample: ksLive) == nil, "blocked stale palette")
check(ksReader.pollFrames() == [ksFrame(0x51)], "magic mode request")
ksReader.didSend(ksFrame(0x51), at: .now)
_ = ksReader.feed(ksFrame(0x52, [1]), into: &ksLive, cells: 20)
check(ksReader.modePacket(.magic, target: .breathing, sample: ksLive) == ksFrame(0x50, [3]), "magic mode selection")
check(ksReader.pollFrames() == [ksFrame(0x96)], "spectra mode request")
ksReader.didSend(ksFrame(0x96), at: .now)
_ = ksReader.feed(ksFrame(0x4D, [3]), into: &ksLive, cells: 20)
check(ksReader.modePacket(.spectra, target: .automatic, sample: ksLive) == ksFrame(0x97, [0]), "spectra automatic")
var brightnessRead = ksFrame(0x54)
brightnessRead[15] = 0xF2
check(ksReader.pollFrames() == [brightnessRead], "KS brightness request")
let brightnessResponse = ksFrame(0x54, [0,0,45])
_ = ksReader.feed(brightnessResponse, into: &ksLive, cells: 20)
check(ksLive.headlightBrightness == nil, "ignore unsolicited brightness")
ksReader.didSend(brightnessRead, at: Date().addingTimeInterval(-5))
_ = ksReader.feed(brightnessResponse, into: &ksLive, cells: 20)
check(ksLive.headlightBrightness == nil, "ignore stale brightness")
ksReader.didSend(brightnessRead, at: .now)
_ = ksReader.feed(brightnessRead, into: &ksLive, cells: 20)
check(ksLive.headlightBrightness == nil, "reject echo of read")
_ = ksReader.feed(brightnessResponse, into: &ksLive, cells: 20)
var brightnessWrite = brightnessRead
brightnessWrite[4] = 50
brightnessWrite[14] = 1
check(ksReader.brightnessPacket(50, from: 45, sample: ksLive) == brightnessWrite, "brightness write")
check(ksReader.brightnessPacket(55, from: 45, sample: ksLive) == nil, "brightness step")
check(ksReader.brightnessPacket(50, from: 48, sample: ksLive) == nil, "changed brightness")
ksReader.requestBrightness()
check(ksReader.pollFrames() == [brightnessRead], "brightness readback")
ksReader.didSend(brightnessRead, at: .now)
_ = ksReader.feed(brightnessWrite, into: &ksLive, cells: 20)
check(ksLive.headlightBrightness == 45, "write echo cannot confirm")
_ = ksReader.feed(ksFrame(0x54, [0,0,50]), into: &ksLive, cells: 20)
check(ksLive.headlightBrightness == 50, "confirmed brightness")
check(ksReader.pollFrames().isEmpty && !ksLive.advancesRide(from: ksBefore), "KS no duplicate ride events")
_ = ksReader.feed(ksFrame(0x4A, [0]), into: &ksLive, cells: 20)
check(ksLive.decorations[.spectra]?.enabled == true, "unsolicited LED response ignored")
ksReader.requestReadback(.spectra)
check(ksReader.pollFrames() == [ksFrame(0x80)], "explicit KS readback")
ksReader.didSend(ksFrame(0x80), at: .now)
_ = ksReader.feed(ksFrame(0x4A, [0]), into: &ksLive, cells: 20)
check(ksLive.decorations[.spectra]?.enabled == false, "KS readback confirmed")
_ = ksReader.feed(ksFrame(0xBB, Array("KS-TEST-100".utf8)), into: &ksLive, cells: 20)
check(!ksReader.identified && ksLive.headlightBrightness == nil && ksLive.decorations.isEmpty && ksReader.pollFrames().isEmpty, "unknown model stops polling")

var ksPacks = Telemetry()
let packA = ksFrame(0xF1, [0xD0,0x20,156,255, 0xE8,3, 0xD0,7, 42,0, 0xC4,9])
var pageA = packA
pageA[17] = 0
_ = ksReader.feed(pageA, into: &ksPacks, cells: 20)
check(ksPacks.packStatus[0]?.charge == 50 && ksPacks.packStatus[0]?.health == 80, "KS pack ratios")
check(ksPacks.packStatus[0]?.voltage == 84 && ksPacks.packStatus[0]?.current == -1, "KS pack electrical")
var pageB = pageA
pageB[16] = 0xF2
pageB[8] = 0
pageB[9] = 0
_ = ksReader.feed(pageB, into: &ksPacks, cells: 20)
check(ksPacks.packStatus[1]?.charge == nil && ksPacks.packStatus[0]?.charge == 50, "independent packs, no division by zero")

do {
    let decoder = KingsongProtocol()
    let time = Date(timeIntervalSinceReferenceDate: 700)
    var sample = Telemetry()
    var second = pageA
    second[16] = 0xF2
    second[2] = 0x9E // 83.50 V
    second[6] = 0xB0; second[7] = 4 // 1200 / 2000
    _ = decoder.feed(pageA, into: &sample, cells: 20, at: time)
    _ = decoder.feed(second, into: &sample, cells: 20, at: time.addingTimeInterval(10))
    check(sample.ksPackDifference?.volts == 0.5 && sample.ksPackDifference?.chargePoints == 10, "KS simultaneous packs")
    _ = decoder.feed(second, into: &sample, cells: 20, at: time.addingTimeInterval(11))
    check(sample.ksPackDifference == nil, "KS reject asynchronous comparison")
    var probes = ksFrame(0xF2, [0,0, 0xA4,0x0B, 0,0, 0xAE,0x0B])
    probes[17] = 1
    _ = decoder.feed(probes, into: &sample, cells: 20, at: time.addingTimeInterval(12))
    check(sample.packTemperatures[1] == [25,26] && sample.ksProbeNumbers[1] == [2,4], "KS preserve sparse sensor numbers")
    check(sample.probeNumber(pack: 1, index: 1) == 4, "KS displayed probe number")
    sample.expirePacks(at: time.addingTimeInterval(73))
    check(sample.ksProbeNumbers.isEmpty && sample.packTemperatures.isEmpty, "KS expire probe labels")
    check(ksPacks.ksPackDifference?.chargePoints == nil, "KS missing capacity is not zero charge")
}

func ksReplay(_ delay: Int) throws -> Telemetry {
    func recorded(_ t: Int, _ direction: String, _ bytes: Data) -> BLERecording.Frame {
        .init(t: t, d: direction, hex: bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
    }
    let frames = [
        recorded(0, "<", ksMotion),
        recorded(100, "<", ksMotion),
        recorded(200, "<", ksFrame(0xBB, Array("KS-S22-234".utf8))),
        recorded(250, ">", ksFrame(0x6D)),
        recorded(250 + delay, "<", ksFrame(0x6E, [0]))
    ]
    return try BLERecording(profile: .kingsong, name: "test", cells: 30, frames: frames).replay().0
}
let replayInTime = try ksReplay(100)
let replayLate = try ksReplay(3100)
check(replayInTime.decorations[.magic]?.enabled == true && replayLate.decorations.isEmpty, "recorded timing window")

let ksLog = try Data(contentsOf: URL(fileURLWithPath: "docs/synthetic/kingsong-settings.json"))
let (ksCaptured, ksStats) = try JSONDecoder().decode(BLERecording.self, from: ksLog).replay()
check(ksStats.rejected == 1 && ksCaptured.decorations[.magic]?.enabled == false, "late response ignored")
check(ksCaptured.decorationModes[.spectra]?.mode == .breathing, "captured spectra mode")
check(ksCaptured.ledPalette?.colors.last == 0x123456, "captured palette")
check(ksCaptured.packStatus[1]?.charge == 60 && ksCaptured.packCycles[0] == 42, "pack summary")

let legacyLamp = InMotionV1Protocol(model: "V10F")
var lampSample = Telemetry()
_ = legacyLamp.feed(Data(wire), into: &lampSample, cells: 20)
_ = legacyLamp.feed(Data(slowWire), into: &lampSample, cells: 20)
check(legacyLamp.headlightPacket(false) == Data([170,170,13,1,85,15,0,0,0,0,0,0,0,0,8,5,0,0,127,85,85]), "V1 lamp off")
check(legacyLamp.headlightPacket(true) == nil, "no duplicate V1 lamp write")

guard let lampOff = legacyLamp.headlightPacket(false),
      let lampParts = legacyLamp.controlFragments(lampOff, maximum: 20) else { fatalError("missing V8 lamp frames") }
check(lampParts.map { $0.count } == [19, 2] && lampParts[1] == Data([85,85]), "V8 short channel delimiter")
check(Data(lampParts.joined()) == lampOff, "V8 fragmented command preserves bytes")
check(legacyLamp.controlFragments(lampOff, maximum: 21) == nil, "V8 full channel single write")
check(legacyLamp.controlFragments(lampOff, maximum: 19) == nil, "unsupported short channel")
check(legacyLamp.controlFragments(legacyRead, maximum: 20) == nil, "reject V1 read as control")

for control in [legacyLamp.volumePacket(65), legacyLamp.ledPacket(true)] {
    guard let packet = control, let chunks = legacyLamp.controlFragments(packet, maximum: 20) else {
        fatalError("missing V8 control")
    }
    check(chunks.map { $0.count } == [19,2] && Data(chunks.joined()) == packet, "V8 volume and LED fragments")
    var corrupted = packet
    corrupted[7] ^= 1
    check(legacyLamp.controlFragments(corrupted, maximum: 20) == nil, "V8 reject unknown control")
}

for firmware in [501001, 8001] {
    var frame = [UInt8](repeating: 0, count: 87)
    frame.replaceSubrange(0..<6, with: [0xDC,0x5A,0x5C,83,0x27,0x10])
    frame[28] = UInt8(truncatingIfNeeded: firmware >> 8)
    frame[29] = UInt8(truncatingIfNeeded: firmware)
    frame[30] = UInt8(firmware >> 16)
    frame[46] = 8
    frame.replaceSubrange(24..<28, with: [0,245,1,44])
    frame[31] = 3
    frame[57] = 128
    frame[61] = 1
    frame[53] = 85
    frame[55] = 45
    frame[63] = 128
    seal(&frame)
    let nosfet = firmware == 501001
    let decoder = VeteranProtocol(brand: nosfet ? .nosfet : .leaperkim)
    var sample = Telemetry()
    frame[55] ^= 1
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    check(sample.veteranSettings == nil, "invalid config CRC")
    frame[55] ^= 1
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    guard let s = sample.veteranSettings else { fatalError("missing page 8") }
    check(sample.firmwareVersion == (nosfet ? "501.0.1" : "8.0.1"), "formatted firmware")
    check(sample.controllerSpeedAlarm == 24.5 && sample.reportedLimit == 30, "independent speed thresholds")
    check(sample.pedals == .hard && s.highSpeedMode == true && s.transport == nil, "controller flags")
    check(VeteranSettings(Bytes(frame), firmware: firmware, brand: nosfet ? .leaperkim : .nosfet) == nil, "wrong family on valid page 8")
    check(s.beeper == nil && s.brightness == 45 && s.packet(.lamp(false)) == nil, "page 8 fields")
    let lamp = nosfet ? Data([76,107,65,112,13,1,128,128,1,0x57,0xed,0x3b,0xd5])
                      : Data([76,100,65,112,13,1,0,128,1,0x6f,0xf8,0x32,0xf9])
    check(s.packet(.lamp(true)) == lamp, "controller lamp channel")
    check(s.packet(.brightness(50))?.suffix(4) == Data([0xec,0x94,0x52,0xc7]), "backlight CRC")
    check(s.packet(.display(1))?.suffix(4) == Data([0x1f,0xf9,0x6e,0x85]), "units CRC")
    check(s.pwmThreshold == 85 && s.packet(.beeper(5)) == nil, "PWM and absent beeper")
    frame[63] = 50
    seal(&frame)
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    let beeps = sample.veteranSettings?.packet(.beeper(55))
    check(beeps?.count == 28 && beeps?.suffix(4) == Data([0xca,0xb8,0x72,0x66]), "beeper CRC")
    check(sample.veteranSettings?.packet(.beeper(60)) == nil, "no large beeper jumps")
    frame[46] = 2
    frame[47] = 55
    seal(&frame)
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    check(sample.lateralCutoff == 55 && sample.pedalTiltDegrees == nil, "lateral angle on page 2")
    frame[46] = 0
    frame[67] = 255
    frame[68] = 131
    seal(&frame)
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    check(sample.pedalTiltDegrees == -1.25 && sample.lateralCutoff == 55, "signed pedal angle")
    frame[46] = 2
    frame[47] = 128
    seal(&frame)
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    check(sample.lateralCutoff == nil, "unknown cutoff")
    check(s.packet(.display(2)) == nil && s.packet(.brightness(101)) == nil, "controller bounds")
    sample.bms[0] = [4.1]
    frame[29] ^= 1
    frame[31] = 128
    frame[24] = 255
    seal(&frame)
    _ = decoder.feed(Data(frame), into: &sample, cells: 24)
    check(sample.veteranSettings == nil && sample.bms.isEmpty && sample.pedalTiltDegrees == nil, "no cross-firmware settings")
    check(sample.controllerSpeedAlarm == nil && sample.pedals == nil, "unknown data unavailable")
}
for name in ["V11Y","V13","V14"] {
    let decoder = InMotionV2Protocol(model: name)
    var sample = Telemetry()
    var live = [UInt8](repeating: 0, count: 88)
    live[0] = 0x84
    live[1] = 16
    live[2] = 39
    live[59] = 196
    if name == "V14" {
        _ = decoder.feed(statusPacket(Array(live.dropLast())), into: &sample, cells: 24)
        check(!decoder.receivedLightingStatus, "V14 truncated")
    }
    _ = decoder.feed(statusPacket(live), into: &sample, cells: 24)
    check(decoder.lightingPacket(.headlight(true)) == Data([170,170,20,3,96,80,1,0x26]), "V series lamp")
    var cfg = [UInt8](repeating: 0, count: 40)
    cfg[0] = 160
    cfg[1] = 32
    cfg[17] = 45
    _ = decoder.feed(statusPacket(cfg), into: &sample, cells: 24)
    check((decoder.lightingPacket(.volume(50)) != nil) == (name != "V11Y"), "volume by model")
    check(decoder.lightingPacket(.daytime(true)) == Data([170,170,20,3,96,45,1,0x5b]), "daytime")
    check(decoder.lightingPacket(.p6Light(.tail(true))) == nil, "P6 only")
}
check(p6.settings?.control(.logo(5)) == [0x44,5], "P6 logo")
check(p6.settings?.control(.tail(true)) == [0x3b,1], "P6 rear light")
check(p6.settings?.control(.indicators(4)) == [0x30,4], "P6 indicators")
check(p6.settings?.control(.indicators(5)) == nil, "P6 unknown mode")

var speedAlert = SpeedWarning()
check(SpeedWarning.threshold(configured: 24, personal: 16) == 16, "earlier personal threshold")
check(SpeedWarning.threshold(configured: 24, personal: 35) == 24, "retain global warning")
check(!speedAlert.crossed(speed: 23, threshold: 24), "below speed threshold")
check(speedAlert.crossed(speed: 24, threshold: 24), "alert at threshold")
check(!speedAlert.crossed(speed: 23.9, threshold: 24) && !speedAlert.crossed(speed: 25, threshold: 24), "no repeated alert")
check(!speedAlert.crossed(speed: 22, threshold: 24) && speedAlert.crossed(speed: 25, threshold: 24), "rearm warning")

var rideV1 = statusV1 + [0,1]
rideV1[124] = 96
check(InMotionV1Settings(rideV1)?.pedalSensitivity == 50, "V1 pedal sensitivity")
check(InMotionV1Settings(rideV1)?.ridingMode == 1, "V1 riding mode")
rideV1[124] = 255
check(InMotionV1Settings(rideV1)?.pedalSensitivity == nil && InMotionV1Settings(statusV1)?.ridingMode == nil, "V1 invalid or missing fields")
var rideP6 = configP6
rideP6.replaceSubrange(16..<22, with: [0x28,0x23,0x40,0x1F,0x34,0x21])
let rideSnapshot = P6Settings(Bytes(rideP6))
check(rideSnapshot?.dynamicPWM == 90 && rideSnapshot?.pwmAlarm1 == 80 && rideSnapshot?.pwmAlarm2 == 85, "P6 PWM triplet")
rideP6[17] = 255
check(P6Settings(Bytes(rideP6))?.dynamicPWM == nil, "P6 invalid PWM")

rideP6[26] = 0x11
rideP6[27] = 35
rideP6[28] = 55
check(P6Settings(Bytes(rideP6))?.pedals.sensitivity == 55, "P6 active pedal mode")
var rideV = [UInt8](repeating: 0, count: 40)
rideV.replaceSubrange(0..<6, with: [160,32,0xc4,9,0xd0,7])
rideV.replaceSubrange(10..<15, with: [156,255,0,45,65])
let v14Ride = InMotionVSettings(Bytes(rideV), model: "V14")
check(v14Ride?.pedalAngle == -1 && v14Ride?.pedals.sensitivity == 45, "V14 signed tilt and sensitivity")
check(v14Ride?.tiltback == 25 && v14Ride?.speedAlarm == 20, "V14 speed settings")
rideV[12] = 2
let v13Ride = InMotionVSettings(Bytes(rideV), model: "V13")
check(v13Ride?.pedals.sensitivity == nil && v13Ride?.speedAlarm == nil, "V13 unknown mode and no V14 alarm")

let outputDecoder = KingsongProtocol()
var outputSample = Telemetry()
let outputTime = Date()
var outputFrame = ksFrame(0xF5)
outputFrame[15] = 82
_ = outputDecoder.feed(outputFrame, into: &outputSample, cells: 20, at: outputTime)
check(outputSample.hasPWM(.kingsong) && outputSample.pwm == 82, "fresh KS output")
outputFrame[15] = 255
_ = outputDecoder.feed(outputFrame, into: &outputSample, cells: 20, at: outputTime.addingTimeInterval(2))
check(outputSample.pwm == 82, "invalid KS output does not saturate")
_ = outputDecoder.feed(ksMotion, into: &outputSample, cells: 20, at: outputTime.addingTimeInterval(4))
check(!outputSample.hasPWM(.kingsong), "stale KS output expires during telemetry")

let customWarnings = WheelWarnings(speed: 32, pwm: 78)
check(customWarnings.valid && customWarnings.effectivePWM(winter: true, rain: true) == 58, "wheel-specific PWM modifiers")
check(!WheelWarnings(speed: 0, pwm: 80).valid && !WheelWarnings(speed: 24, pwm: 101).valid, "reject invalid alerts")
var wheelA = KnownWheel(id: UUID(), name: "Test", brand: .nosfet, model: "Apex", cells: 36, capacityWh: 2400,
                        serial: "", odometerKm: 0, lastBattery: 0, lastSeen: .now, kmhPerVolt: 0.6)
let oldGarage = try JSONEncoder().encode(wheelA)
var wheelB = try JSONDecoder().decode(KnownWheel.self, from: oldGarage)
wheelB.id = UUID()
wheelA.warnings = customWarnings
let newGarage = try JSONEncoder().encode([wheelA, wheelB])
let restoredGarage = try JSONDecoder().decode([KnownWheel].self, from: newGarage)
check(restoredGarage[0].warnings == customWarnings && restoredGarage[1].warnings == nil, "independent alerts and old garage decoding")

let referenceID = [("Modèle", "Apex"), ("Firmware", "501.0.1"), ("Protocole", "nosfet")]
guard let initialReading = ControllerReference(rows: referenceID + [("Volume", "40 %"), ("PWM", "80 %")]),
      let newReading = ControllerReference(rows: referenceID + [("Volume", "45 %"), ("LED", "Actives")]),
      let differentVersion = ControllerReference(rows: [("Modèle", "Apex"), ("Firmware", "501.0.2"), ("Protocole", "nosfet"), ("Volume", "45 %")]) else {
    fatalError("invalid test reference")
}
let differences = initialReading.compare(with: newReading)
check(differences?.common == 1 && differences?.missing == 1 && differences?.changes == ["Volume · 40 % → 45 %"], "compare only common settings")
check(initialReading.compare(with: differentVersion) == nil, "no cross-firmware comparison")
check(ControllerReference(rows: referenceID) == nil && ControllerReference(rows: referenceID + [("PWM", "80"), ("PWM", "81")]) == nil, "no empty or ambiguous reference")
wheelA.controllerReference = initialReading
let savedWheel = try JSONDecoder().decode(KnownWheel.self, from: JSONEncoder().encode(wheelA))
check(savedWheel.controllerReference == initialReading && wheelB.controllerReference == nil, "reference belongs to one wheel")

let controlDevice = UUID()
let controlSession = UUID()
func controlID(_ device: UUID, _ session: UUID, _ version: String) -> WheelControlIdentity {
    WheelControlIdentity(device: device, connection: session, profile: .inMotionV1,
                         model: "V8", firmware: version, firmwareCode: nil)
}
let originalID = controlID(controlDevice, controlSession, "1.0")
let choice = WheelProposal(action: .volume(65), identity: originalID, stoppedSince: stop,
                           originalLevel: 60, packet: Data([65]), created: instant)
func acceptsChoice(_ id: WheelControlIdentity?, _ level: Int = 60, _ delta: Double = 1) -> Bool {
    choice.valid(identity: id, stoppedSince: stop, level: level, packet: Data([65]), at: instant.addingTimeInterval(delta))
}
check(acceptsChoice(originalID) && !acceptsChoice(nil), "only connected session can confirm")
check(!acceptsChoice(controlID(controlDevice, UUID(), "1.0")), "same wheel reconnected")
check(!acceptsChoice(controlID(UUID(), controlSession, "1.0")), "different wheel")
check(!acceptsChoice(controlID(controlDevice, controlSession, "1.1")), "changed firmware")
check(!acceptsChoice(originalID, 63) && !acceptsChoice(originalID, 60, 16), "new level or expired confirmation")
check(!choice.valid(identity: originalID, stoppedSince: instant, level: 60, packet: Data([65]), at: instant), "movement since tap")
check(!choice.valid(identity: originalID, stoppedSince: stop, level: 60, packet: Data([64]), at: instant), "different frame")

// Automatic reconnection is based on the saved Bluetooth identifiers, never names.
let garageA = UUID(), garageB = UUID(), unknownWheel = UUID()
let garageIDs = [garageA, garageB]
let nearbyIDs: Set<UUID> = [garageA, garageB, unknownWheel]
check(GarageReconnect.candidates(known: garageIDs + [garageA], available: nearbyIDs, pending: [], active: nil, paused: false) == garageIDs, "arm every saved wheel once")
check(GarageReconnect.candidates(known: garageIDs, available: [garageB], pending: [], active: nil, paused: false) == [garageB], "missing first wheel does not block second")
check(GarageReconnect.candidates(known: garageIDs, available: nearbyIDs, pending: [garageA], active: nil, paused: false) == [garageB], "preserve restored connection request")
check(GarageReconnect.candidates(known: garageIDs, available: nearbyIDs, pending: [], active: garageB, paused: false).isEmpty, "no automatic switching")
check(GarageReconnect.candidates(known: garageIDs, available: nearbyIDs, pending: [], active: nil, paused: true).isEmpty, "manual disconnect cancels waiting")
check(GarageReconnect.accept(garageB, known: garageIDs, pending: Set(garageIDs), active: nil, paused: false), "second known wheel connects first")
check(!GarageReconnect.accept(garageA, known: garageIDs, pending: Set(garageIDs), active: garageB, paused: false), "late callback cannot replace active wheel")
check(!GarageReconnect.accept(garageA, known: garageIDs, pending: Set(garageIDs), active: nil, paused: true), "manual picker wins")
check(!GarageReconnect.accept(unknownWheel, known: garageIDs, pending: nearbyIDs, active: nil, paused: false), "ignore unknown restored device")

var savedA = restoredGarage[0]
savedA.profileWarnings = ["rain": customWarnings]
savedA.lastProfile = "rain"
savedA.batteryHistory = [PackSnapshot(date: .now, internalResistance: 61, whPerKmAt20: 24, capacityWh: 2310)]
let savedWheels = try JSONDecoder().decode([KnownWheel].self, from: JSONEncoder().encode([savedA, wheelB]))
check(savedWheels[0].profileWarnings?["rain"] == customWarnings && savedWheels[0].lastProfile == "rain", "persist per-profile warnings")
check(savedWheels[0].batteryHistory?.first?.capacityWh == 2310 && savedWheels[1].batteryHistory == nil, "independent battery histories")
check(savedWheels[1].profileWarnings == nil && savedWheels[1].lastProfile == nil, "legacy wheel without profiles")

var observation = ControlCheck(request: choice, result: "test", confirmed: false)
check(observation.observed == nil && !observation.confirmed, "unknown outcome is not success")
observation.observed = true
check(!observation.confirmed && !observation.summary.contains(choice.identity.device.uuidString), "manual observation cannot confirm a packet or expose a device UUID")

var packCheck = Telemetry()
packCheck.bms = [0: [4, 4.01], 1: [3.8, 3.82]]
packCheck.cellDates = [0: instant, 1: instant.addingTimeInterval(30)]
packCheck.temperatureDates[0] = instant
packCheck.packTemperatures[0] = [22]
check(abs((packCheck.maximumCellGap ?? 0) - 20) < 0.001, "compare cells within each pack")
packCheck.expirePacks(at: instant.addingTimeInterval(61))
check(packCheck.bms[0] == nil && packCheck.bms[1] != nil && packCheck.packTemperatures.isEmpty, "expire stale BMS pages independently")
packCheck.expirePacks(at: instant.addingTimeInterval(91))
check(packCheck.maximumCellGap == nil && packCheck.cellVoltages.isEmpty, "unknown gap is not zero")

var checkSample = Telemetry()
checkSample.sampleReceived = true
checkSample.timestamp = instant
checkSample.voltage = 80
func evaluateReturn(_ sample: Telemetry, pending: Bool = false, offset: Double = 0.1,
                    subscribed: Bool = true) -> WheelProposal.ReadbackState {
    choice.readback(identity: originalID, stoppedSince: stop, sample: sample, subscribed: subscribed,
                    awaitingWrite: pending, sent: instant, now: instant.addingTimeInterval(offset))
}
check(evaluateReturn(checkSample, pending: true) == .waiting, "early value waits for GATT completion")
check(evaluateReturn(checkSample) == .eligible, "GATT completion allows value comparison only")
check(evaluateReturn(checkSample, offset: 1.1) == .waiting, "stale sample waits for fresh wheel data")
check(evaluateReturn(checkSample, offset: 3.1) == .expired, "no confirmation after timeout")
check(evaluateReturn(checkSample, subscribed: false) == .interrupted, "notification loss cancels validation")
checkSample.speed = 3
check(evaluateReturn(checkSample) == .interrupted, "movement invalidates pending result")
checkSample.speed = 0
checkSample.errorCode = "error"
check(evaluateReturn(checkSample) == .interrupted, "controller error invalidates pending result")

func captureHex(_ data: Data) -> String {
    data.map { String(format: "%02X", $0) }.joined(separator: " ")
}
let p6Log = BLERecording(profile: .inMotionV2, name: "P6", cells: 24, frames: [
    .init(t: 0, d: "<", hex: captureHex(statusPacket(response))),
    .init(t: 100, d: "<", hex: captureHex(configFrame)),
    .init(t: 101, d: ">", hex: captureHex(statusPacket(daytimeOffConfig)))
])
let recoveredSettings = try p6Log.inspect()
check(recoveredSettings.p6?.volume == 65 && recoveredSettings.p6?.daytime == true,
      "offline inspection retains received values and ignores outgoing settings")
check(recoveredSettings.legacy == nil && recoveredSettings.modern == nil, "P6 does not borrow other model settings")

let incompleteReference = ControllerReference(rows: [("Modèle", "P6"), ("Firmware", "Non reçu"), ("Protocole", "inMotionV2"), ("Volume", "65 %")])
if let incompleteReference {
    check(incompleteReference.compare(with: incompleteReference) == nil, "no inferred firmware match")
} else { fatalError("missing manual reference") }

let interruptedP6 = InMotionV2Protocol(model: "P6")
var interruptedSample = Telemetry()
let nextStatusBytes = statusPacket(response)
let brokenPrefix = Data([0xAA, 0xAA, 0x14, 1, 0x84, 0xAA])
check(!interruptedP6.feed(brokenPrefix, into: &interruptedSample, cells: 24), "split header is held")
check(interruptedP6.feed(Data(nextStatusBytes.dropFirst()), into: &interruptedSample, cells: 24), "recover split header after truncated frame")
check(interruptedP6.stats.rejected == 1, "truncation is counted once")
var damagedStream = Data()
for _ in 0..<120 { damagedStream.append(contentsOf: [0xAA, 0xAA, 0x14, 1, 0x84, 0]) }
damagedStream.append(nextStatusBytes)
check(interruptedP6.feed(damagedStream, into: &interruptedSample, cells: 24) && interruptedP6.stats.checksumErrors == 120,
      "recover a good packet after repeated corrupt packets")

for (label, active) in [("avant", false), ("apres", true)] {
    let source = URL(fileURLWithPath: "docs/synthetic/comparison/V8-\(label).json")
    let capture = try JSONDecoder().decode(BLERecording.self, from: Data(contentsOf: source))
    let reading = try capture.inspect()
    check(reading.telemetry.sampleReceived && reading.legacy?.model == "V8", "V8 offline identity " + label)
    check(reading.legacy?.headlight == active && reading.legacy?.leds == active &&
          reading.legacy?.volume == (active ? 65 : 60), "V8 offline switches and volume " + label)
}

do {
    for profile in BatteryProfile.catalog {
        check(BatteryProfile.find(profile.brand, profile.model)?.series == profile.series &&
              WheelCatalog.packs.contains(profile.series), "Battery catalog " + profile.model)
    }
    check(BatteryProfile.find(.inmotion, "INMOTION V8-1234")?.wh == 480, "V8 original")
    check(BatteryProfile.find(.inmotion, "V8S")?.wh == 728, "V8S capacity")
    check(BatteryProfile.find(.inmotion, "V12S")?.series == 20 &&
          BatteryProfile.find(.inmotion, "V12 HT")?.series == 24, "V12 variants")
    check(BatteryProfile.find(.inmotion, "P6-1234")?.series == 56 &&
          BatteryProfile.find(.inmotion, "P60") == nil, "P6 exact")
    check(BatteryProfile.find(.kingsong, "KS-F22P")?.series == 42 &&
          BatteryProfile.find(.kingsong, "KS-F22")?.series == 37, "KingSong variants")
    check(BatteryProfile.find(.leaperkim, "Veteran Sherman L")?.series == 36 &&
          BatteryProfile.find(.leaperkim, "Sherman S")?.series == 24, "Sherman variants")
    check(BatteryProfile.find(.kingsong, "KS-S18")?.wh == nil, "multi-capacity")
    check(BatteryProfile.find(.nosfet, "V8") == nil && BatteryProfile.find(.inmotion, "V8 Plus") == nil, "no ambiguous fallback")
    var stored = wheelA
    stored.model = "Ma roue"
    stored.cellsChosen = false
    stored.applyPack(BatteryProfile.find(.nosfet, "NF-Aero")!)
    check(stored.model == "Ma roue" && stored.capacityWh == 1110 && stored.cells == 30, "migrate legacy default")
    stored.cellsChosen = true
    stored.capacityChosen = true
    stored.capacityWh = 2400
    stored.applyPack(BatteryProfile.find(.nosfet, "Apex")!)
    check(stored.cells == 30 && stored.capacityWh == 2400, "explicit overrides")
    let restored = try JSONDecoder().decode(KnownWheel.self, from: JSONEncoder().encode(stored))
    check(restored.capacityChosen == true && restored.batteryModelID == "Apex", "pack persistence")
}
do {
    func predictedRate(_ amps: Double, seconds: Int, missing: Int = 0, estimated: Bool = false) -> Double {
        var route = RideEnergy()
        var sample = Telemetry()
        sample.speed = 36
        sample.voltage = 100
        sample.current = amps
        sample.currentEstimated = estimated
        for second in 0...seconds {
            sample.timestamp = Date(timeIntervalSinceReferenceDate: Double(second))
            route.update(sample, currentAvailable: second > missing, marginAvailable: false)
        }
        return route.routeRate(planned: 20)
    }
    check(predictedRate(14.4, seconds: 70) == 20, "short run retains plan")
    check(abs(predictedRate(14.4, seconds: 200) - 30) < 0.001, "blend measured route consumption")
    check(abs(predictedRate(14.4, seconds: 400) - 35) < 0.001, "retain terrain allowance")
    check(predictedRate(-7.2, seconds: 200) == 20, "downhill cannot extend forecast")
    check(predictedRate(14.4, seconds: 200, missing: 40) == 20, "poor coverage retains plan")
    check(predictedRate(14.4, seconds: 200, estimated: true) == 20, "estimated current retains plan")
    var energy = RideEnergy()
    var t = Telemetry()
    t.speed = 36
    t.voltage = 100
    t.current = 10
    for _ in 0...10 {
        energy.update(t, currentAvailable: true, marginAvailable: false)
        t.timestamp.addTimeInterval(1)
    }
    check(abs(energy.km - 0.1) < 0.00001 && abs(energy.average - 36) < 0.00001, "session distance")
    t.current = -5
    energy.update(t, currentAvailable: true, marginAvailable: false)
    let before = energy.recovered
    t.speed = 0
    t.timestamp.addTimeInterval(1)
    energy.update(t, currentAvailable: true, marginAvailable: false)
    check(abs(before - 500.0 / 3600) < 0.00001 && energy.recovered == before, "regen excludes charging")
    t.speed = 36
    t.timestamp.addTimeInterval(10)
    energy.update(t, currentAvailable: true, marginAvailable: false)
    check(energy.rolling == 11, "no integration across gaps")
    var warnings = RideAdvisories()
    let config = RideLimits(lowPercent: 20, lowSpeed: 15, sustainedAmps: 25, duration: 5)
    func feedAdvisory(_ second: Double, _ amps: Double?) -> [RideAdvisories.Event] {
        warnings.update(config, at: Date(timeIntervalSince1970: second), percent: 18, speed: 20, amps: amps)
    }
    for i in 0..<5 { check(feedAdvisory(Double(i), 30).isEmpty, "no premature alerts") }
    check(feedAdvisory(5, 30).count == 3 && feedAdvisory(6, 30).isEmpty, "three alerts without repeat")
    check(feedAdvisory(7, nil).isEmpty && feedAdvisory(20, 30).isEmpty, "missing samples restart duration")
}

do {
    var gauge = wheelA
    gauge.gaugeEmptyCV = 330
    gauge.gaugeFullCV = 420
    check(gauge.comparisonPercent(voltage: 75, series: 20) == 50, "comparison at midpoint")
    check(gauge.comparisonPercent(voltage: 75, series: 0) == nil, "no comparison without series")
}

do {
    let stamp = Date()
    var t = Telemetry()
    t.timestamp = stamp
    t.voltage = 80
    t.bms = [0: [4, 4]]
    t.cellDates = [0: stamp]
    let base = CellReading(t, now: stamp)!
    t.bms[0] = [3.99, 3.97]
    let next = CellReading(t, now: stamp)!
    let changes = next.relativeChange(pack: 0, from: base)!
    check(abs(changes[0] - 10) < 0.001 && abs(changes[1] + 10) < 0.001, "relative cell drift")
    t.speed = 3
    check(CellReading(t, now: stamp) == nil, "stationary BMS capture")
    t.speed = 0
    t.cellDates[0] = stamp.addingTimeInterval(-61)
    check(CellReading(t, now: stamp) == nil, "stale BMS capture")
    t.cellDates[0] = stamp
    t.bms[0] = [4, 4, 4]
    check(CellReading(t, now: stamp)?.relativeChange(pack: 0, from: base) == nil, "different pack sizes")
}

do {
    let old = Data(#"{"lowPercent":20,"lowSpeed":10,"duration":5,"sustainedAmps":0}"#.utf8)
    let migrated = try JSONDecoder().decode(RideLimits.self, from: old)
    check(migrated.extraBands == nil && migrated.voltageCeiling == nil && migrated.lowSpeed == 10, "older warning settings")
    var cfg = RideLimits()
    cfg.voltageFloor = 70
    cfg.voltageCeiling = 84
    cfg.extraBands = [.init(percent: 50, speed: 25), .init(percent: 20, speed: 15)]
    var state = RideAdvisories()
    func sampleAt(_ n: Int, _ voltage: Double?, _ speed: Double = 0) -> [RideAdvisories.Event] {
        state.update(cfg, at: Date(timeIntervalSince1970: Double(n)), percent: 18, speed: speed, amps: nil, voltage: voltage)
    }
    check(sampleAt(0, 69).isEmpty && sampleAt(1, nil).isEmpty && sampleAt(2, 69).isEmpty, "no alarm across missing voltage")
    check(sampleAt(3, 69).isEmpty && sampleAt(4, 69) == [.voltageLow] && sampleAt(5, 69).isEmpty, "low voltage once")
    check(sampleAt(6, 85).isEmpty && sampleAt(10, 85).isEmpty && sampleAt(11, 85).isEmpty, "voltage gap resets duration")
    check(sampleAt(12, 85) == [.voltageHigh], "upper threshold")
    for i in 13...17 { check(sampleAt(i, 78, 20).isEmpty, "speed tier wait") }
    check(sampleAt(18, 78, 20) == [.band(15)] && sampleAt(19, 78, 20).isEmpty, "lowest applicable tier once")
}
do {
    var packet = Telemetry()
    packet.voltage = 80
    packet.current = -2
    packet.pwm = 30
    packet.speed = 0
    let row = JournalRow.encode(packet, wheel: wheelA, profile: .inMotionV1, percent: 50, range: 20, series: 20)
    let columns = row.components(separatedBy: ",")
    check(columns.count == 17 && JournalRow.header.components(separatedBy: ",").count == 17, "CSV stable columns")
    check(columns[6].isEmpty && columns[14] == "1.0" && columns[5] == "-160.0", "CSV hides unmeasured PWM and shows charging")
    let missing = JournalRow.encode(packet, wheel: wheelA, profile: .gotway, percent: nil, range: nil, series: nil).components(separatedBy: ",")
    check([3,4,5,6,8,9,14,15,16].allSatisfy { missing[$0].isEmpty }, "CSV no fabricated missing measurements")
}

do {
    let time = Date(timeIntervalSince1970: 10)
    var link = LinkTransitions(start: time)
    check(!link.check(at: time.addingTimeInterval(4)), "no stale warning before any sample")
    let first = link.sample(at: time.addingTimeInterval(5), error: "0x04")
    check(first.map({ $0.0 }) == [.firstSample, .fault] && first.first?.1 == 5, "first sample and error")
    check(link.sample(at: time.addingTimeInterval(6), error: "0x04").isEmpty, "no duplicate error")
    check(!link.check(at: time.addingTimeInterval(9)), "three seconds boundary")
    check(link.check(at: time.addingTimeInterval(10)) && !link.check(at: time.addingTimeInterval(11)), "single interruption")
    let back = link.sample(at: time.addingTimeInterval(12), error: nil)
    check(back.map({ $0.0 }) == [.resumed, .cleared] && back.first?.1 == 6, "signal recovery and code cleared")
    check(!LinkEnd.manual.unexpected && !LinkEnd.switched.unexpected && LinkEnd.lost.unexpected, "intentional disconnects excluded")
}

do {
    var a = wheelA
    a.id = garageA
    a.automaticConnection = nil
    a.lastSeen = Date(timeIntervalSince1970: 1)
    var b = a
    b.id = garageB
    b.lastSeen = Date(timeIntervalSince1970: 2)
    check(GarageReconnect.enabled([a,b]) == [garageB,garageA], "existing garage reconnects newest first")
    b.automaticConnection = false
    let ids = GarageReconnect.enabled([a,b])
    check(ids == [garageA], "manual-only wheel excluded")
    check(!GarageReconnect.accept(garageB, known: ids, pending: [garageB], active: nil, paused: false), "late callback after opt-out")
    check(!GarageReconnect.needsScan(known: [], saved: true, pending: []), "all manual means no background discovery")
    check(GarageReconnect.needsScan(known: [], saved: false, pending: []), "initial discovery remains available")
    check(!GarageReconnect.needsScan(known: ids, saved: true, pending: [garageA]), "cached request needs no scan")
    check(GarageReconnect.needsScan(known: ids, saved: true, pending: []), "uncached allowed wheel still discoverable")
    let restored = try JSONDecoder().decode(KnownWheel.self, from: JSONEncoder().encode(b))
    check(restored.automaticConnection == false, "manual-only persists")
}

do {
    check(BatteryProfile.catalog.count == 152, "complete battery reference table")
    let begodeProfiles = BatteryProfile.catalog.filter { $0.brand == .gotway }
    check(begodeProfiles.count == 96, "Begode reference count")
    for item in begodeProfiles {
        for prefix in ["", "BEGODE-", "Gotway ", "GW_", "Extreme Bull "] {
            let name = prefix + item.model + "-A1B2"
            check(WheelCatalog.guess(name: name).brand == .gotway, "Begode BLE \(name)")
            check(BatteryProfile.find(.gotway, name)?.model == item.model, "Begode voltage identity \(name)")
        }
    }
    for family in ["Monster", "X-Way", "Mten 3", "Tesla", "Blitz Pro", "MCM5", "Hero", "RS", "EX20S"] {
        check(WheelCatalog.guess(name: family).brand == .gotway && BatteryProfile.find(.gotway, family) == nil, "family without variant \(family)")
    }
    check(BatteryProfile.find(.gotway, "EXN C30")?.model == "EX.N C30", "EXN alias")
    check(BatteryProfile.find(.gotway, "Nikola+")?.model == "Nikola Plus", "Nikola alias")
    check(BatteryProfile.find(.gotway, "X-Way 100V") == nil, "unknown voltage")
    check(BatteryProfile.find(.gotway, "X-Way") == nil && BatteryProfile.find(.gotway, "Monster") == nil, "ambiguous voltage series")
    check(BatteryProfile.find(.gotway, "Begode X-Way 168V")?.series == 40, "X-Way 168")
    check(BatteryProfile.find(.gotway, "GW X-Way 134 V")?.series == 32, "X-Way 134")
    check(BatteryProfile.find(.gotway, "Extreme Bull Commander Mini")?.series == 32, "Commander Mini")
    check(BatteryProfile.find(.gotway, "Mten Mini")?.matchesSearch("10S") == true, "filter by series")
    for series in [10, 16, 20, 24, 32, 36, 40, 50, 60] {
        var sample = Telemetry()
        let ok = GotwayProtocol().feed(Data(gw), into: &sample, cells: series)
        check(ok && abs(sample.voltage - 60 * Double(series) / 16) < 0.0001, "Gotway scale \(series)")
    }
    var w = wheelA
    w.lastBattery = 55
    w.lastBatteryAt = nil
    check(w.savedPercent == nil, "no unverified historic battery")
    w.lastBatteryAt = Date(timeIntervalSince1970: 12)
    w.packChangedAt = Date(timeIntervalSince1970: 10)
    check(w.savedPercent == 55, "valid last battery")
    w.packChangedAt = Date(timeIntervalSince1970: 14)
    check(w.savedPercent == nil, "discard stale battery after pack change")
    check(DashboardLayout.parse("0,0,1,-1,18,19,20,no") == [0,1,18,19], "dashboard bounds and duplicate IDs")
    check(DashboardLayout.parse("") == DashboardLayout.standard, "recover empty layout")
    w.dashboardFields = "19,8,2"
    let restored = try JSONDecoder().decode(KnownWheel.self, from: JSONEncoder().encode(w))
    check(restored.dashboardFields == "19,8,2", "dashboard persisted per wheel")
}

do {
    var primary = wheelA
    primary.workshopSeries = 20
    var other = wheelA
    other.workshopSeries = nil
    other.cells = 56
    check(primary.effectiveSeries == 20 && other.effectiveSeries == 56, "workshop series is wheel-specific")
    other.brand = .gotway
    other.cellsChosen = true
    check(!other.seriesKnown, "no unconfirmed Gotway scale")
    other.cells = 10
    check(other.seriesKnown, "confirmed 42 V profile")
}

let photosIndex = WheelPhotoIndex(data: try Data(contentsOf: URL(fileURLWithPath: "Gyra/WheelPhotos.json")))
precondition(photosIndex.entries.count == 163)
precondition(photosIndex.match(.inmotion, "INMOTION-V8")?.model == "V8")
precondition(photosIndex.match(.inmotion, "V8F")?.model == "V8F")
precondition(photosIndex.match(.inmotion, "P6")?.model == "P6")
precondition(photosIndex.match(.inmotion, "V10FT") == nil)
precondition(photosIndex.match(.gotway, "V8") == nil)
precondition(photosIndex.match(.gotway, "X-Way (168 V)")?.model == "X-Way")
precondition(photosIndex.match(.kingsong, "KS-16X")?.model == "16X")
precondition(photosIndex.match(.leaperkim, "Veteran Sherman S")?.model == "Sherman S")
precondition(photosIndex.match(.nosfet, "Aero")?.model == "Aero")
precondition(BatteryProfile.catalog.filter { photosIndex.match($0.brand, $0.model) != nil }.count == 130)
print("PASS wheel image catalog")

// Xeno: two parallel 30S packs, each delivered as two pages of 15 cells.
do {
    let decoder = VeteranProtocol(brand: .nosfet)
    var sample = Telemetry()
    func receive(_ number: Int, _ mv: Int, firmware: Int = 504000) {
        var frame = [UInt8](repeating: 0, count: 87)
        frame.replaceSubrange(0..<4, with: [0xDC,0x5A,0x5C,83])
        frame[4] = 42; frame[5] = 128
        frame[28] = UInt8(truncatingIfNeeded: firmware >> 8)
        frame[29] = UInt8(truncatingIfNeeded: firmware)
        frame[30] = UInt8(truncatingIfNeeded: firmware >> 16)
        frame[46] = UInt8(number)
        for i in 0..<15 {
            frame[53 + 2*i] = UInt8(mv >> 8)
            frame[54 + 2*i] = UInt8(truncatingIfNeeded: mv)
        }
        seal(&frame)
        check(decoder.feed(Data(frame), into: &sample, cells: 30), "Xeno page")
    }
    receive(2,3663)
    check(sample.packReception[0]?.issue == .missingPage && sample.bms.isEmpty, "Xeno orphan page")
    receive(1,3592); receive(5,3658)
    check(sample.packReception[0]?.received == 15 && sample.packReception[1]?.expected == 30, "Xeno independent progress")
    var expired = sample
    expired.expirePacks(at: Date().addingTimeInterval(11))
    check(expired.packReception[1]?.issue == .timeout && expired.maximumCellGap == nil, "partial pack timeout")
    receive(2,3663); receive(6,3667)
    check(sample.packReception.isEmpty, "Xeno progress clears")
    let original = sample
    check(original.cellPacks == 2 && original.cellVoltages.count == 60, "two Xeno packs")
    check(abs((original.nosfetPackDifference ?? 0) - 1.05) < 0.00001, "compare two 30S voltage sums")
    var asynchronous = original
    asynchronous.cellDates[1] = original.cellDates[0]!.addingTimeInterval(11)
    check(asynchronous.nosfetPackDifference == nil, "no comparison of unrelated readings")
    receive(1,3642)
    check(sample.bms == original.bms && sample.cellDates == original.cellDates, "hold both complete packs during refresh")
    check(abs((sample.maximumCellGap ?? 0) - 71) < 0.001, "do not replace 71 mV with pack B gap")
    receive(2,3672)
    check(abs((sample.maximumCellGap ?? 0) - 30) < 0.001, "publish complete 30 mV refresh")
    let fresh = sample
    receive(2,3700); receive(3,3800); receive(5,3700); receive(6,0)
    check(sample.bms == fresh.bms && sample.cellDates == fresh.cellDates, "ignore duplicate, extra and invalid pages")
    check(sample.packReception[1]?.issue == .invalidCell(16), "Xeno rejected cell number")
    sample.expirePacks(at: Date().addingTimeInterval(61))
    check(sample.packReception.isEmpty && sample.bms.isEmpty && sample.cellVoltages.isEmpty, "Xeno old measurements expire")
    receive(1,3650); receive(2,3650, firmware: 504001)
    check(sample.bms.isEmpty, "no cross-firmware assembly")
    check(sample.packReception[0]?.issue == .missingPage, "new firmware needs first page")
    receive(1,3650, firmware: 501001); receive(3,3650, firmware: 501001)
    check(sample.packReception[0]?.issue == .missingPage && sample.bms.isEmpty, "Apex missing second page")
    receive(1,3650, firmware: 501001); receive(2,3650, firmware: 501001)
    check(sample.packReception[0]?.received == 30 && sample.packReception[0]?.expected == 36, "Apex progress")
    receive(3,3650, firmware: 501001)
    check(sample.bms[0]?.count == 36 && sample.packReception.isEmpty, "Apex complete")
    print("PASS Xeno BMS atomic publication")
}

do {
    let short = VeteranWriteOptions(direct: 20, acknowledged: 0)
    let dual = VeteranWriteOptions(direct: 20, acknowledged: 512)
    let partial = VeteranWriteOptions(direct: 20, acknowledged: 23)
    let ackOnly = VeteranWriteOptions(direct: 0, acknowledged: 28)
    var bytes = [UInt8](repeating: 0, count: 87)
    bytes[46] = 8; bytes[55] = 30; bytes[63] = 30
    let settings = VeteranSettings(Bytes(bytes), firmware: 504005, brand: .nosfet)!
    let units = settings.packet(.display(1))!
    let beeps = settings.packet(.beeper(35))!
    check(units.count == 23 && beeps.count == 28, "Xeno command sizes")
    check(short.route(bytes: units.count) == nil && short.route(bytes: beeps.count) == nil, "no split on 20 bytes")
    check(dual.route(bytes: 13) == .direct && dual.route(bytes: 20) == .direct, "Xeno short writes unchanged")
    check(dual.route(bytes: units.count) == .acknowledged && dual.route(bytes: beeps.count) == .acknowledged, "long acknowledged writes")
    check(partial.route(bytes: 23) == .acknowledged && partial.route(bytes: 28) == nil, "per command limits")
    check(ackOnly.route(bytes: 28) == .acknowledged && ackOnly.route(bytes: 0) == nil, "response only")
    check(!settings.matches(.beeper(35)) && settings.packet(.beeper(40)) == nil, "Xeno needs readback and small steps")
    print("PASS NOSFET Xeno 504005 BLE write selection")
}

do {
    let identity = WheelControlIdentity(device: UUID(), connection: UUID(), profile: .nosfet, model: "Xeno", firmware: "504.0.5", firmwareCode: 504005)
    var ride = Telemetry()
    ride.sampleReceived = true; ride.timestamp = instant; ride.speed = 22; ride.voltage = 120
    let lamp = WheelManualAction.veteran(504005, .lamp(false))
    let packet = Data([13])
    let request = WheelProposal(action: lamp, identity: identity, stoppedSince: nil, originalLevel: nil, packet: packet, created: instant)
    check(lamp.permitted(ride, since: nil, at: instant) && lamp.switchesOff, "Xeno rolling headlight off")
    check(WheelManualAction.veteran(504005, .lamp(true)).permitted(ride, since: nil, at: instant), "rolling headlight on")
    check(request.valid(identity: identity, stoppedSince: stop, level: nil, packet: packet, at: instant), "headlight survives stop")
    check(!request.valid(identity: originalID, stoppedSince: nil, level: nil, packet: packet, at: instant), "no wheel change")
    check(request.readback(identity: identity, stoppedSince: nil, sample: ride, subscribed: true, awaitingWrite: false, sent: instant, now: instant) == .eligible, "rolling readback")
    for item: WheelManualAction in [.volume(50), .daytime(true), .legacyLEDs(false), .veteran(504005,.beeper(35)), .veteran(504005,.brightness(60)), .veteran(504005,.display(1)), .ksHeadlight(.automatic,0), .ksVoice(true,.on)] {
        check(!item.permitted(ride, since: nil, at: instant), "only direct headlight in motion")
    }
    check(!lamp.permitted(ride, since: nil, at: instant.addingTimeInterval(2)), "stale headlight")
    ride.errorCode = "error"
    check(!lamp.permitted(ride, since: nil, at: instant), "faulted headlight")
    print("PASS rolling headlight and stationary-only settings")
}

do {
    let id = UUID()
    for (code, name) in [(501001,"Apex"), (502002,"Aero"), (503003,"Aeon"), (504005,"Xeno")] {
        var t = Telemetry()
        t.controllerModel = name; t.firmwareCode = code
        t.tiltReceived = instant; t.pedalTiltDegrees = -1.25
        t.voltage = 120; t.sampleReceived = true; t.timestamp = instant
        let prior = VeteranStoppedTilt(hundredths: -125, at: instant.addingTimeInterval(-1), prior: nil)
        t.veteranStoppedTilt = prior
        check(VeteranAngleReading(t, device: id, now: instant)?.canRecord == false, "single reading is not a reference")
        t.veteranStoppedTilt = VeteranStoppedTilt(hundredths: -125, at: instant, prior: prior)
        let first = VeteranAngleReading(t, device: id, now: instant)!
        check(first.model == name && first.angle == -1.25 && first.canRecord, "NOSFET angle reference")
        check(VeteranAngleReading(t, device: UUID(), now: instant)?.storageKey != first.storageKey, "distinct devices")
        t.firmwareCode = code + 1
        check(VeteranAngleReading(t, device: id, now: instant)?.storageKey != first.storageKey, "distinct firmware")
        t.speed = 8
        check(VeteranAngleReading(t, device: id, now: instant)?.canRecord == false, "no moving reference")
        check(VeteranAngleReading(t, device: id, now: instant.addingTimeInterval(16))?.angle == nil, "expire stale angle")
        let lamp = WheelManualAction.veteran(code,.lamp(true))
        check(lamp.permitted(t, since: nil, at: instant), "rolling headlights on all NOSFET families")
        t.controllerModel = "unknown"
        check(VeteranAngleReading(t, device: id, now: instant) == nil, "reject identity mismatch")
    }
    for code in [3001,4001,5001,6007,7002,8001,9001,10001] {
        var t = Telemetry()
        t.firmwareCode = code
        t.controllerModel = VeteranProtocol.identity(code)?.model
        let reading = VeteranAngleReading(t, device: id, now: instant)
        check(reading?.isNosfet == false && reading?.storageKey.hasPrefix("gyra.leaperkim.") == true, "LeaperKim reference")
    }
    print("PASS NOSFET and LeaperKim references")
}

do {
    func page(_ code: Int, _ level: UInt8) -> VeteranSettings {
        var bytes = [UInt8](repeating: 128, count: 87)
        bytes[46] = 8; bytes[50] = level
        return VeteranSettings(Bytes(bytes), firmware: code, brand: code > 500000 ? .nosfet : .leaperkim)!
    }
    let change = VeteranChange.hardness(from: 50, to: 55)
    for code in [5001,6007,7002] {
        let s = page(code, 50)
        check(s.packet(change) == Data([76,100,65,112,15,1,2,128,128,128,55,194,230,120,201]), "LeaperKim hardness frame")
        check(!s.matches(change) && page(code, 55).matches(change), "hardness readback")
        check(page(code, 49).packet(change) == nil && page(code, 128).packet(change) == nil, "changed or missing baseline")
        check(s.packet(.hardness(from: 50, to: 56)) == nil, "hardness step limit")
        check(page(code, 100).packet(.hardness(from: 100, to: 101)) == nil, "hardness range")
    }
    for code in [3001,4001,5000,5101,6101,7101,8001,9001,10001,504005] {
        check(page(code, 50).packet(change) == nil, "unsupported hardware")
    }
}

do {
    var frame = [UInt8](repeating: 128, count: 74)
    frame[46] = 8; frame[52] = 45; frame[64] = 62; frame[65] = 145; frame[69] = 90
    let s = VeteranSettings(Bytes(frame), firmware: 5001, brand: .leaperkim)!
    check(s.stopSpeedKmh == 45 && s.brakeAlarmPercent == 90 && s.chargeLimitV == 151.2, "LK limits")
    let other = VeteranSettings(Bytes(frame), firmware: 504005, brand: .nosfet)!
    check(other.stopSpeedKmh == nil && other.brakeAlarmPercent == nil && other.chargeLimitV == nil, "brand isolation")
    frame[65] = 128
    frame.removeLast()
    let short = VeteranSettings(Bytes(frame), firmware: 5001, brand: .leaperkim)!
    check(short.chargeLimitV == nil && short.brakeAlarmPercent == nil, "unknown base and CRC boundary")
}

do {
    let bg = GotwayProtocol()
    var sample = Telemetry()
    var page = gw
    page[18] = 4; page[19] = 24; page[17] = 9
    page[11] = 32; page[13] = 7; page[15] = 1
    for alarm in 0...3 {
        for unit: UInt8 in [0,1] {
            var status = page
            status[6] = UInt8(alarm << 2)
            status[7] = unit
            let settings = BegodeSettings(Bytes(status))
            check(settings?.displayMiles == (unit == 1), "Begode display unit")
            check(settings?.alarmProfile == (alarm == 3 ? nil : alarm), "Begode alarm bits")
        }
    }
    for (bits, expected) in [(0, PedalMode.soft), (1, .medium), (2, .hard)] {
        page[6] = UInt8(bits << 5) | 1
        _ = bg.feed(Data(page), into: &sample, cells: 24)
        check(sample.pedals == expected && sample.begodeSettings?.tiltLevel == 2, "Begode modern mode")
    }
    check(sample.begodeSettings?.ambientMode == 7 && sample.begodeSettings?.tiltbackSpeed == 32 && sample.lightOn == true, "Begode lighting and speed")
    let lamp = sample.begodeSettings!
    check(lamp.lampPacket(device: 9, on: false, now: .now) == Data([0x45]), "Begode off")
    check(lamp.lampPacket(device: 9, on: true, now: .now) == nil, "Begode no redundant write")
    check(lamp.lampPacket(device: 9, on: false, now: lamp.received.addingTimeInterval(4)) == nil, "Begode stale state")
    page[15] = 0
    for device in [0, 8, 205, 9] {
        page[17] = UInt8(device)
        _ = bg.feed(Data(page), into: &sample, cells: 24)
        let packet = sample.begodeSettings?.lampPacket(device: device, on: true, now: .now)
        check(packet == (device == 9 ? Data([0x51]) : nil), "Begode supported lamp types")
    }
    page[17] = 8; page[13] = 10; page[6] = 97; page[7] = 128
    _ = bg.feed(Data(page), into: &sample, cells: 24)
    check(sample.lightOn == nil && sample.pedals == nil && sample.begodeSettings?.tiltLevel == nil && sample.begodeSettings?.ambientMode == nil, "Begode unknown values")
    page[19] = 0; page[6] = 0
    _ = bg.feed(Data(page), into: &sample, cells: 24)
    check(sample.begodeSettings == nil && sample.pedals == .hard, "legacy settings isolated")
}

do {
    var sample = Telemetry()
    let decoder = GotwayProtocol()
    for (index, kind) in [2,3,5,6].enumerated() {
        var row = gw
        row[18] = UInt8(kind)
        for k in 0..<8 { row[2+2*k] = 15; row[3+2*k] = 160 }
        check(BLEProfile.serial(row, name: "?") == .gotway, "Begode BMS profile")
        _ = decoder.feed(Data(row), into: &sample, cells: 16)
        check(sample.bms[index] == nil, "partial pack hidden")
        row[19] = 1
        _ = decoder.feed(Data(row), into: &sample, cells: 16)
        let stamp = sample.cellDates[index]
        check(sample.bms[index]?.count == 16 && stamp != nil, "complete pack")
        row[3] = 150
        _ = decoder.feed(Data(row), into: &sample, cells: 16)
        check(sample.bms[index]?[8] == 4 && sample.cellDates[index] == stamp, "ignore duplicate tail")
        row[19] = 0
        _ = decoder.feed(Data(row), into: &sample, cells: 16)
        check(sample.bms[index]?[0] == 4 && sample.cellDates[index] == stamp, "keep prior snapshot")
    }
    check(sample.cellPacks == 4 && sample.cellVoltages.count == 64, "four Begode packs")
}

do {
    let decoder = VeteranProtocol()
    var sample = Telemetry()
    var frame = [UInt8](repeating: 0, count: 87)
    frame.replaceSubrange(0..<4, with: [0xDC,0x5A,0x5C,83])
    frame[4] = 50; frame[28] = 19; frame[29] = 137 // Lynx 5001
    func receiveSensorPage(_ page: UInt8) {
        frame[46] = page
        seal(&frame)
        _ = decoder.feed(Data(frame), into: &sample, cells: 36)
    }
    frame[31] = 165; frame[32] = 255; frame[33] = 131
    frame[37] = 111
    receiveSensorPage(0)
    check(sample.leaperKimBatteryHot == false && sample.leaperKimRideLevel == 65, "LK normal status and ride level")
    check(sample.leaperKimPose == -1.25 && sample.pedalTiltDegrees == 0, "LK pose separate from pedal angle")
    for code: UInt8 in [100,101,110] {
        frame[37] = code
        receiveSensorPage(4)
        check(sample.leaperKimBatteryHot == true, "LK elevated battery temperature status")
    }
    frame[31] = 255; frame[32] = 128; frame[33] = 0; frame[37] = 0
    receiveSensorPage(0)
    check(sample.leaperKimBatteryHot == nil && sample.leaperKimPose == nil && sample.leaperKimRideLevel == nil, "LK invalid fields clear previous values")
    frame[69] = 255; frame[70] = 156; frame[72] = 125
    receiveSensorPage(0)
    check(sample.packCurrentMagnitude == [0: 1.0, 1: 1.25], "independent LK pack currents")
    frame[47] = 255; frame[48] = 156
    frame[49] = 9; frame[50] = 196
    receiveSensorPage(7)
    check(sample.packTemperatures[1]?.first == -1 && sample.packTemperatures[1]?.max() == 25, "signed LK temperatures")
    check(sample.packTemperatures[0] == nil && sample.bms.isEmpty, "no invented cells")
    var expired = sample
    expired.expirePacks(at: Date().addingTimeInterval(6))
    check(expired.packCurrentMagnitude.isEmpty && expired.packTemperatures[1] != nil, "independent sensor expiry")
    frame[47] = 127; frame[48] = 255
    receiveSensorPage(7)
    check(sample.packTemperatures[1] == nil, "invalid temperatures rejected")
    frame[47] = 0; frame[48] = 100
    receiveSensorPage(3)
    frame[29] = 138
    receiveSensorPage(8)
    check(sample.packTemperatures.isEmpty && sample.packCurrentMagnitude.isEmpty, "firmware clears pack sensors")
}

do {
    typealias Frame = BLERecording.Frame
    func angleFrame(_ time: Int, _ angle: Int, code: Int = 504005, moving: Bool = false) -> Frame {
        var b = [UInt8](repeating: 0, count: 87)
        b.replaceSubrange(0..<4, with: [0xDC,0x5A,0x5C,83])
        b[4] = 45; b[7] = moving ? 5 : 0
        b[28] = UInt8(truncatingIfNeeded: code >> 8)
        b[29] = UInt8(truncatingIfNeeded: code)
        b[30] = UInt8(truncatingIfNeeded: code >> 16)
        b[67] = UInt8(truncatingIfNeeded: angle >> 8)
        b[68] = UInt8(truncatingIfNeeded: angle)
        seal(&b)
        return Frame(t: time, d: "<", hex: b.map { String(format: "%02X", $0) }.joined(separator: " "))
    }
    func evidence(_ rows: [Frame]) throws -> BLERecording.TiltEvidence? {
        try BLERecording(profile: .nosfet, name: "test", cells: 30, frames: rows).inspect().tiltEvidence
    }
    let before = angleFrame(0, 0)
    let command = Frame(t: 80, d: ">", hex: "4c 6b 41 70 10 01 80 80 80 80 80 fb d4 88 02 98")
    let first = angleFrame(200, -50)
    let second = angleFrame(300, -50)
    let match = try evidence([before, command, first, second])
    check(match?.targetTenths == -5 && match?.delayMS == 220 && match?.firmware == 504005, "offline tilt correspondence")
    for code in [4001, 5001, 6006, 6007, 7001, 7002, 8001, 9001, 10001, 501001, 502001, 503001, 504005] {
        let modern = [6007,7002,8001,9001,10001].contains(code)
        var newBytes: [UInt8] = [76,100,65,112,16,1,0,128,128,128,128,251,0,0,0,0]
        seal(&newBytes)
        let modernHex = newBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        let profile: BLEProfile = code > 500000 ? .nosfet : .veteran
        func trace(_ value: String) throws -> BLERecording.Reading {
            let tx = Frame(t: 80, d: ">", hex: value)
            let frames = [angleFrame(0, 0, code: code), tx, angleFrame(200, -50, code: code), angleFrame(300, -50, code: code)]
            return try BLERecording(profile: profile, name: "test", cells: 30, frames: frames).inspect()
        }
        let accepted = try trace(modern ? modernHex : command.hex)
        check(accepted.tiltEvidence?.firmware == code, "tilt trace firmware selection")
        let wrong = try trace(modern ? command.hex : modernHex)
        check(wrong.tiltEvidence == nil, "reject different tilt channel")
        let pair = try trace(command.hex + " " + modernHex)
        check((pair.tiltEvidence != nil) == (profile == .veteran && code != 4001), "combined LeaperKim frames")
    }
    let broken = Frame(t: 80, d: ">", hex: String(command.hex.dropLast()) + "9")
    for rows in [[before, first, second], [before, broken, first, second], [before, command, first],
                 [before, command, command, first, second], [before, command, first, angleFrame(300, -50, code: 504006)],
                 [before, command, first, angleFrame(300, -50, moving: true)],
                 [before, command, first, second, angleFrame(500, 0)],
                 [before, command, first, angleFrame(15000, -50)]] {
        let rejected = try evidence(rows)
        check(rejected == nil, "inconclusive recording")
    }
}

do {
    typealias Event = BLERecording.Frame
    func event(_ time: Int, _ data: Data, tx: Bool = false) -> Event {
        Event(t: time, d: tx ? ">" : "<", hex: data.map { String(format: "%02X", $0) }.joined(separator: " "))
    }
    func inspect(_ profile: BLEProfile, _ frames: [Event], name: String = "test") throws -> [BLERecording.SettingObservation] {
        try BLERecording(profile: profile, name: name, cells: 24, frames: frames).inspect().observations
    }
    var off = response
    off[79] = 0; off[77] = 0
    var on = off
    on[77] = 2
    let change = event(100, Data([170,170,20,4,96,80,1,1,32]), tx: true)
    let start = event(0, statusPacket(off))
    let matched = try inspect(.inMotionV2, [start, change, event(250, statusPacket(on))], name: "P6-1234")
    check(matched.first?.delayMS == 150, "P6 recorded lamp readback")
    for end in [event(250, statusPacket(off)), event(14000, statusPacket(on))] {
        let missing = try inspect(.inMotionV2, [start, change, end], name: "P6-1234")
        check(missing.count == 1 && missing[0].delayMS == nil, "P6 missing or overdue readback")
    }
    var legacyOff = slowBody
    legacyOff[96] = 0
    let sum = legacyOff.dropLast().reduce(UInt8(0), &+)
    legacyOff[legacyOff.count - 1] = sum
    var payload: [UInt8] = [170,170]
    for b in legacyOff {
        if [170,85,165].contains(b) { payload.append(165) }
        payload.append(b)
    }
    payload += [85,85]
    let legacyEvents = [event(0, Data(wire)), event(50, Data(slowWire)),
        event(70, Data(lampOff.prefix(19)), tx: true), event(75, Data(wire)), event(80, Data(lampOff.suffix(2)), tx: true), event(125, Data(payload))]
    let legacy = try inspect(.inMotionV1, legacyEvents, name: "V10F")
    check(legacy.first?.delayMS == 45, "legacy fragmented lamp write")
    var bg = gw
    bg[18] = 4; bg[19] = 24; bg[17] = 9
    let first = event(0, Data(bg))
    bg[15] = 1
    let lights = try inspect(.gotway, [first, event(60, Data([81]), tx: true), event(111, Data(bg))])
    check(lights.first?.delayMS == 51, "Begode recorded lamp")
    var state = ksFrame(0xB9)
    state[10] = 18
    var ksEvents = [event(0, ksMotion), event(50, ksMotion), event(100, ksFrame(0xBB, Array("KS-S22-234".utf8))),
                    event(130, state), event(150, ksFrame(0x73, [18,1]), tx: true)]
    state[11] = 1
    ksEvents.append(event(240, state))
    let ks = try inspect(.kingsong, ksEvents)
    check(ks.first?.delayMS == 90, "KingSong voice preserves lamp in capture")
    for profile in [BLEProfile.vesc, .ninebotLegacy] {
        let readOnly = try inspect(profile, [change])
        check(readOnly.isEmpty, "no inferred third-party control on read-only profile")
    }
}

do {
    for (code, series) in [(501001,36),(502001,30),(503001,36),(504005,30)] {
        let decoder = VeteranProtocol(brand: .nosfet)
        var sample = Telemetry()
        var bytes = [UInt8](repeating: 0, count: 87)
        bytes.replaceSubrange(0..<4, with: [220,90,92,83])
        bytes[4] = 45
        bytes[28] = UInt8(truncatingIfNeeded: code >> 8)
        bytes[29] = UInt8(truncatingIfNeeded: code)
        bytes[30] = UInt8(truncatingIfNeeded: code >> 16)
        func receive(_ page: UInt8) {
            bytes[46] = page
            seal(&bytes)
            _ = decoder.feed(Data(bytes), into: &sample, cells: series)
        }
        bytes[69] = 255; bytes[70] = 156; bytes[72] = 150
        receive(4)
        check(sample.nosfetSeries == series && sample.packCurrentMagnitude == [0:1,1:1.5], "NOSFET independent currents")
        check(sample.current == 0 && sample.nosfetPackDifference == nil, "no inferred traction current or pack voltage")
        bytes[48] = 235
        receive(3)
        bytes[48] = 222
        receive(7)
        check(sample.nosfetRawProbes[0]?.first == 235 && sample.nosfetRawProbes[1]?.first == 222, "separate probe readings")
        check(sample.packTemperatures.isEmpty, "no unverified thermal units in alerts")
        bytes[47] = 128; bytes[48] = 0
        receive(7)
        check(sample.nosfetRawProbes[1] == nil && sample.nosfetRawProbes[0]?.count == 6, "invalid probe isolation")
        sample.expirePacks(at: Date().addingTimeInterval(61))
        check(sample.nosfetRawProbes.isEmpty && sample.packCurrentMagnitude.isEmpty, "expire NOSFET sensors")
    }
}

do {
    func recordedPack(_ delay: Int) throws -> Telemetry {
        var b = [UInt8](repeating: 0, count: 87)
        b.replaceSubrange(0..<4, with: [220,90,92,83])
        let code = 504005
        b[4] = 45; b[28] = UInt8(truncatingIfNeeded: code >> 8)
        b[29] = UInt8(truncatingIfNeeded: code); b[30] = UInt8(truncatingIfNeeded: code >> 16)
        for k in 0..<15 { b[53 + k*2] = 14; b[54 + k*2] = 16 }
        var frames: [BLERecording.Frame] = []
        for i in 1...2 {
            b[46] = UInt8(i)
            seal(&b)
            frames.append(.init(t: i == 1 ? 0 : delay, d: "<", hex: b.map { String(format: "%02X", $0) }.joined(separator: " ")))
        }
        return try BLERecording(profile: .nosfet, name: "test", cells: 30, frames: frames).replay().0
    }
    let complete = try recordedPack(9900)
    let late = try recordedPack(11000)
    check(complete.bms[0]?.count == 30 && late.bms.isEmpty && late.packReception[0]?.issue == .timeout, "NOSFET recorded pack timing")
}

do {
    for code in [4001,5000,5001,6007,7002,8001] {
        var f = [UInt8](repeating: 128, count: 87)
        f[46] = 8; f[59] = 251; f[60] = 1
        let page = VeteranSettings(Bytes(f), firmware: code, brand: .leaperkim)
        let supported = [5001,6007,7002].contains(code)
        check(page != nil && page?.nosfetLowSpeed == nil, "LK flags distinct from NOSFET")
        check(page?.veteranLowBattery == (supported ? true : nil) &&
              page?.voltageCorrectionPercent == (supported ? -0.5 : nil), "LK catalogue and revision")
    }
    for code in [501001,502001,503001,504005] {
        var f = [UInt8](repeating: 128, count: 87)
        f[46] = 8
        func snapshot() -> VeteranSettings {
            VeteranSettings(Bytes(f), firmware: code, brand: .nosfet)!
        }
        let empty = snapshot()
        check(empty.nosfetLowSpeed == nil && empty.voltageCorrectionPercent == nil && empty.chargeLimitV == nil, "NOSFET unavailable settings")
        f[59] = 251; f[60] = 1
        f[64] = [501001,503001].contains(code) ? 62 : 60
        f[65] = [501001,503001].contains(code) ? 145 : 120
        let full = snapshot()
        check(full.chargeLimitV == ([501001,503001].contains(code) ? 151.2 : 126.0), "model-specific NOSFET charge base")
        check(full.voltageCorrectionPercent == -0.5 && full.nosfetLowSpeed == true, "signed voltage correction and low-speed flag")
        f[64] += 1; f[60] = 2; f[59] = 16
        let invalid = snapshot()
        check(invalid.chargeLimitV == nil && invalid.voltageCorrectionPercent == nil && invalid.nosfetLowSpeed == nil, "invalid values suppressed")
        f[64] = 0; f[65] = 128
        check(snapshot().chargeLimitV == nil, "no inferred base voltage")
    }
}

do {
    let decoder = VeteranProtocol(brand: .nosfet)
    var sample = Telemetry()
    var bytes = [UInt8](repeating: 0, count: 87)
    bytes.replaceSubrange(0..<4, with: [220,90,92,83])
    let code = 504005
    bytes[4] = 45; bytes[28] = UInt8(truncatingIfNeeded: code >> 8)
    bytes[29] = UInt8(truncatingIfNeeded: code)
    bytes[30] = UInt8(truncatingIfNeeded: code >> 16)
    func measure(_ second: Int, tilt: Int = 0, moving: Bool = false) {
        decoder.recordedPackTime = instant.addingTimeInterval(Double(second))
        bytes[7] = moving ? 5 : 0
        bytes[67] = UInt8(truncatingIfNeeded: tilt >> 8)
        bytes[68] = UInt8(truncatingIfNeeded: tilt)
        seal(&bytes)
        _ = decoder.feed(Data(bytes), into: &sample, cells: 30)
    }
    measure(0); measure(0)
    check(sample.veteranStoppedTilt?.previous == nil, "duplicate tilt timestamp")
    measure(1)
    check(sample.veteranStoppedTilt?.previous == instant, "stable tilt pair")
    measure(2, moving: true); measure(3)
    check(sample.veteranStoppedTilt?.previous == nil, "motion resets reference")
    measure(4, tilt: -50)
    check(sample.veteranStoppedTilt?.previous == nil, "changed angle needs fresh pair")
    measure(21, tilt: -50)
    check(sample.veteranStoppedTilt?.previous == nil, "stale tilt pair")
    measure(22, tilt: 801)
    check(sample.veteranStoppedTilt == nil && sample.pedalTiltDegrees == nil, "out of range tilt clears pair")
}

do {
    var sample = Telemetry()
    let short = VeteranWriteOptions(direct: 20, acknowledged: 0)
    let extended = VeteranWriteOptions(direct: 20, acknowledged: 28)
    var page = [UInt8](repeating: 0, count: 87)
    page[46] = 8; page[55] = 30; page[63] = 30
    sample.controllerModel = "Xeno"; sample.firmwareCode = 504005
    let s = VeteranSettings(Bytes(page), firmware: 504005, brand: .nosfet)!
    sample.veteranSettings = s
    check(VeteranControl.beeper.blocked(sample, writes: short, now: s.received) == .channel(28), "Xeno beeper write size")
    check(VeteranControl.unit.blocked(sample, writes: short, now: s.received) == .channel(23), "Xeno unit write size")
    for option in VeteranControl.allCases {
        check(option.blocked(sample, writes: extended, now: s.received) == nil, "Xeno acknowledged fallback")
        check(option.blocked(sample, writes: short, now: s.received.addingTimeInterval(16)) == .stale, "Xeno old page")
    }
    sample.controllerModel = "Aero"
    check(VeteranControl.lamp.blocked(sample, writes: short, now: s.received) == .identity, "Xeno wrong family")
}

do {
    check(HelmetAlertPolicy.matches("Sena X1 Plus") && !HelmetAlertPolicy.matches("X10 Plus") && !HelmetAlertPolicy.matches("X1"), "Helmet identity")
    var policy = HelmetAlertPolicy()
    var sample = Telemetry()
    sample.sampleReceived = true
    sample.voltage = 110
    let base = Date()
    @discardableResult func tick(_ sec: Int, _ speed: Double, _ connected: Bool) -> Bool {
        sample.timestamp = base.addingTimeInterval(Double(sec))
        sample.speed = speed
        return policy.update(sample, connected: connected, now: sample.timestamp)
    }
    check(tick(0, 25, false) && !tick(1, 26, false), "Helmet warning once")
    for s in 2...5 { tick(s, 0, true) }
    check(policy.normal && !tick(6, 32, false) && policy.pending, "Helmet loss while moving")
    tick(7, 0, false)
    tick(8, 1, false)
    tick(9, 0, false)
    tick(15, 0, false)
    check(policy.normal, "Interrupted stop and telemetry gap")
    tick(16, 0, true)
    check(!policy.pending && policy.normal, "Helmet returns before stop")
    for s in 17...20 { tick(s, 0, false) }
    check(!policy.normal && tick(21, 25, false), "Helmet warning restored after stop")
}

do {
    let now = Date()
    var reading = Telemetry()
    reading.voltage = 84
    reading.timestamp = now
    reading.sampleReceived = true
    reading.speed = 26
    for profile in BLEProfile.allCases {
        var freshSession = HelmetAlertPolicy()
        check(freshSession.update(reading, connected: false, now: now), "New session alert " + profile.rawValue)
        check(!profile.permits(.setSpeedLimit(25)), "No unverified write " + profile.rawValue)
    }
}

do {
    let now = Date()
    let stop = now.addingTimeInterval(-5)
    var sample = Telemetry()
    sample.firmwareCode = 504005
    sample.controllerModel = "Xeno"
    sample.reportedLimit = 25
    sample.controllerSpeedAlarm = 20
    sample.limitReceived = now
    let xeno = TiltbackObservation.read(.nosfet, sample)
    check(xeno?.speed == 25 && TiltbackObservation.read(.veteran, sample) == nil, "Xeno profile and speed vs alarm")
    check(TiltbackObservation.read(.ninebotLegacy, sample) == nil && TiltbackObservation.read(.vesc, sample) == nil, "No inferred tilt-back")
    let id = WheelControlIdentity(device: UUID(), connection: UUID(), profile: .nosfet,
                                  model: "Xeno", firmware: nil, firmwareCode: 504005)
    var monitor = TiltbackMonitor()
    for _ in 0..<4 { monitor.record(xeno, for: id, stoppedSince: stop, now: now) }
    check(monitor.confirmed == nil, "Repeated cached status cannot confirm")
    let later = now.addingTimeInterval(1)
    let second = TiltbackObservation(speed: 25, received: later, variant: nil)
    monitor.record(second, for: id, stoppedSince: stop, now: later)
    check(monitor.confirmed == second, "Two stationary readings")
    let key = monitor.referenceKey
    check(key != nil, "Known Xeno reference")
    for revision in [504005, 504006] {
        let session = WheelControlIdentity(device: id.device, connection: UUID(), profile: .nosfet,
                                           model: "Xeno", firmware: nil, firmwareCode: revision)
        var fresh = TiltbackMonitor()
        fresh.record(xeno, for: session, stoppedSince: stop, now: now)
        fresh.record(second, for: session, stoppedSince: stop, now: later)
        check((key == fresh.referenceKey) == (revision == 504005), "Reference follows device and firmware")
    }
    monitor.record(second, for: id, stoppedSince: nil, now: later)
    check(monitor.confirmed == nil, "Motion clears reading")
    monitor.record(xeno, for: id, stoppedSince: stop, now: now)
    let other = WheelControlIdentity(device: UUID(), connection: UUID(), profile: .nosfet,
                                     model: "Xeno", firmware: nil, firmwareCode: 504005)
    monitor.record(second, for: other, stoppedSince: stop, now: later)
    check(monitor.confirmed == nil, "Different wheel cannot confirm")
    let changed = TiltbackObservation(speed: 30, received: later.addingTimeInterval(1), variant: nil)
    monitor.record(changed, for: other, stoppedSince: stop, now: changed.received)
    check(monitor.confirmed == nil, "Contradictory speed resets comparison")
    monitor.record(changed, for: other, stoppedSince: stop, now: changed.received.addingTimeInterval(16))
    check(monitor.confirmed == nil, "Expired settings rejected")
}

do {
    let now = Date()
    let lynx = WheelControlIdentity(device: UUID(), connection: UUID(), profile: .veteran,
                                    model: "Lynx", firmware: nil, firmwareCode: 5001)
    let xeno = WheelControlIdentity(device: UUID(), connection: UUID(), profile: .nosfet,
                                    model: "Xeno", firmware: nil, firmwareCode: 504005)
    var policy = HelmetTiltback()
    check(policy.update(identity: xeno, value: 40, received: now, helmet: false, now: now) == nil, "No cross-brand command")
    check(policy.update(identity: lynx, value: 20, received: now, helmet: false, now: now) == nil, "Never raise lower threshold")
    check(policy.update(identity: lynx, value: 42, received: now, helmet: false, now: now) == 25, "Reduce tilt-back")
    check(HelmetTiltback.packet(25) == Data([76,100,65,112,17,1,2,128,128,128,128,128,25,254,196,4,237]), "LeaperKim CRC fixture")
    policy.sent(25, at: now)
    let later = now.addingTimeInterval(1)
    check(policy.update(identity: lynx, value: 25, received: later, helmet: true, now: later) == nil && policy.phase == .reduced, "Read before restore")
    let next = later.addingTimeInterval(1)
    check(policy.update(identity: lynx, value: 25, received: next, helmet: true, now: next) == 42, "Restore exact initial threshold")
    policy.sent(42, at: next)
    let done = next.addingTimeInterval(1)
    check(policy.update(identity: lynx, value: 42, received: done, helmet: true, now: done) == nil && policy.phase == .idle, "Restoration confirmed")
    check(policy.update(identity: lynx, value: 42, received: done, helmet: false, now: done) == 25, "New reduction before interruption")
    policy.sent(25, at: done)
    policy.interrupt()
    check(policy.update(identity: lynx, value: 40, received: done, helmet: false, now: done) == nil && policy.phase == .failed, "Never retry after interruption")
}

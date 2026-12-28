import CoreBluetooth
import Foundation
import Observation

/// Connexion Bluetooth à la roue : recherche, reconnexion automatique aux roues connues,
/// détection du protocole, file d’envoi des commandes, et mode démo (roue simulée).
@MainActor
@Observable
final class WheelManager: NSObject {
    enum State: Equatable { case off, unauthorized, idle, scanning, connecting, connected, demo }

    struct Discovered: Identifiable, Hashable {
        let id: UUID
        let name: String
        var rssi: Int
        let brand: WheelBrand?
        var likelyWheel: Bool = true
        var systemConnected = false
    }

    private(set) var state: State = .off
    private(set) var discovered: [Discovered] = []
    private(set) var legacySettings: InMotionV1Settings?
    private(set) var vSettings: InMotionVSettings?
    private(set) var p6Settings: P6Settings?
    private(set) var telemetry = Telemetry()
    private(set) var rssi: Int = -60
    private(set) var signal: Int?
    private(set) var signalAt: Date?
    func recentSignal(at date: Date) -> Int? {
        guard let signalAt, (0...6).contains(date.timeIntervalSince(signalAt)) else { return nil }
        return signal
    }
    private(set) var profile: BLEProfile?
    private(set) var stats = DecoderStats()
    private(set) var channels: [String] = []
    private(set) var losses = 0
    private(set) var hz = 0.0
    private(set) var stale = false
    private(set) var hasSample = false
    private(set) var deviceID: UUID?
    private(set) var ackMS: Int?
    @ObservationIgnored private var recent: [CaptureFrame] = []
    private var count = 0
    private var window = Date()
    private var previousCapture: BLERecording?
    private var subscriptionDate: Date?
    private var recoveryCount = 0
    private var recoveryDevice: UUID?
    private var writeStart = Date()
    private var session = BLESession()
    private(set) var connectionID = UUID()
    private(set) var controlHistory: [ControlCheck] = []
    private func logCheck(_ text: String, confirmed: Bool) {
        guard let request = activeProposal else { return }
        let check = ControlCheck(request: request, result: text, confirmed: confirmed)
        controlHistory.insert(check, at: 0)
        if controlHistory.count > 50 { controlHistory.removeLast() }
    }
    func observeCheck(_ id: UUID, matched: Bool?) {
        guard let index = controlHistory.firstIndex(where: { $0.id == id }) else { return }
        controlHistory[index].observed = matched
    }
    func clearChecks(for device: UUID) {
        controlHistory.removeAll { $0.device == device }
    }
    private var notifyChar: CBCharacteristic?
    var physicalConnection: Bool { state == .connected }
    private func clearSession() {
        logCheck("Connexion interrompue avant confirmation.", confirmed: false)
        connectionID = UUID()
        legacyPartial = nil
        activeProposal = nil
        lightingSentAt = nil
        stoppedSince = nil
        lightingResult = ""
        if !recent.isEmpty {
            previousCapture = BLERecording(profile: profile, name: connectedName ?? "", cells: cells, frames: recent)
        }
        queue.removeAll()
        writePending = false
        notifyReady = false
        writeChar = nil
        notifyChar = nil
        tiltbackMonitor = TiltbackMonitor()
        helmetTilt = HelmetTiltback()
        legacySettings = nil
        vSettings = nil
        p6Settings = nil
        proto = nil
        profile = nil
        brand = nil
        connectedName = nil
        sniff = []
        telemetry = Telemetry()
        stats = DecoderStats()
        channels = []
        session.subscribed()
        session.wrote(at: nil)
        signal = nil
        signalAt = nil
        deviceID = nil
        stale = false
        hasSample = false
        count = 0
        hz = 0
        window = .now
        recent = []
        subscriptionDate = nil
        ackMS = nil
        capture = nil
    }
    private(set) var connectedName: String?
    private(set) var brand: WheelBrand?
    /// Journal brut pour l’écran Diagnostic (le plus récent en premier).
    private(set) var rawLog: [String] = []
    var reportsLimit: Bool { proto?.reportsLimit ?? true }

    /// Roues connues (fournies par le garage) : reconnexion automatique dès qu’elles s’allument.
    private var knownIDs: [UUID] = []
    private var garageNames: [UUID: String] = [:]
    private var waiting: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var restored: [CBPeripheral] = []
    private var retryAfter: [UUID: Date] = [:]

    func updateGarage(_ wheels: [KnownWheel]) {
        let ordered = wheels.sorted { $0.lastSeen > $1.lastSeen }
        let wasEmpty = garageNames.isEmpty
        garageNames = Dictionary(ordered.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let ids = GarageReconnect.enabled(wheels)
        guard ids != knownIDs || wasEmpty != garageNames.isEmpty else { return }
        knownIDs = ids
        retryAfter = retryAfter.filter { ids.contains($0.key) }
        for id in Array(waiting.keys) where !ids.contains(id) {
            if let p = waiting.removeValue(forKey: id) { central?.cancelPeripheralConnection(p) }
        }
        if state == .idle || state == .scanning { reconnectKnown() }
    }

    private func cancelWaiting(except keep: UUID? = nil) {
        let previous = waiting
        waiting.removeAll()
        for (id, p) in previous where id != keep { central?.cancelPeripheralConnection(p) }
    }
    /// Nombre de cellules de la roue courante (corrige les tensions Begode et le pourcentage).
    var cells: Int = 36

    var onTelemetry: ((Telemetry) -> Void)?
    var onMetadata: ((Telemetry) -> Void)?
    var onConnected: ((Discovered, WheelBrand) -> Void)?
    var onDisconnected: ((LinkEnd, DecoderStats) -> Void)?
    var onSilence: ((Date) -> Void)?
    /// Chaque roue qui passe à portée (réseau anti-vol).
    var onSeen: ((String, Int) -> Void)?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var writeChar: CBCharacteristic?
    @ObservationIgnored private var proto: WheelProtocol?
    @ObservationIgnored private var sniff: [UInt8] = []
    @ObservationIgnored private var queue: [Data] = []
    private var manualDisconnect: Bool { session.manual }
    var automaticSearchPaused: Bool { state != .demo && manualDisconnect }

    func resumeAutomaticSearch() {
        guard automaticSearchPaused, peripheral == nil, !pickerOpen, !knownIDs.isEmpty else { return }
        session = BLESession()
        retryAfter.removeAll()
        start(demo: false)
        if state == .off || state == .unauthorized { reconnectKnown() }
    }

    func reconnectStatus(for id: UUID) -> String {
        if state == .demo { return "Simulation" }
        if state == .connected, deviceID == id { return stale ? "Signal perdu" : "Connectée" }
        if garageNames[id] != nil && !knownIDs.contains(id) { return "Connexion manuelle" }
        if pickerOpen || manualDisconnect { return "En pause" }
        guard central?.state == .poweredOn else { return "Bluetooth indisponible" }
        if peripheral != nil { return "Connexion en cours ou autre roue active" }
        if waiting[id] != nil { return "En attente de l’allumage" }
        if retryAfter[id] != nil { return "Nouvel essai prévu" }
        return knownIDs.contains(id) ? "Recherche" : "Non mémorisée"
    }
    @ObservationIgnored private var writePending = false
    @ObservationIgnored private var notifyReady = false
    @ObservationIgnored private var timers: [Timer] = []
    let sim = SimulatedWheel()
    @ObservationIgnored private var lastSim = Date()

    override init() {
        super.init()
    }

    func start(demo: Bool) {
        if demo { startDemo(); return }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionRestoreIdentifierKey: "be.gyrocare.gyra.central"])
        }
        if timers.isEmpty { startTimers() }
        if state == .idle || state == .scanning { reconnectKnown() }
    }

    // MARK: Commandes

    func send(_ cmd: WheelCommand) {
        if state == .demo { sim.apply(cmd); return }
        guard state == .connected, notifyReady, let proto else { return }
        guard profile?.permits(cmd) == true else { log("Commande non validée bloquée \(cmd)"); return }
        if profile == .inMotionV1 && lightingBusy { return }
        let frames = proto.encode(cmd)
        guard queue.count + frames.count <= 8 else { log("File BLE pleine"); return }
        queue.append(contentsOf: frames)
        log("→ \(cmd) \(frames.map(\.hex).joined(separator: " | "))")
    }

    private(set) var lightingResult = ""
    private var stoppedSince: Date?
    private(set) var tiltbackMonitor = TiltbackMonitor()

    private(set) var helmetTilt = HelmetTiltback()

    func resetHelmetTilt() { helmetTilt = HelmetTiltback() }

    func applyHelmetTilt(helmet: Bool, stable: Bool) {
        let now = Date()
        if case .waiting(_, let sent) = helmetTilt.phase,
           now.timeIntervalSince(sent) > 12 || telemetry.speed != 0 || stale { helmetTilt.interrupt() }
        guard physicalConnection, profile == .veteran, brand == .leaperkim,
              notifyReady, !pickerOpen, !stale, hasSample,
              let id = controlIdentity, let stop = stoppedSince,
              telemetry.speed == 0, telemetry.errorCode == nil, !telemetry.isCharging,
              (0...0.5).contains(now.timeIntervalSince(telemetry.timestamp)),
              let page = telemetry.veteranSettings, page.firmware == id.firmwareCode,
              page.transport == false, let speed = page.stopSpeedKmh,
              page.received.timeIntervalSince(stop) >= 3,
              let reading = tiltbackMonitor.confirmed, reading.speed == Double(speed),
              (0...0.5).contains(now.timeIntervalSince(reading.received)),
              (0...3).contains(now.timeIntervalSince(page.received)) else { return }
        if case .waiting = helmetTilt.phase {} else if !stable { return }
        guard let target = helmetTilt.update(identity: id, value: speed, received: page.received,
                                              helmet: helmet, now: now),
              let data = HelmetTiltback.packet(target), !lightingBusy, queue.isEmpty, !writePending,
              let p = peripheral, p.state == .connected, p.identifier == id.device,
              let c = writeChar, c.uuid == BLEIDs.serialChar, notifyChar?.uuid == BLEIDs.serialChar,
              let route = veteranWrites.route(bytes: data.count) else { return }
        let type: CBCharacteristicWriteType = route == .direct ? .withoutResponse : .withResponse
        guard type == .withResponse || p.canSendWriteWithoutResponse else { return }
        helmetTilt.sent(target, at: now)
        writeStart = now
        writePending = type == .withResponse
        session.wrote(at: writePending ? now : nil)
        record(">", data)
        p.writeValue(data, for: c, type: type)
    }

    private func observeTiltback() {
        guard let profile, physicalConnection, hasSample, !stale,
              telemetry.speed == 0, telemetry.errorCode == nil, telemetry.voltage > 0,
              (0...1).contains(Date.now.timeIntervalSince(telemetry.timestamp)) else {
            tiltbackMonitor = TiltbackMonitor()
            return
        }
        let sample = TiltbackObservation.read(profile, telemetry, legacy: legacySettings,
                                               p6: p6Settings, modern: vSettings)
        tiltbackMonitor.record(sample, for: controlIdentity, stoppedSince: stoppedSince, now: .now)
    }
    private var activeProposal: WheelProposal?
    private var lightingRequest: WheelManualAction? { activeProposal?.action }
    private var lightingQueuedAt = Date.distantPast
    private var lightingSentAt: Date?
    private var lastLightingWrite = Date.distantPast
    var v2ModelName: String? {
        guard let decoder = proto as? InMotionV2Protocol else { return nil }
        return decoder.isP6 ? "P6" : decoder.vModel
    }
    var v2BlockReason: String? {
        guard state == .connected, profile == .inMotionV2, hasSample,
              let decoder = proto as? InMotionV2Protocol else { return "En attente de télémétrie InMotion." }
        guard v2ModelName != nil else { return "Commandes non validées pour ce modèle InMotion." }
        guard let c = writeChar, c.uuid == BLEIDs.nusWrite,
              c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
        else { return "Canal Bluetooth d’écriture InMotion indisponible." }
        guard telemetry.lightOn != nil, decoder.receivedLightingStatus else {
            return "En attente de l’état du phare transmis par la roue."
        }
        return nil
    }
    var showsV2Controls: Bool { v2BlockReason == nil }
    private var legacyPartial: Data?
    var legacyWriteLimit: Int {
        guard profile == .inMotionV1, let p = peripheral, let c = writeChar, c.uuid == BLEIDs.inmoWrite,
              c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse) else { return 0 }
        let type: CBCharacteristicWriteType = c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        return p.maximumWriteValueLength(for: type)
    }
    var legacyBlockReason: String? {
        guard state == .connected, profile == .inMotionV1 else { return "En attente de connexion InMotion." }
        guard legacyWriteLimit >= 20 else { return "Canal d’écriture FFE9 indisponible ou trop court." }
        guard hasSample else { return "En attente des mesures de la roue." }
        guard let settings = legacySettings else { return "La roue n’a pas encore renvoyé l’état du phare." }
        guard let model = settings.model else { return "Modèle non identifié dans le statut de la roue." }
        guard telemetry.controllerModel == model, telemetry.firmwareVersion == settings.firmware else { return "Identification de la roue en cours." }
        guard (0...15).contains(Date().timeIntervalSince(settings.received)) else { return "État du phare à actualiser." }
        return nil
    }
    var showsLegacyControls: Bool { legacyBlockReason == nil }
    func refreshLegacyStatus() {
        guard state == .connected, profile == .inMotionV1, !lightingBusy, hasSample else { return }
        (proto as? InMotionV1Protocol)?.refreshSettings()
    }
    func refreshV2Settings() {
        guard showsV2Controls, !lightingBusy, !stale, !pickerOpen else { return }
        (proto as? InMotionV2Protocol)?.refreshSettings()
    }

    var veteranWrites: VeteranWriteOptions {
        guard state == .connected, profile == .veteran || profile == .nosfet,
              let p = peripheral, let c = writeChar, c.uuid == BLEIDs.serialChar else {
            return VeteranWriteOptions(direct: 0, acknowledged: 0)
        }
        let direct = c.properties.contains(.writeWithoutResponse) ? p.maximumWriteValueLength(for: .withoutResponse) : 0
        let acknowledged = c.properties.contains(.write) ? p.maximumWriteValueLength(for: .withResponse) : 0
        return VeteranWriteOptions(direct: direct, acknowledged: acknowledged)
    }
    var veteranWriteLimit: Int { veteranWrites.maximum }
    var showsVeteranControls: Bool {
        if profile == .nosfet {
            guard brand == .nosfet, telemetry.nosfetSeries != nil,
                  notifyChar?.uuid == BLEIDs.serialChar else { return false }
        }
        guard let s = telemetry.veteranSettings, s.firmware == telemetry.firmwareCode,
              (0...15).contains(Date().timeIntervalSince(s.received)) else { return false }
        return veteranWriteLimit >= 13
    }
    var showsBegodeControls: Bool {
        guard state == .connected, profile == .gotway, brand == .gotway, hasSample,
              proto is GotwayProtocol, writeChar?.uuid == BLEIDs.serialChar,
              notifyChar?.uuid == BLEIDs.serialChar, let page = telemetry.begodeSettings,
              let mode = page.lightMode else { return false }
        return page.lampPacket(device: page.deviceType, on: mode == 0, now: .now) != nil
    }
    var showsKSControls: Bool {
        state == .connected && profile == .kingsong && hasSample &&
        (proto as? KingsongProtocol)?.identified == true && writeChar?.uuid == BLEIDs.serialChar
    }

    func refreshKSDetails(for id: UUID) {
        guard showsKSControls, deviceID == id, !lightingBusy, !stale, !pickerOpen else { return }
        (proto as? KingsongProtocol)?.refreshDetails()
    }

    private func manualPacket(_ action: WheelManualAction) -> Data? {
        if case .begodeLamp(let device, let on) = action {
            guard showsBegodeControls else { return nil }
            return telemetry.begodeSettings?.lampPacket(device: device, on: on, now: .now)
        }
        if case .veteran(let code, .hardness) = action {
            guard profile == .veteran, brand == .leaperkim,
                  let model = VeteranProtocol.identity(code)?.model,
                  telemetry.controllerModel == model else { return nil }
        }
        if showsVeteranControls, case .veteran(let firmware, let change) = action,
           let s = telemetry.veteranSettings, s.firmware == firmware,
           let packet = s.packet(change), veteranWrites.route(bytes: packet.count) != nil {
            return packet
        }
        if showsLegacyControls, case .headlight(let target) = action {
            return (proto as? InMotionV1Protocol)?.headlightPacket(target)
        }
        if showsKSControls, case .ksVoice(let on, let mode) = action {
            return (proto as? KingsongProtocol)?.voicePacket(on, preserving: mode, sample: telemetry)
        }
        if showsKSControls, case .ksBrightness(let original, let target) = action {
            return (proto as? KingsongProtocol)?.brightnessPacket(target, from: original, sample: telemetry)
        }
        if showsKSControls, case .ksHeadlight(let target, let voice) = action {
            return (proto as? KingsongProtocol)?.headlightPacket(target, preserving: voice, sample: telemetry)
        }
        if showsKSControls, case .mode(let kind, let target) = action {
            return (proto as? KingsongProtocol)?.modePacket(kind, target: target, sample: telemetry)
        }
        if showsKSControls, case .palette(let source, let slot, let rgb) = action {
            return (proto as? KingsongProtocol)?.palettePacket(source, slot: slot, rgb: rgb, sample: telemetry)
        }
        if showsKSControls, case .decoration(let kind, let target) = action {
            return (proto as? KingsongProtocol)?.decorationPacket(kind, enabled: target, sample: telemetry)
        }
        if showsLegacyControls, case .legacyLEDs(let target) = action {
            return (proto as? InMotionV1Protocol)?.ledPacket(target)
        }
        if showsLegacyControls, case .volume(let target) = action {
            return (proto as? InMotionV1Protocol)?.volumePacket(target)
        }
        guard showsV2Controls else { return nil }
        if case .headlight(let target) = action, telemetry.lightOn == target { return nil }
        return (proto as? InMotionV2Protocol)?.lightingPacket(action)
    }
    var lightingReady: Bool {
        (showsV2Controls || showsLegacyControls || showsKSControls || showsVeteranControls || showsBegodeControls) && notifyReady && !stale && hasSample &&
        WheelManualAction.allowed(telemetry, since: stoppedSince, at: .now)
    }
    var lightingBusy: Bool { lightingRequest != nil }

    private var controlIdentity: WheelControlIdentity? {
        guard state == .connected, let deviceID, let profile else { return nil }
        return WheelControlIdentity(device: deviceID, connection: connectionID, profile: profile,
                                    model: legacySettings?.model ?? telemetry.controllerModel,
                                    firmware: legacySettings?.firmware ?? telemetry.firmwareVersion,
                                    firmwareCode: telemetry.firmwareCode)
    }

    private func originalLevel(for action: WheelManualAction) -> Int? {
        switch action {
        case .headlight: return (legacySettings?.headlight ?? telemetry.lightOn).map { $0 ? 1 : 0 }
        case .volume: return legacySettings?.volume ?? p6Settings?.volume ?? vSettings?.volume
        case .p6Light(.logo): return p6Settings?.logo
        case .p6Light(.indicators): return p6Settings?.indicators
        case .veteran(_, .brightness): return telemetry.veteranSettings?.brightness
        case .veteran(_, .hardness): return telemetry.veteranSettings?.continuousHardness
        case .veteran(_, .beeper): return telemetry.veteranSettings?.beeper
        case .begodeLamp: return telemetry.begodeSettings?.lightMode.map { Int($0) }
        case .ksVoice: return telemetry.ksHeadlight.map { Int($0.voiceByte) }
        case .ksBrightness: return telemetry.headlightBrightness
        case .ksHeadlight: return telemetry.ksHeadlight.map { Int($0.mode.rawValue) }
        case .mode(let kind, _): return telemetry.decorationModes[kind].map { Int($0.mode.rawValue) }
        default: return nil
        }
    }

    private func ready(for action: WheelManualAction) -> Bool {
        guard physicalConnection, notifyReady, hasSample, !stale, !pickerOpen else { return false }
        return action.permitted(telemetry, since: stoppedSince, at: .now)
    }

    var headlightSwitch: WheelManualAction? {
        if showsBegodeControls, let page = telemetry.begodeSettings, let mode = page.lightMode {
            return .begodeLamp(page.deviceType, mode == 0)
        }
        if showsVeteranControls, let s = telemetry.veteranSettings, let on = s.light {
            return .veteran(s.firmware, .lamp(!on))
        }
        if showsLegacyControls, let on = legacySettings?.headlight { return .headlight(!on) }
        if showsV2Controls, let on = telemetry.lightOn { return .headlight(!on) }
        if showsKSControls, let state = telemetry.ksHeadlight, state.mode != .automatic {
            return .ksHeadlight(state.mode == .on ? .off : .on, state.voiceByte)
        }
        return nil
    }

    func canSwitch(_ action: WheelManualAction) -> Bool {
        action.isHeadlightSwitch && !lightingBusy && ready(for: action) && manualPacket(action) != nil
    }

    func applyManual(_ action: WheelManualAction, for id: UUID) {
        guard let proposal = prepareLighting(action, for: id) else { return }
        requestLighting(proposal)
    }

    func prepareLighting(_ action: WheelManualAction, for id: UUID) -> WheelProposal? {
        guard let identity = controlIdentity, identity.device == id, ready(for: action),
              !lightingBusy, let packet = manualPacket(action) else {
            lightingResult = action.isHeadlightSwitch ? "État du phare indisponible." : "Réglage indisponible. Relis les valeurs à l’arrêt."
            return nil
        }
        return WheelProposal(action: action, identity: identity, stoppedSince: stoppedSince,
                             originalLevel: originalLevel(for: action), packet: packet, created: .now)
    }

    private func stillValid(_ proposal: WheelProposal) -> Bool {
        ready(for: proposal.action) &&
        proposal.valid(identity: controlIdentity, stoppedSince: stoppedSince,
                       level: originalLevel(for: proposal.action), packet: manualPacket(proposal.action), at: .now)
    }

    func requestLighting(_ proposal: WheelProposal) {
        guard !lightingBusy else { return }
        guard stillValid(proposal) else {
            lightingResult = "La roue ou son état a changé. Vérifie le réglage puis réessaie."
            return
        }
        guard Date().timeIntervalSince(lastLightingWrite) >= 1 else {
            lightingResult = "Patiente une seconde entre deux commandes."
            return
        }
        activeProposal = proposal
        lightingQueuedAt = .now
        lightingResult = "En attente du canal Bluetooth…"
    }

    private func confirmedSetting(_ text: String) {
        finishLighting(text, confirmed: true)
    }

    private func finishLighting(_ text: String, confirmed: Bool = false) {
        logCheck(text, confirmed: confirmed)
        legacyPartial = nil
        activeProposal = nil
        lightingSentAt = nil
        lightingResult = text
        log(text)
    }

    private func checkLighting() {
        guard let proposal = activeProposal else { return }
        guard proposal.identity == controlIdentity else {
            finishLighting("Connexion ou contrôleur modifié. Réglage non confirmé.")
            return
        }
        let action = proposal.action
        guard let sent = lightingSentAt else {
            if !ready(for: action) || Date().timeIntervalSince(lightingQueuedAt) > 1 {
                finishLighting("Commande annulée avant envoi.")
            }
            return
        }
        switch proposal.readback(identity: controlIdentity, stoppedSince: stoppedSince,
                                 sample: telemetry, subscribed: notifyReady,
                                 awaitingWrite: writePending && writeStart == sent,
                                 sent: sent, now: Date()) {
        case .waiting: return
        case .expired:
            finishLighting("État non confirmé. Vérifie le réglage sur la roue.")
            return
        case .changed, .interrupted:
            finishLighting("Vérification interrompue. Contrôle le réglage à l’arrêt.")
            return
        case .eligible: break
        }
        if case .p6Light(let change) = action, let s = p6Settings, s.received > sent, s.matches(change) {
            confirmedSetting(change.title + " · confirmé par la roue.")
        } else if case .veteran(let firmware, let change) = action, let s = telemetry.veteranSettings,
           s.firmware == firmware, s.received > sent, s.matches(change) {
            confirmedSetting("Réglage confirmé par la roue.")
        } else if case .ksBrightness(_, let target) = action, let date = telemetry.brightnessReceived,
                  date > sent, telemetry.headlightBrightness == target {
            confirmedSetting("Luminosité confirmée à \(target) %.")
        } else if case .begodeLamp(let device, let on) = action, let page = telemetry.begodeSettings,
                  page.received > sent, page.deviceType == device, page.lightMode == (on ? 1 : 0) {
            confirmedSetting(on ? "Phare allumé selon la roue." : "Phare éteint selon la roue.")
        } else if case .ksVoice(let on, let mode) = action, let state = telemetry.ksHeadlight,
                  state.received > sent, state.mode == mode, state.voiceByte == (on ? 0 : 1) {
            confirmedSetting("Annonces vocales confirmées par la roue. Phare inchangé.")
        } else if case .ksHeadlight(let target, let voice) = action, let state = telemetry.ksHeadlight,
           state.received > sent, state.mode == target, state.voiceByte == voice {
            confirmedSetting("Phare confirmé par la roue. Annonces vocales inchangées.")
        } else if case .headlight(let target) = action, let settings = legacySettings,
                  settings.received > sent, settings.headlight == target {
            confirmedSetting(target ? "Phare allumé selon la roue." : "Phare éteint selon la roue.")
        } else if case .mode(let kind, let target) = action, let state = telemetry.decorationModes[kind],
           state.received > sent, state.mode == target {
            confirmedSetting(kind.rawValue + " · " + kind.label(target) + " confirmé par la roue.")
        } else if case .palette(let source, let slot, let rgb) = action,
           let palette = telemetry.ledPalette, palette.received > sent,
           let expected = source.replacing(slot, with: rgb), palette.colors == expected {
            confirmedSetting("Les quatre couleurs ont été confirmées par la roue.")
        } else if case .decoration(let kind, let target) = action, let state = telemetry.decorations[kind],
           state.received > sent, state.enabled == target {
            confirmedSetting(kind.rawValue + (target ? " activé selon la roue." : " désactivé selon la roue."))
        } else if case .headlight(let target) = action, showsV2Controls, telemetry.timestamp > sent, telemetry.lightOn == target {
            confirmedSetting(target ? "Phare allumé selon la roue." : "Phare éteint selon la roue.")
        } else if case .daytime(let target) = action, let snapshot = vSettings,
                  snapshot.received > sent, snapshot.daytime == target {
            confirmedSetting(target ? "Feux de jour activés selon la roue." : "Feux de jour désactivés selon la roue.")
        } else if case .volume(let target) = action, let snapshot = vSettings,
                  snapshot.received > sent, snapshot.volume == target {
            confirmedSetting("Volume confirmé par la roue à \(target) %.")
        } else if case .daytime(let target) = action, let snapshot = p6Settings,
                  snapshot.received > sent, snapshot.daytime == target {
            confirmedSetting(target ? "Feux de jour activés selon la roue." : "Feux de jour désactivés selon la roue.")
        } else if case .legacyLEDs(let target) = action, let snapshot = legacySettings,
                  snapshot.received > sent, snapshot.leds == target {
            confirmedSetting(target ? "LED activées selon la roue." : "LED désactivées selon la roue.")
        } else if case .volume(let target) = action, let snapshot = legacySettings,
                  snapshot.received > sent, snapshot.volume == target {
            confirmedSetting("Volume confirmé par la roue à \(target) %.")
        } else if case .volume(let target) = action, let snapshot = p6Settings,
                  snapshot.received > sent, snapshot.volume == target {
            confirmedSetting("Volume confirmé par la roue à \(target) %.")
        }
    }

    var vescGeometry: (poles: Int, diameter: Double)? {
        guard let decoder = proto as? VescProtocol else { return nil }
        return (decoder.poles, decoder.wheelDiameter)
    }

    var canReadNinebot: Bool {
        state == .connected && notifyReady && !pickerOpen && profile == nil &&
        notifyChar?.uuid == BLEIDs.serialChar && writeChar?.uuid == BLEIDs.serialChar &&
        WheelCatalog.guess(name: connectedName ?? "").brand == .ninebot
    }

    func readNinebot(for id: UUID) {
        guard canReadNinebot, deviceID == id, peripheral?.identifier == id,
              queue.isEmpty, !writePending else { return }
        queue.append(NinebotLegacyProtocol.initialRead)
    }

    private var pickerOpen = false
    @ObservationIgnored private var pickerDevices: [UUID: CBPeripheral] = [:]

    func beginPickerScan() {
        pickerOpen = true
        discovered = []
        pickerDevices.removeAll()
        guard let central, central.state == .poweredOn, state != .demo else { return }
        central.stopScan()
        // A wheel already connected to iOS may have stopped advertising.
        let services = [BLEIDs.serialService, BLEIDs.inmoWriteService, BLEIDs.nusService]
        for p in central.retrieveConnectedPeripherals(withServices: services) where pickerDevices[p.identifier] == nil {
            let name = WheelCatalog.discoveryName(local: nil, cached: p.name, previous: nil, id: p.identifier)
            pickerDevices[p.identifier] = p
            discovered.append(Discovered(id: p.identifier, name: name, rssi: 127,
                                         brand: WheelCatalog.guess(name: name).brand, systemConnected: true))
        }
        // Some serial modules expose FFE4/FFE9 only after connection.
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func endPickerScan() {
        guard pickerOpen else { return }
        pickerOpen = false
        pickerDevices.removeAll()
        central?.stopScan()
        if state == .scanning || state == .idle { reconnectKnown() }
    }

    private func scan() {
        if pickerOpen { beginPickerScan(); return }
        guard let central, central.state == .poweredOn else { return }
        discovered = []
        if state != .connected && state != .demo { state = .scanning }
        central.scanForPeripherals(withServices: [BLEIDs.serialService, BLEIDs.nusService, BLEIDs.inmoWriteService],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    /// Balayage court (8 s) pour repérer les roues volées autour, même quand ta roue est connectée.
    func sweep() {
        guard let central, central.state == .poweredOn, !pickerOpen, !central.isScanning, state != .demo else { return }
        central.scanForPeripherals(withServices: [BLEIDs.serialService, BLEIDs.nusService, BLEIDs.inmoWriteService],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !self.pickerOpen else { return }
            if self.state == .scanning && GarageReconnect.needsScan(known: self.knownIDs, saved: !self.garageNames.isEmpty, pending: Set(self.waiting.keys)) { return }
            self.central?.stopScan()
        }
    }

    func connect(_ d: Discovered) {
        guard let central, central.state == .poweredOn, let p = pickerDevices[d.id] ?? central.retrievePeripherals(withIdentifiers: [d.id]).first else { return }
        central.stopScan()
        if peripheral === p, p.state == .connected { return }
        let alreadyWaiting = waiting[p.identifier] === p && p.state == .connecting
        cancelWaiting(except: p.identifier)
        retryAfter[p.identifier] = nil
        recoveryCount = 0
        session.select(p.identifier)
        if let old = peripheral, old.identifier != p.identifier {
            old.delegate = nil
            central.cancelPeripheralConnection(old)
            if brand != nil { onDisconnected?(.switched, stats) }
        }
        clearSession()
        peripheral = p
        p.delegate = self
        state = .connecting
        if !alreadyWaiting { central.connect(p, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true]) }
    }

    func disconnect() {
        session.stop()
        retryAfter.removeAll()
        cancelWaiting()
        central?.stopScan()
        if let p = peripheral {
            p.delegate = nil
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        if brand != nil { onDisconnected?(.manual, stats) }
        clearSession()
        state = .idle
    }

    // MARK: Mode démo

    func startDemo() {
        disconnect()
        stopTimers()
        state = .demo
        brand = .leaperkim
        connectedName = "LK Lynx S (démo)"
        lastSim = .now
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.simTick() }
        })
        onConnected?(Discovered(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A11E")!, name: "LK Lynx S", rssi: -50, brand: .leaperkim), .leaperkim)
    }

    func stopDemo() {
        session = BLESession()
        stopTimers()
        state = .idle
        connectedName = nil
        brand = nil
        telemetry = Telemetry()
        onDisconnected?(.demo, stats)
        start(demo: false)
    }

    private func simTick() {
        let now = Date()
        let dt = min(0.25, now.timeIntervalSince(lastSim))
        lastSim = now
        telemetry = sim.tick(dt)
        onTelemetry?(telemetry)
    }

    // MARK: Interne

    private func startTimers() {
        stopTimers()
        // File d’écriture : une trame toutes les 100 ms (les roues n’aiment pas les rafales).
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushOne() }
        })
        // Interrogation (InMotion) et puissance du signal (verrouillage de proximité).
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        })
    }

    private func stopTimers() { timers.forEach { $0.invalidate() }; timers = [] }

    @ObservationIgnored private var pollCount = 0
    private func nowSinceSample(_ start: Date) -> TimeInterval {
        Date().timeIntervalSince(hasSample ? telemetry.timestamp : start)
    }

    private func poll() {
        if let start = subscriptionDate, let p = peripheral, profile != .ninebotLegacy,
           profile != nil, nowSinceSample(start) > 15, recoveryCount < 2 {
            recoveryDevice = p.identifier
            recoveryCount += 1
            subscriptionDate = nil
            notifyReady = false
            queue.removeAll()
            state = .connecting
            log("Silence BLE prolongé • reconnexion")
            central?.cancelPeripheralConnection(p)
            return
        }
        if session.timedOut(at: .now), let p = peripheral {
            session.subscribed()
            session.wrote(at: nil)
            log(writePending ? "Délai d’écriture dépassé" : "Délai de découverte BLE dépassé")
            state = .connecting
            notifyReady = false
            queue.removeAll()
            central?.cancelPeripheralConnection(p)
            return
        }
        guard state == .connected else { return }
        let now = Date()
        let elapsed = now.timeIntervalSince(window)
        if elapsed >= 1 { hz = Double(count) / elapsed; count = 0; window = now }
        let wasStale = stale
        stale = hasSample && now.timeIntervalSince(telemetry.timestamp) > 3
        if stale && !wasStale { onSilence?(now) }
        var checked = telemetry
        checked.expirePacks(at: now)
        if checked != telemetry { telemetry = checked; onMetadata?(checked) }
        checkLighting()
        guard let proto else { return }
        if profile == .inMotionV1 && lightingRequest != nil && lightingSentAt == nil { return }
        if queue.isEmpty, !writePending { queue.append(contentsOf: proto.pollFrames()) }
        pollCount += 1
        if pollCount % 8 == 0 { peripheral?.readRSSI() }
    }

    private func flushOne() {
        checkLighting()
        guard state == .connected, notifyReady, !writePending, let p = peripheral, let c = writeChar else { return }
        var type: CBCharacteristicWriteType = c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        if let proposal = activeProposal, lightingSentAt == nil, case .veteran = proposal.action {
            guard let route = veteranWrites.route(bytes: proposal.packet.count) else {
                finishLighting("Écriture indisponible pour cette taille de commande.")
                return
            }
            type = route == .direct ? .withoutResponse : .withResponse
        }
        if type == .withoutResponse && !p.canSendWriteWithoutResponse { return }
        var data: Data
        var sendingLight = false
        if let proposal = activeProposal, lightingSentAt == nil, profile != .inMotionV1 || queue.isEmpty {
            guard p.identifier == proposal.identity.device, stillValid(proposal) else {
                finishLighting("Commande annulée avant envoi.")
                return
            }
            data = proposal.packet
            sendingLight = true
        } else {
            guard !queue.isEmpty else { return }
            data = queue.removeFirst()
        }
        let maximum = p.maximumWriteValueLength(for: type)
        if sendingLight, let original = legacyPartial {
            guard data == original, data.count == 21, maximum >= 2 else {
                finishLighting("Envoi interrompu. Relis les réglages de la roue.")
                return
            }
            data = Data(original.suffix(2))
            legacyPartial = nil
        } else if sendingLight, let legacy = proto as? InMotionV1Protocol,
                  let parts = legacy.controlFragments(data, maximum: maximum) {
            legacyPartial = data
            data = parts[0]
            sendingLight = false
        } else if data.count > maximum, let legacy = proto as? InMotionV1Protocol,
           let parts = legacy.fragments(for: data, maximum: maximum), parts.count == 2 {
            data = parts[0]
            queue.insert(parts[1], at: 0)
        }
        guard data.count <= maximum else {
            queue.removeAll()
            if lightingBusy { finishLighting("Envoi refusé par la taille du canal.") }
            log("Trame trop longue pour le canal BLE")
            return
        }
        record(">", data)
        log("→ \(data.hex)")
        writeStart = .now
        writePending = type == .withResponse
        session.wrote(at: writePending ? writeStart : nil)
        (proto as? KingsongProtocol)?.didSend(data, at: writeStart)
        p.writeValue(data, for: c, type: type)
        if sendingLight, let action = lightingRequest {
            lightingSentAt = writeStart
            lastLightingWrite = writeStart
            lightingResult = "Demande envoyée. Attente du retour de la roue…"
            if case .mode(let kind, _) = action {
                (proto as? KingsongProtocol)?.requestMode(kind)
                return
            }
            if case .palette = action {
                (proto as? KingsongProtocol)?.requestPalette()
                return
            }
            if case .decoration(let kind, _) = action {
                (proto as? KingsongProtocol)?.requestReadback(kind)
                return
            }
            if case .veteran = action { return }
            if case .ksBrightness = action {
                (proto as? KingsongProtocol)?.requestBrightness()
                return
            }
            if case .begodeLamp = action { return }
            if case .ksVoice = action { return }
            if case .ksHeadlight = action { return }
            if case .headlight = action, showsV2Controls { return }
            (proto as? InMotionV2Protocol)?.refreshSettings()
            (proto as? InMotionV1Protocol)?.refreshSettings()
        }
    }

    private func reconnectKnown() {
        guard !pickerOpen, !manualDisconnect, state != .demo, peripheral == nil,
              let central, central.state == .poweredOn else { return }
        let now = Date()
        retryAfter = retryAfter.filter { $0.value > now }
        if knownIDs.isEmpty && !garageNames.isEmpty {
            if central.isScanning { central.stopScan() }
            state = .idle
            return
        }
        let cached: [CBPeripheral] = knownIDs.isEmpty ? [] : central.retrievePeripherals(withIdentifiers: knownIDs)
        let candidates = GarageReconnect.candidates(known: knownIDs,
            available: Set(cached.map(\.identifier)), pending: Set(waiting.keys).union(retryAfter.keys),
            active: peripheral?.identifier, paused: manualDisconnect || pickerOpen)
        state = .scanning
        for id in candidates {
            guard let p = cached.first(where: { $0.identifier == id }) else { continue }
            waiting[id] = p
            p.delegate = self
            // A pending Core Bluetooth request survives suspension without a polling timer.
            central.connect(p, options: nil)
        }
        if GarageReconnect.needsScan(known: knownIDs, saved: !garageNames.isEmpty, pending: Set(waiting.keys)) {
            if !central.isScanning { scan() }
        } else if central.isScanning { central.stopScan() }
    }

    private func retryKnown(_ id: UUID) {
        guard knownIDs.contains(id), !manualDisconnect, state != .demo else { return }
        let retry = Date().addingTimeInterval(5)
        retryAfter[id] = retry
        reconnectKnown()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.retryAfter[id] == retry else { return }
            self.retryAfter[id] = nil
            self.reconnectKnown()
        }
    }

    private func log(_ s: String) {
        let ms = Int(Date().timeIntervalSince1970 * 1000) % 1000
        rawLog.insert("\(clockString(seconds: true)).\(String(format: "%03d", ms))  \(s)", at: 0)
        if rawLog.count > 300 { rawLog.removeLast(rawLog.count - 300) }
    }

    private func announce(_ selected: BLEProfile, name: String) {
        capture = nil
        connectionID = UUID()
        profile = selected
        let p = selected.decoder(name: name)
        proto = p
        brand = p.brand
        log("Protocole détecté : \(String(describing: type(of: p)))")
        if let per = peripheral {
            onConnected?(Discovered(id: per.identifier, name: name, rssi: rssi, brand: p.brand), p.brand)
        }
    }

    // MARK: Enregistrement diagnostic

    /// Trames brutes horodatées (ms depuis le début) : « < » reçue, « > » envoyée.
    typealias CaptureFrame = BLERecording.Frame
    @ObservationIgnored private var capture: [CaptureFrame]?
    @ObservationIgnored private var captureStart = 0.0
    var capturing: Bool { capture != nil }
    var protocolName: String { proto.map { String(describing: type(of: $0)) } ?? "?" }
    func startCapture() -> Bool {
        guard physicalConnection, capture == nil else { return false }
        capture = []
        captureStart = ProcessInfo.processInfo.systemUptime
        return true
    }
    func stopCapture() -> [CaptureFrame] { defer { capture = nil }; return capture ?? [] }
    var canExport: Bool { state == .connected || previousCapture != nil }
    func snapshot() -> BLERecording {
        if state != .connected, let previousCapture { return previousCapture }
        return BLERecording(profile: profile, name: connectedName ?? "", cells: cells, frames: recent)
    }
    private func record(_ dir: String, _ data: Data) {
        let ms = Int(ProcessInfo.processInfo.systemUptime * 1000)
        if recent.count >= 1000 { recent.removeFirst(100) }
        recent.append(CaptureFrame(t: ms, d: dir, hex: data.hex))
        guard capture != nil, capture!.count < 6000 else { return }
        capture!.append(CaptureFrame(t: Int((ProcessInfo.processInfo.systemUptime - captureStart) * 1000), d: dir, hex: data.hex))
    }

    private func handle(_ data: Data) {
        count += 1
        log("← \(data.hex)")
        record("<", data)
        let name = connectedName ?? ""
        var input = data
        if proto == nil {
            guard notifyChar?.uuid == BLEIDs.serialChar else { return }
            sniff += data
            guard let found = BLEProfile.serial(sniff, name: name) else {
                sniff = Array(sniff.suffix(260))
                return
            }
            queue.removeAll() // Drop any unsent identification request.
            announce(found, name: name)
            input = Data(sniff)
            sniff.removeAll()
        }
        guard let proto else { return }
        var t = telemetry
        let updated = proto.feed(input, into: &t, cells: cells)
        stats = proto.stats
        if let snapshot = (proto as? InMotionV1Protocol)?.settings, snapshot != legacySettings {
            legacySettings = snapshot
        }
        if let snapshot = (proto as? InMotionV2Protocol)?.vSettings, snapshot != vSettings {
            vSettings = snapshot
        }
        if let snapshot = (proto as? InMotionV2Protocol)?.settings, snapshot != p6Settings {
            p6Settings = snapshot
        }
        if !updated { observeTiltback(); checkLighting() }
        if updated {
            guard t.advancesRide(from: telemetry) else {
                telemetry = t
                checkLighting()
                observeTiltback()
                if hasSample { onMetadata?(t) }
                return
            }
            if t.speed != 0 || t.timestamp.timeIntervalSince(telemetry.timestamp) > 1 {
                stoppedSince = nil
            }
            if t.speed == 0 && stoppedSince == nil { stoppedSince = t.timestamp }
            recoveryCount = 0
            hasSample = true
            stale = false
            if let id = deviceID, let profile {
                let key = "ble.profile." + id.uuidString
                if UserDefaults.standard.string(forKey: key) != profile.rawValue {
                    UserDefaults.standard.set(profile.rawValue, forKey: key)
                }
            }
            telemetry = t
            checkLighting()
            observeTiltback()
            onTelemetry?(t)
        }
    }
}

// MARK: - CoreBluetooth

extension WheelManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard state != .demo else { return }
            if central.state != .poweredOn && central.state != .unknown {
                waiting.removeAll()
                retryAfter.removeAll()
                restored.removeAll()
                if brand != nil { onDisconnected?(.bluetoothUnavailable, stats) }
                clearSession()
                peripheral = nil
            }
            switch central.state {
            case .poweredOn:
                let resumed = restored
                restored.removeAll()
                for p in resumed {
                    guard knownIDs.contains(p.identifier), !manualDisconnect else {
                        central.cancelPeripheralConnection(p)
                        continue
                    }
                    if p.state == .connected || p.state == .connecting {
                        waiting[p.identifier] = p
                        p.delegate = self
                    }
                }
                if let p = knownIDs.compactMap({ waiting[$0] }).first(where: { $0.state == .connected }) {
                    self.centralManager(central, didConnect: p)
                } else if let p = peripheral, p.state == .connected, !manualDisconnect {
                    if deviceID == nil { self.centralManager(central, didConnect: p) }
                } else if peripheral?.state == .connecting { state = .connecting }
                else { peripheral = nil; state = .idle; reconnectKnown() }
                if pickerOpen { beginPickerScan() }
            case .unauthorized: state = .unauthorized
            default: state = .off
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
            for p in restored where knownIDs.contains(p.identifier) { p.delegate = self }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            let index = discovered.firstIndex { $0.id == id }
            let previous = index.map { discovered[$0] }
            let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            let name = WheelCatalog.discoveryName(local: local, cached: peripheral.name,
                                                   previous: previous?.name, id: id)
            let hint = WheelCatalog.guess(name: name).brand
            let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
            let serial = services.contains { [BLEIDs.serialService, BLEIDs.inmoWriteService, BLEIDs.nusService].contains($0) }
            let likely = serial || hint != nil || garageNames[id] != nil || previous?.likelyWheel == true
            let d = Discovered(id: id, name: name, rssi: RSSI.intValue, brand: hint, likelyWheel: likely, systemConnected: previous?.systemConnected == true)
            if let index {
                if discovered[index].name != name || discovered[index].likelyWheel != likely || abs(discovered[index].rssi - d.rssi) >= 5 { discovered[index] = d }
            } else { discovered.append(d) }
            if pickerOpen {
                pickerDevices[id] = peripheral
                return
            }
            onSeen?(name, RSSI.intValue)
            if !manualDisconnect, knownIDs.contains(id), self.peripheral == nil, waiting[id] == nil,
               state == .scanning, (retryAfter[id] ?? .distantPast) <= Date() {
                waiting[id] = peripheral
                peripheral.delegate = self
                central.connect(peripheral, options: nil)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            if waiting[id] === peripheral, GarageReconnect.accept(id, known: knownIDs,
               pending: Set(waiting.keys), active: self.peripheral?.identifier,
               paused: manualDisconnect || pickerOpen || state == .demo) {
                cancelWaiting(except: id)
                self.peripheral = peripheral
                if recoveryDevice != id { recoveryCount = 0 }
            }
            guard self.peripheral === peripheral, !manualDisconnect, state != .demo else {
                if waiting[id] === peripheral { waiting[id] = nil }
                central.cancelPeripheralConnection(peripheral)
                return
            }
            if deviceID == id { return }
            if !pickerOpen { central.stopScan() }
            retryAfter[id] = nil
            peripheral.delegate = self
            clearSession()
            state = .connecting
            deviceID = peripheral.identifier
            session.select(peripheral.identifier)
            session.discover(at: .now)
            let advertised = discovered.first(where: { $0.id == id })?.name
            connectedName = WheelCatalog.discoveryName(local: advertised, cached: peripheral.name,
                                                        previous: garageNames[id], id: id)
            peripheral.readRSSI()
            log("Connectée : \(peripheral.name ?? "?")")
            peripheral.discoverServices([BLEIDs.serialService, BLEIDs.nusService, BLEIDs.inmoWriteService])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard state != .demo else { return }
            if waiting[id] === peripheral {
                waiting[id] = nil
                retryKnown(id)
                return
            }
            guard self.peripheral === peripheral else { return }
            let announced = brand != nil
            let finalStats = stats
            if !manualDisconnect { losses += 1 }
            clearSession()
            self.peripheral = nil
            state = .idle
            log("Déconnectée\(error.map { " : \($0.localizedDescription)" } ?? "")")
            if announced { onDisconnected?(manualDisconnect ? .manual : .lost, finalStats) }
            if !announced && knownIDs.contains(id) { retryKnown(id) }
            else { reconnectKnown() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            guard state != .demo else { return }
            if waiting[id] === peripheral {
                waiting[id] = nil
            } else if self.peripheral === peripheral {
                self.peripheral = nil
                clearSession()
                state = .idle
            } else { return }
            if knownIDs.contains(id) { retryKnown(id) } else { reconnectKnown() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, state != .demo else { return }
            if let error { log(error.localizedDescription); discoveryStartFailed(peripheral); return }
            guard let services = peripheral.services, !services.isEmpty else { discoveryStartFailed(peripheral); return }
            for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, state != .demo else { return }
            if let error { log(error.localizedDescription); discoveryStartFailed(peripheral); return }
            for c in service.characteristics ?? [] {
                channels.append("\(service.uuid.uuidString) / \(c.uuid.uuidString) [\(c.properties.rawValue)]")
            }
            selectChannels(peripheral)
        }
    }

    private func discoveryStartFailed(_ p: CBPeripheral) {
        guard p === peripheral, !notifyReady else { return }
        session.subscribed()
        central?.cancelPeripheralConnection(p)
    }

    private func selectChannels(_ p: CBPeripheral) {
        guard notifyChar == nil else { return }
        let services = p.services ?? []
        guard services.allSatisfy({ $0.characteristics != nil }) else { return }
        func find(_ service: CBUUID, _ id: CBUUID) -> CBCharacteristic? {
            services.first { $0.uuid == service }?.characteristics?.first { $0.uuid == id }
        }
        let name = connectedName ?? ""
        let hint = WheelCatalog.guess(name: name).brand
        let cached = UserDefaults.standard.string(forKey: "ble.profile." + p.identifier.uuidString).flatMap(BLEProfile.init(rawValue:))
        var selected: BLEProfile?
        let rx: CBCharacteristic?
        let tx: CBCharacteristic?
        if let old = find(BLEIDs.serialService, BLEIDs.inmoNotify), let out = find(BLEIDs.inmoWriteService, BLEIDs.inmoWrite) {
            rx = old
            tx = out
            selected = .inMotionV1
        } else if let nus = find(BLEIDs.nusService, BLEIDs.nusNotify),
                  hint == .inmotion || hint == .vesc || find(BLEIDs.serialService, BLEIDs.serialChar) == nil {
            rx = nus
            tx = find(BLEIDs.nusService, BLEIDs.nusWrite)
            if hint == .vesc { selected = .vesc }
            else if hint == .inmotion, InMotionV2Protocol.Layout.select(name) != nil { selected = .inMotionV2 }
            else if hint == nil, cached == .vesc || cached == .inMotionV2 { selected = cached }
        } else {
            rx = find(BLEIDs.serialService, BLEIDs.serialChar)
            tx = rx
        }
        guard let rx, rx.properties.contains(.notify) || rx.properties.contains(.indicate) else {
            log("Aucun canal de notification compatible")
            discoveryStartFailed(p)
            return
        }
        if let tx, tx.properties.contains(.write) || tx.properties.contains(.writeWithoutResponse) { writeChar = tx }
        notifyChar = rx
        profile = selected
        if rx.isNotifying {
            // iOS can restore a subscription without a new notification-state callback.
            notificationsReady()
        } else {
            p.setNotifyValue(true, for: rx)
        }
    }

    private func notificationsReady() {
        guard !notifyReady else { return }
        session.subscribed()
        subscriptionDate = .now
        notifyReady = true
        state = .connected
        if let profile, proto == nil { announce(profile, name: connectedName ?? "") }
        if profile == .inMotionV1 || profile == .inMotionV2 {
            poll()
            flushOne()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, state != .demo, error == nil, characteristic === notifyChar, characteristic.isNotifying, notifyReady else { return }
            if let v = characteristic.value { handle(v) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, state != .demo else { return }
            guard characteristic === notifyChar else { return }
            guard error == nil, characteristic.isNotifying else {
                notifyReady = false
                queue.removeAll()
                log("Abonnement BLE échoué")
                central?.cancelPeripheralConnection(peripheral)
                return
            }
            notificationsReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, characteristic === writeChar, writePending else { return }
            writePending = false
            session.wrote(at: nil)
            ackMS = error == nil ? Int(Date().timeIntervalSince(writeStart) * 1000) : nil
            if let error, legacyPartial != nil || lightingSentAt == writeStart {
                finishLighting("Écriture non confirmée. " + error.localizedDescription)
            }
            if let error {
                queue.removeAll()
                log("Écriture BLE échouée : \(error.localizedDescription)")
            } else {
                checkLighting()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, error == nil, RSSI.intValue != 127 else { return }
            signalAt = Date()
            signal = RSSI.intValue
            rssi = RSSI.intValue
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}

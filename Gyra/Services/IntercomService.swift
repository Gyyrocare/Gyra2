import AVFoundation
import CryptoKit
import Foundation
import MultipeerConnectivity
import Observation
import UIKit

/// Intercom de groupe, par deux chemins en même temps :
/// - **Proche** : direct entre téléphones (MultipeerConnectivity, Wi-Fi pair-à-pair + Bluetooth, ≈ 50 à 100 ms), sans réseau ;
/// - **Internet** : par un serveur MQTT (4G/5G), quelle que soit la distance (≈ 150 à 400 ms).
///
/// Le canal (nom choisi par le groupe) donne à la fois le sujet MQTT et la clé de chiffrement :
/// la voix est chiffrée de bout en bout (ChaCha20-Poly1305), le serveur ne peut pas l’écouter.
/// Quand un membre est joignable des deux façons, on garde le chemin direct (plus rapide).
///
/// Deux façons de parler : maintenir le bouton, ou micro ouvert (détection de voix, mains libres).
@MainActor
@Observable
final class IntercomService: NSObject {
    struct Member: Identifiable, Equatable {
        let id: UUID
        var name: String
        var lastLocal: Date?
        var lastNet: Date?
        var lastSeen: Date { max(lastLocal ?? .distantPast, lastNet ?? .distantPast) }
        var isLocal: Bool { (lastLocal.map { Date().timeIntervalSince($0) < 25 }) ?? false }
    }

    private(set) var members: [Member] = []
    var peers: [String] { members.map(\.name) }
    private(set) var joined = false
    /// Micro actif (bouton maintenu ou micro ouvert).
    private(set) var talking = false
    private(set) var openMic = false
    /// Ta voix part en ce moment (au-dessus du seuil).
    private(set) var sending = false
    /// Qui parle en ce moment dans le groupe.
    /// Ami en train de parler : la musique est baissée seulement pendant qu’il parle.
    private(set) var speaker: String? {
        didSet {
            guard (speaker == nil) != (oldValue == nil) else { return }
            if speaker != nil { AudioFocus.hold("intercom") } else { AudioFocus.release("intercom") }
        }
    }
    private(set) var micDenied = false
    private(set) var netState: MQTTClient.State = .offline

    /// Pseudo affiché aux autres membres (l’iPhone renvoie « iPhone » pour tout le monde depuis iOS 16).
    var riderName: String {
        get { SharedStore.defaults.string(forKey: "gyra.riderName") ?? Self.defaultName }
        set {
            let v = newValue.trimmingCharacters(in: .whitespaces)
            SharedStore.defaults.set(v.isEmpty ? nil : String(v.prefix(24)), forKey: "gyra.riderName")
            uplink.setIdentity(id: Self.deviceID, name: riderName)
            sendHello()
        }
    }

    /// Nom du canal partagé par le groupe (même canal = même groupe).
    var channel: String {
        get { SharedStore.defaults.string(forKey: "gyra.icChannel") ?? "gyrocare" }
        set {
            let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let old = channel
            SharedStore.defaults.set(v.isEmpty ? nil : String(v.prefix(40)), forKey: "gyra.icChannel")
            guard channel != old else { return }
            members.removeAll()
            if joined { applyChannel(old: old) }
        }
    }

    /// Mains libres : micro ouvert en permanence, la voix part dès qu’elle est détectée.
    /// Mémorisé : se rallume tout seul au lancement de l’appli.
    var handsFree: Bool {
        get { SharedStore.defaults.bool(forKey: "gyra.icHandsFree") }
        set { SharedStore.defaults.set(newValue, forKey: "gyra.icHandsFree") }
    }

    /// Sensibilité de la détection de voix (0 = il faut parler fort, 1 = très sensible).
    var sensitivity: Double {
        get { SharedStore.defaults.object(forKey: "gyra.icSensitivity") as? Double ?? 0.6 }
        set { SharedStore.defaults.set(newValue, forKey: "gyra.icSensitivity"); gate.sensitivity = Float(newValue) }
    }

    /// Passer par internet (MQTT) en plus du direct.
    var internetOn: Bool {
        get { SharedStore.defaults.object(forKey: "gyra.icInternet") as? Bool ?? true }
        set {
            SharedStore.defaults.set(newValue, forKey: "gyra.icInternet")
            guard joined else { return }
            applyChannel(old: nil)
        }
    }

    @ObservationIgnored private var session: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private let mqtt = MQTTClient.shared
    @ObservationIgnored private var subscribedTopic: String?
    @ObservationIgnored private let uplink = VoiceUplink()
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var players: [UUID: AVAudioPlayerNode] = [:]
    @ObservationIgnored private var lastAudio: [UUID: Date] = [:]
    @ObservationIgnored private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    @ObservationIgnored private var tapInstalled = false
    @ObservationIgnored private var speakerClear: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private let gate = VoiceGate()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Identifiant stable de ce téléphone : décide qui invite qui en direct, et sert à reconnaître ses propres paquets.
    static let deviceID: UUID = {
        if let s = SharedStore.defaults.string(forKey: "gyra.intercomID"), let id = UUID(uuidString: s) { return id }
        let id = UUID()
        SharedStore.defaults.set(id.uuidString, forKey: "gyra.intercomID")
        return id
    }()

    private static var defaultName: String {
        let n = UIDevice.current.name
        if !n.lowercased().hasPrefix("iphone") { return n }
        return "Gyra \(deviceID.uuidString.prefix(4))"
    }

    override init() {
        super.init()
        gate.sensitivity = Float(sensitivity)
        mqtt.observeState { [weak self] st in Task { @MainActor [weak self] in self?.netChanged(st) } }
    }

    // MARK: Rejoindre / quitter

    func join() {
        guard !joined else { return }
        joined = true
        uplink.setIdentity(id: Self.deviceID, name: riderName)
        startLocal()
        mqtt.connect(MQTTConfig.current)
        applyChannel(old: nil)
        startAudio()
        if observers.isEmpty { observeAudio() }
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                self?.sendHello()
                self?.expireMembers()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func leave() {
        openMic = false
        stopTalking()
        heartbeat?.cancel(); heartbeat = nil
        stopLocal()
        if let t = subscribedTopic { mqtt.unsubscribe(t); subscribedTopic = nil }
        uplink.setLocal(nil); uplink.setNet(nil, topic: nil, key: nil)
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine.stop()
        for p in players.values { engine.detach(p) }
        players.removeAll()
        members = []; joined = false; speaker = nil
        // Intercom quitté : retour à la lecture seule (meilleure qualité dans le casque).
        AudioFocus.configure(.playback)
    }

    /// Pseudo modifié : on relance le direct pour que le nouveau nom s’affiche partout.
    func rejoin() {
        guard joined else { return }
        stopLocal(); startLocal()
        sendHello()
    }

    // MARK: Direct (MultipeerConnectivity)

    private func startLocal() {
        let peer = MCPeerID(displayName: String(riderName.prefix(60)))
        let s = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
        uplink.setLocal(s)
        // Le canal est annoncé : on ne se connecte en direct qu’aux membres du même groupe.
        advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: ["id": Self.deviceID.uuidString, "ch": Self.channelTag(channel)], serviceType: "gyra-ic")
        advertiser?.delegate = self
        advertiser?.startAdvertisingPeer()
        browser = MCNearbyServiceBrowser(peer: peer, serviceType: "gyra-ic")
        browser?.delegate = self
        browser?.startBrowsingForPeers()
    }

    private func stopLocal() {
        advertiser?.stopAdvertisingPeer(); browser?.stopBrowsingForPeers()
        session?.disconnect(); session = nil
        advertiser = nil; browser = nil
        uplink.setLocal(nil)
    }

    // MARK: Internet (MQTT)

    /// Réglages du serveur changés dans le menu atelier.
    func reconnectInternet() {
        mqtt.disconnect()
        mqtt.connect(MQTTConfig.current)
    }

    private func applyChannel(old: String?) {
        if let t = subscribedTopic { mqtt.unsubscribe(t); subscribedTopic = nil }
        if internetOn {
            let topic = Self.topic(channel)
            mqtt.subscribe(topic, handler: Self.makeReceiver(key: Self.key(channel), owner: self))
            subscribedTopic = topic
            uplink.setNet(mqtt, topic: topic, key: Self.key(channel))
        } else {
            uplink.setNet(nil, topic: nil, key: nil)
        }
        if old != nil { stopLocal(); startLocal() }
        sendHello()
    }

    private func netChanged(_ st: MQTTClient.State) {
        netState = st
        if st == .online { sendHello() }
    }

    nonisolated static func topic(_ channel: String) -> String {
        "gyra/ic/" + digest("gyra-intercom-topic:" + channel).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func key(_ channel: String) -> SymmetricKey {
        SymmetricKey(data: digest("gyra-intercom-key:" + channel))
    }

    nonisolated private static func channelTag(_ channel: String) -> String {
        digest("gyra-intercom-tag:" + channel).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func digest(_ s: String) -> Data { Data(SHA256.hash(data: Data(s.utf8))) }

    /// Réception MQTT (fil réseau) : déchiffrement puis passage à l’acteur principal.
    nonisolated private static func makeReceiver(key: SymmetricKey, owner: IntercomService) -> @Sendable (String, Data) -> Void {
        { [weak owner] _, payload in
            guard let box = try? ChaChaPoly.SealedBox(combined: payload),
                  let plain = try? ChaChaPoly.open(box, using: key),
                  let packet = VoicePacket(plain) else { return }
            Task { @MainActor [weak owner] in owner?.incoming(packet, local: false) }
        }
    }

    // MARK: Présence

    private func sendHello() {
        guard joined else { return }
        uplink.sendHello()
    }

    private func expireMembers() {
        let before = members.count
        members.removeAll { Date().timeIntervalSince($0.lastSeen) > 35 }
        if members.count != before, let s = speaker, !members.contains(where: { $0.name == s }) { speaker = nil }
    }

    private func incoming(_ p: VoicePacket, local: Bool) {
        guard p.sender != Self.deviceID, joined else { return }
        let now = Date()
        if let i = members.firstIndex(where: { $0.id == p.sender }) {
            if members[i].name != p.name { members[i].name = p.name }
            if local { members[i].lastLocal = now } else { members[i].lastNet = now }
        } else {
            members.append(Member(id: p.sender, name: p.name, lastLocal: local ? now : nil, lastNet: local ? nil : now))
            members.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if p.kind == .hello { uplink.sendHello() }           // le nouveau venu nous voit tout de suite
        }
        guard p.kind == .audio, !p.audio.isEmpty else { return }
        // Joignable en direct : on ignore la copie arrivée par internet.
        if !local, let m = members.first(where: { $0.id == p.sender }), let l = m.lastLocal, now.timeIntervalSince(l) < 3 { return }
        play(p, from: p.sender)
    }

    // MARK: Parler

    /// Talkie-walkie : tant que le bouton est maintenu (tout passe, sans seuil).
    func startTalking() {
        guard joined else { return }
        talking = true
        gate.force = true
        gate.active = true
        Task { await ensureMic() }
    }

    func stopTalking() {
        gate.force = false
        guard !openMic else { return }           // micro ouvert : on continue avec la détection de voix
        talking = false
        sending = false
        gate.active = false
        uplink.flush()
    }

    /// Micro ouvert (mains libres) : bouton, Siri ou 3 appuis sur le bouton guidon.
    func toggleOpenMic() {
        setOpenMic(!openMic)
    }

    /// Active ou coupe le mains libres (mémorisé).
    func setOpenMic(_ on: Bool) {
        if !joined { join() }
        handsFree = on
        guard openMic != on else { if on { Task { await ensureMic() } }; return }
        openMic = on
        talking = openMic
        gate.force = false
        gate.active = openMic
        if !openMic { sending = false; uplink.flush() }
        if openMic { Task { await ensureMic() } }
    }

    private func ensureMic() async {
        let granted = await AVAudioApplication.requestRecordPermission()
        micDenied = !granted
        if !granted { talking = false; openMic = false; gate.active = false; return }
        configureSession(voice: true)
        installTapIfNeeded()
        if !engine.isRunning { try? engine.start() }
    }

    // MARK: Audio

    private func configureSession(voice: Bool) {
        // HFP pour utiliser le micro du casque (X1 Plus) ; on ne coupe pas la musique des autres applis.
        AudioFocus.configure(.playAndRecord, mode: voice ? .voiceChat : .default,
                             options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers])
    }

    private func startAudio() {
        configureSession(voice: false)
        _ = engine.mainMixerNode
        if !engine.isRunning { try? engine.start() }
    }

    private func installTapIfNeeded() {
        guard !tapInstalled else { return }
        let input = engine.inputNode
        // Suppression d’écho : la voix des autres sortie du haut-parleur ne repart pas dans le micro.
        if engine.isRunning { engine.stop() }
        try? input.setVoiceProcessingEnabled(true)
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: format) else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat,
                         block: Self.makeTap(converter: converter, inFormat: inFormat, outFormat: format, gate: gate,
                                             uplink: uplink, owner: self))
        tapInstalled = true
        try? engine.start()
        for p in players.values { p.play() }
    }

    /// Bloc exécuté sur le fil audio temps réel : construit hors acteur principal.
    nonisolated private static func makeTap(converter: AVAudioConverter, inFormat: AVAudioFormat, outFormat: AVAudioFormat,
                                            gate: VoiceGate, uplink: VoiceUplink, owner: IntercomService) -> AVAudioNodeTapBlock {
        let report: @Sendable (Bool) -> Void = { [weak owner] open in
            Task { @MainActor [weak owner] in
                guard let owner, owner.talking, owner.sending != open else { return }
                owner.sending = open
            }
        }
        return { buffer, _ in
            guard gate.active else { return }
            let ratio = outFormat.sampleRate / inFormat.sampleRate
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16) else { return }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buffer
            }
            guard let ch = out.floatChannelData?[0] else { return }
            let n = Int(out.frameLength)
            let open = gate.pass(samples: ch, count: n)
            let changed = gate.changed(open)
            uplink.push(ch, count: n, open: open)
            if !open && changed { uplink.flush() }
            if changed { report(open) }
        }
    }

    /// Le casque se connecte, un appel arrive… : iOS arrête le moteur audio, on le relance.
    private func observeAudio() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAudio() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .ended
            MainActor.assumeIsolated { if ended { self?.restartAudio() } }
        })
    }

    private func restartAudio() {
        guard joined else { return }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine.stop()
        configureSession(voice: talking)
        if talking { installTapIfNeeded() }
        if !engine.isRunning { try? engine.start() }
        for p in players.values { p.play() }
    }

    /// Un lecteur par membre : deux personnes qui parlent en même temps sont mixées, pas mises bout à bout.
    private func play(_ p: VoicePacket, from id: UUID) {
        let samples = p.audio
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        let dst = buf.floatChannelData![0]
        for (i, b) in samples.enumerated() { dst[i] = MuLaw.decode(b) }

        let player: AVAudioPlayerNode
        if let existing = players[id] { player = existing } else {
            player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            players[id] = player
        }
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
        // Début de phrase : 120 ms de marge pour absorber les irrégularités du réseau.
        let now = Date()
        if now.timeIntervalSince(lastAudio[id] ?? .distantPast) > 0.5,
           let pad = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1920) {
            pad.frameLength = 1920
            memset(pad.floatChannelData![0], 0, 1920 * MemoryLayout<Float>.size)
            player.scheduleBuffer(pad)
        }
        lastAudio[id] = now
        player.scheduleBuffer(buf)

        speaker = members.first(where: { $0.id == id })?.name ?? p.name
        speakerClear?.cancel()
        speakerClear = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { self?.speaker = nil }
        }
    }

    fileprivate func localPeersChanged() {
        sendHello()
        if session?.connectedPeers.isEmpty ?? true {
            for i in members.indices { members[i].lastLocal = nil }
        }
    }

    fileprivate func receivedLocal(_ data: Data) {
        guard let p = VoicePacket(data) else { return }
        incoming(p, local: true)
    }
}

// MARK: - Paquet voix

/// [type][émetteur 16 o][longueur du nom][nom][numéro 2 o][voix µ-law 16 kHz]
struct VoicePacket: Sendable {
    enum Kind: UInt8 { case audio = 1, hello = 2 }
    var kind: Kind
    var sender: UUID
    var name: String
    var seq: UInt16
    var audio: [UInt8]

    init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 20, let k = Kind(rawValue: b[0]) else { return nil }
        kind = k
        sender = UUID(uuid: (b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15], b[16]))
        let nl = Int(b[17])
        guard b.count >= 18 + nl + 2 else { return nil }
        name = String(decoding: b[18..<(18 + nl)], as: UTF8.self)
        seq = UInt16(b[18 + nl]) << 8 | UInt16(b[19 + nl])
        audio = Array(b[(20 + nl)...])
    }

    static func header(kind: Kind, id: UUID, name: String) -> Data {
        var d = Data([kind.rawValue])
        withUnsafeBytes(of: id.uuid) { d.append(contentsOf: $0) }
        let n = Array(name.utf8.prefix(40))
        d.append(UInt8(n.count))
        d.append(contentsOf: n)
        return d
    }
}

/// Compression G.711 µ-law : 8 bits par échantillon, qualité téléphone HD à 16 kHz (128 kbit/s).
enum MuLaw {
    static func encode(_ x: Float) -> UInt8 {
        var s = Int32(max(-1, min(1, x)) * 32767)
        let sign: Int32 = s < 0 ? 0x80 : 0
        if s < 0 { s = -s }
        s = min(s + 0x84, 32635 + 0x84)
        var exp: Int32 = 7
        var mask: Int32 = 0x4000
        while exp > 0 && (s & mask) == 0 { exp -= 1; mask >>= 1 }
        let mant = (s >> (exp + 3)) & 0x0F
        return ~UInt8(truncatingIfNeeded: sign | (exp << 4) | mant)
    }

    private static let table: [Float] = (0...255).map { i in
        let u = ~UInt8(i)
        let sign = u & 0x80, exp = Int32((u >> 4) & 0x07), mant = Int32(u & 0x0F)
        let mag = ((mant << 3) + 0x84) << exp - 0x84
        return Float(sign != 0 ? -mag : mag) / 32768
    }

    static func decode(_ b: UInt8) -> Float { table[Int(b)] }
}

// MARK: - Envoi (fil audio)

/// Regroupe la voix en paquets de 60 ms et l’envoie en direct et/ou par internet (chiffrée).
final class VoiceUplink: @unchecked Sendable {
    private let lock = NSLock()
    private weak var local: MCSession?
    private var mqtt: MQTTClient?
    private var topic: String?
    private var key: SymmetricKey?
    private var audioHeader = Data()
    private var helloHeader = Data()
    private var pending: [UInt8] = []
    private var preroll: [UInt8] = []
    private static let prerollMax = 4000                         // 250 ms à 16 kHz
    private var seq: UInt16 = 0
    private static let chunk = 960                                // 60 ms à 16 kHz

    func setIdentity(id: UUID, name: String) {
        lock.lock()
        audioHeader = VoicePacket.header(kind: .audio, id: id, name: name)
        helloHeader = VoicePacket.header(kind: .hello, id: id, name: name)
        lock.unlock()
    }
    func setLocal(_ s: MCSession?) { lock.lock(); local = s; lock.unlock() }
    func setNet(_ c: MQTTClient?, topic: String?, key: SymmetricKey?) {
        lock.lock(); mqtt = c; self.topic = topic; self.key = key; lock.unlock()
    }

    /// `open` faux : la voix est gardée 250 ms en pré-écoute ; quand la détection s’ouvre,
    /// cette pré-écoute part en premier (le début du premier mot n’est pas coupé).
    func push(_ samples: UnsafePointer<Float>, count: Int, open: Bool) {
        lock.lock()
        guard open else {
            for i in 0..<count { preroll.append(MuLaw.encode(samples[i])) }
            if preroll.count > Self.prerollMax { preroll.removeFirst(preroll.count - Self.prerollMax) }
            lock.unlock()
            return
        }
        if pending.isEmpty, !preroll.isEmpty { pending = preroll; preroll.removeAll() }
        for i in 0..<count { pending.append(MuLaw.encode(samples[i])) }
        var out: [[UInt8]] = []
        while pending.count >= Self.chunk {
            out.append(Array(pending.prefix(Self.chunk)))
            pending.removeFirst(Self.chunk)
        }
        lock.unlock()
        for c in out { send(.audio, c) }
    }

    /// Fin de phrase : envoie le reste.
    func flush() {
        lock.lock(); let rest = pending; pending.removeAll(); lock.unlock()
        if !rest.isEmpty { send(.audio, rest) }
    }

    func sendHello() { send(.hello, []) }

    private func send(_ kind: VoicePacket.Kind, _ audio: [UInt8]) {
        lock.lock()
        var packet = kind == .audio ? audioHeader : helloHeader
        let session = local, mqtt = mqtt, topic = topic, key = key
        seq &+= 1
        let n = seq
        lock.unlock()
        guard packet.count > 17 else { return }
        packet.append(contentsOf: [UInt8(n >> 8), UInt8(n & 0xFF)])
        packet.append(contentsOf: audio)
        if let session, !session.connectedPeers.isEmpty {
            try? session.send(packet, toPeers: session.connectedPeers, with: kind == .audio ? .unreliable : .reliable)
        }
        if let mqtt, let topic, let key, let sealed = try? ChaChaPoly.seal(packet, using: key).combined {
            mqtt.publish(topic, sealed)
        }
    }
}

/// Détection de voix : laisse passer le son au-dessus du bruit de fond, avec un maintien de 0,6 s
/// pour ne pas couper la fin des mots. Utilisée sur le fil audio temps réel.
final class VoiceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var _force = false
    private var _active = false
    private var noise: Float = 0.01
    private var hold = 0
    private var attack = 0
    private var hpPrevIn: Float = 0
    private var hpPrevOut: Float = 0
    private var _sensitivity: Float = 0.6

    var sensitivity: Float {
        get { lock.lock(); defer { lock.unlock() }; return _sensitivity }
        set { lock.lock(); _sensitivity = max(0, min(1, newValue)); lock.unlock() }
    }
    private var lastOpen = false

    /// Bouton maintenu : tout passe, sans seuil.
    var force: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _force }
        set { lock.lock(); _force = newValue; lock.unlock() }
    }
    /// Micro en service (bouton ou micro ouvert).
    var active: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _active }
        set { lock.lock(); _active = newValue; lock.unlock() }
    }

    /// Vrai quand l’état ouvert/fermé vient de changer.
    func changed(_ open: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let c = open != lastOpen
        lastOpen = open
        return c
    }

    func pass(samples: UnsafePointer<Float>, count: Int) -> Bool {
        guard count > 0 else { return false }
        lock.lock(); defer { lock.unlock() }
        if _force { return true }
        // Passe-haut ≈ 300 Hz : le grondement du vent et du moteur est sous la voix.
        var sum: Float = 0
        let a: Float = 0.89
        for i in 0..<count {
            let x = samples[i]
            let y = a * (hpPrevOut + x - hpPrevIn)
            hpPrevIn = x; hpPrevOut = y
            sum += y * y
        }
        let rms = (sum / Float(count)).squareRoot()
        // Bruit de fond suivi lentement (vent, circulation).
        noise = rms < noise ? noise * 0.9 + rms * 0.1 : noise * 0.995 + rms * 0.005
        let factor = 4.5 - 2.7 * _sensitivity                  // 4,5× (peu sensible) à 1,8× (très sensible)
        let floor = 0.03 - 0.022 * _sensitivity
        if rms > max(floor, noise * factor) {
            attack += 1
            if attack >= 2 || hold > 0 { hold = 12 }           // ≈ 0,7 s de maintien après la dernière syllabe
        } else {
            attack = 0
            if hold > 0 { hold -= 1 }
        }
        return hold > 0
    }
}

extension IntercomService: MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in localPeersChanged() }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in receivedLocal(data) }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in invitationHandler(self.session != nil, self.session) }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard let session = self.session, !session.connectedPeers.contains(peerID) else { return }
            // Même canal seulement, et un seul des deux téléphones invite (le plus petit identifiant).
            guard info?["ch"] == Self.channelTag(self.channel) else { return }
            if let other = info?["id"], other <= Self.deviceID.uuidString { return }
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 15)
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in localPeersChanged() }
    }
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
}

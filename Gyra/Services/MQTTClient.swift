import Foundation
import Network

/// Réglages du serveur MQTT de l’intercom (menu atelier). Gardés à part des réglages principaux.
struct MQTTConfig: Codable, Equatable {
    var host = "broker.emqx.io"
    var port: UInt16 = 8883
    var tls = true
    var username = ""
    var password = ""

    private static let key = "gyra.mqtt"
    /// Le mot de passe est rangé dans le trousseau, jamais en clair dans les réglages.
    static var current: MQTTConfig {
        get {
            guard let d = SharedStore.defaults.data(forKey: key), var c = try? JSONDecoder().decode(MQTTConfig.self, from: d) else { return MQTTConfig() }
            if !c.password.isEmpty {
                // Anciennes versions : mot de passe enregistré en clair, on le déplace dans le trousseau.
                Keychain.mqttPassword = c.password
                current = c
            }
            c.password = Keychain.mqttPassword ?? ""
            return c
        }
        set {
            Keychain.mqttPassword = newValue.password
            var plain = newValue
            plain.password = ""
            if let d = try? JSONEncoder().encode(plain) { SharedStore.defaults.set(d, forKey: key) }
        }
    }
}

/// Client MQTT 3.1.1 minimal (QoS 0) sur Network.framework : connexion TLS, abonnement, publication,
/// ping et reconnexion automatique. Suffisant pour la voix : un paquet perdu vaut mieux qu’un paquet en retard.
final class MQTTClient: @unchecked Sendable {
    enum State: Equatable { case offline, connecting, online }
    typealias Handler = @Sendable (String, Data) -> Void

    /// Une seule connexion pour toute l’appli (intercom, suivi, club, anti-vol, flotte).
    static let shared = MQTTClient(clientID: String(UUID().uuidString.prefix(12)))

    private var stateListeners: [UUID: @Sendable (State) -> Void] = [:]
    private var handlers: [String: Handler] = [:]

    private let queue = DispatchQueue(label: "gyra.mqtt")
    private var connection: NWConnection?
    private var config = MQTTConfig()
    private let clientID: String
    private var subscriptions: Set<String> = []
    private var inbox = Data()
    private var ping: DispatchSourceTimer?
    private var wanted = false
    private var retry = 1.0
    private var packetID: UInt16 = 1
    private(set) var state: State = .offline {
        didSet { if state != oldValue { for l in stateListeners.values { l(state) } } }
    }

    /// Suit l’état de la connexion (appelé tout de suite avec l’état actuel).
    @discardableResult
    func observeState(_ l: @escaping @Sendable (State) -> Void) -> UUID {
        let id = UUID()
        queue.async { self.stateListeners[id] = l; l(self.state) }
        return id
    }

    init(clientID: String) {
        self.clientID = String(("gyra-" + clientID).prefix(23))
    }

    // MARK: API

    func connect(_ config: MQTTConfig) {
        queue.async {
            // Déjà connecté (ou en cours) au même serveur : rien à faire.
            if self.wanted, self.config == config, self.connection != nil { return }
            self.config = config
            self.wanted = true
            self.retry = 1
            self.open()
        }
    }

    func disconnect() {
        queue.async {
            self.wanted = false
            if self.state == .online { self.write(Data([0xE0, 0x00])) }
            self.close()
        }
    }

    /// Abonnement avec jokers MQTT (+ et #). Les messages qui correspondent sont envoyés au `handler`.
    func subscribe(_ topic: String, handler: @escaping Handler) {
        queue.async {
            self.handlers[topic] = handler
            self.subscriptions.insert(topic)
            if self.state == .online { self.sendSubscribe(topic) }
        }
    }

    func unsubscribe(_ topic: String) {
        queue.async {
            self.subscriptions.remove(topic)
            self.handlers[topic] = nil
            guard self.state == .online else { return }
            var body = self.nextID()
            body.append(Self.string(topic))
            self.write(Self.packet(0xA2, body))
        }
    }

    /// Publication QoS 0. Appelable depuis n’importe quel fil (fil audio compris).
    /// `retain` : le serveur garde le dernier message du sujet et le donne à chaque nouvel abonné
    /// (sert de petite base de données : classement, sorties, prises, dangers…). Charge vide + retain = effacer.
    func publish(_ topic: String, _ payload: Data, retain: Bool = false) {
        queue.async {
            guard self.state == .online else {
                // Hors ligne : les messages conservés partiront à la reconnexion.
                if retain { self.outbox[topic] = payload }
                return
            }
            self.sendPublish(topic, payload, retain: retain)
        }
    }

    private var outbox: [String: Data] = [:]

    private func sendPublish(_ topic: String, _ payload: Data, retain: Bool) {
        var body = Self.string(topic)
        body.append(payload)
        write(Self.packet(retain ? 0x31 : 0x30, body))
    }

    /// Correspondance d’un sujet avec un filtre MQTT (+ = un niveau, # = la suite).
    static func matches(_ filter: String, _ topic: String) -> Bool {
        let f = filter.split(separator: "/", omittingEmptySubsequences: false)
        let t = topic.split(separator: "/", omittingEmptySubsequences: false)
        for (i, part) in f.enumerated() {
            if part == "#" { return true }
            guard i < t.count else { return false }
            if part != "+" && part != t[i] { return false }
        }
        return f.count == t.count
    }

    // MARK: Connexion

    private func open() {
        close()
        guard wanted, !config.host.isEmpty, let port = NWEndpoint.Port(rawValue: config.port) else { return }
        state = .connecting
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        let params = config.tls ? NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp) : NWParameters(tls: nil, tcp: tcp)
        let c = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: params)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c, c === self.connection else { return }
            switch st {
            case .ready:
                self.inbox.removeAll()
                self.sendConnect()
                self.receive(on: c)
            case .failed, .cancelled:
                self.scheduleReconnect()
            case .waiting:
                // Pas de réseau : Network.framework réessaie tout seul quand il revient.
                self.state = .connecting
            default: break
            }
        }
        c.betterPathUpdateHandler = { [weak self] better in
            if better { self?.queue.async { self?.open() } }
        }
        c.start(queue: queue)
    }

    private func close() {
        ping?.cancel(); ping = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        if state != .offline { state = .offline }
    }

    private func scheduleReconnect() {
        close()
        guard wanted else { return }
        let delay = retry
        retry = min(30, retry * 2)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.wanted, self.connection == nil else { return }
            self.open()
        }
    }

    private func write(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: Paquets

    private func sendConnect() {
        var flags: UInt8 = 0x02                                   // session propre
        if !config.username.isEmpty { flags |= 0x80 }
        if !config.password.isEmpty { flags |= 0x40 }
        var body = Self.string("MQTT")
        body.append(contentsOf: [0x04, flags, 0x00, 30])           // MQTT 3.1.1, maintien 30 s
        body.append(Self.string(clientID))
        if !config.username.isEmpty { body.append(Self.string(config.username)) }
        if !config.password.isEmpty { body.append(Self.string(config.password)) }
        write(Self.packet(0x10, body))
    }

    private func sendSubscribe(_ topic: String) {
        var body = nextID()
        body.append(Self.string(topic))
        body.append(0x00)                                          // QoS 0
        write(Self.packet(0x82, body))
    }

    private func nextID() -> Data {
        packetID = packetID == .max ? 1 : packetID + 1
        return Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)])
    }

    private func startPing() {
        ping?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 20, repeating: 20)
        t.setEventHandler { [weak self] in self?.write(Data([0xC0, 0x00])) }
        t.resume()
        ping = t
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            if let data, !data.isEmpty {
                self.inbox.append(data)
                self.parse()
            }
            if done || error != nil { self.scheduleReconnect(); return }
            self.receive(on: c)
        }
    }

    private func parse() {
        while true {
            guard inbox.count >= 2 else { return }
            let bytes = [UInt8](inbox.prefix(5))
            // Longueur restante : entier variable de 1 à 4 octets.
            var length = 0, multiplier = 1, i = 1
            var complete = false
            while i < bytes.count {
                let b = bytes[i]
                length += Int(b & 0x7F) * multiplier
                multiplier *= 128
                i += 1
                if b & 0x80 == 0 { complete = true; break }
            }
            guard complete else {
                if bytes.count >= 5 { inbox.removeAll() }          // trame illisible : on repart de zéro
                return
            }
            guard inbox.count >= i + length else { return }
            let type = bytes[0] >> 4
            let body = Data(inbox[inbox.startIndex + i ..< inbox.startIndex + i + length])
            inbox.removeFirst(i + length)
            handle(type: type, flags: bytes[0] & 0x0F, body: body)
        }
    }

    private func handle(type: UInt8, flags: UInt8, body: Data) {
        let b = [UInt8](body)
        switch type {
        case 2:                                                    // CONNACK
            guard b.count >= 2, b[1] == 0 else { scheduleReconnect(); return }
            retry = 1
            state = .online
            for t in subscriptions { sendSubscribe(t) }
            for (t, d) in outbox { sendPublish(t, d, retain: true) }
            outbox.removeAll()
            startPing()
        case 3:                                                    // PUBLISH
            guard b.count >= 2 else { return }
            let tl = Int(b[0]) << 8 | Int(b[1])
            var start = 2 + tl
            guard b.count >= start else { return }
            let topic = String(decoding: b[2..<start], as: UTF8.self)
            if (flags >> 1) & 0x03 > 0 { start += 2 }               // identifiant de paquet (QoS 1/2)
            guard b.count >= start else { return }
            let payload = Data(b[start...])
            for (filter, h) in handlers where Self.matches(filter, topic) { h(topic, payload) }
        default:                                                   // SUBACK, PINGRESP, UNSUBACK
            break
        }
    }

    private static func string(_ s: String) -> Data {
        let u = Array(s.utf8)
        return Data([UInt8(u.count >> 8), UInt8(u.count & 0xFF)] + u)
    }

    private static func packet(_ header: UInt8, _ body: Data) -> Data {
        var out = Data([header])
        var n = body.count
        repeat {
            var byte = UInt8(n % 128)
            n /= 128
            if n > 0 { byte |= 0x80 }
            out.append(byte)
        } while n > 0
        out.append(body)
        return out
    }
}

import CryptoKit
import Foundation
import Observation

/// Assistance à distance, toujours à la demande du propriétaire :
/// 1. le client ouvre une session dans l’appli et reçoit un code (8 caractères, valable 30 min) ;
/// 2. il donne ce code à son atelier, qui le saisit dans le menu caché ;
/// 3. l’état de la roue (batterie, cellules, erreurs, boîte noire) part vers l’atelier, et l’atelier peut
///    envoyer « brider définitivement ». Tout passe par MQTT, chiffré et authentifié de bout en bout
///    (HPKE mode « auth ») : seul cet atelier peut lire, et seul lui peut commander.
/// Le client voit la session en cours et l’arrête quand il veut.

// MARK: - Messages

struct AssistIncident: Codable, Identifiable {
    var id: Date { date }
    var date: Date
    var cause: String
    var speed: Double
    var pwm: Double
    var g: Double
    /// Boîte noire sous-échantillonnée : [vitesse, PWM, accélération], ~2 points par seconde.
    var window: [[Double]]?
}

struct AssistState: Codable {
    var date: Date
    var name: String
    var wheel: String
    var serial: String
    var brand: String
    var connected: Bool
    var battery: Double
    var voltage: Double
    var cells: Int
    var cellMin: Double?
    var cellMax: Double?
    var temperature: Double
    var odometer: Double
    var healthPct: Double
    var resistance: Double
    var errorCode: String?
    var locked: Bool
    var lockLimit: Double?
    var lockDate: Date?
    var reportedLimit: Double?
    var unlockAttempts: Int
    var incidents: [AssistIncident]
    var appBuild: Int
}

struct AssistCommand: Codable {
    enum Kind: String, Codable { case lock, refresh, blackbox, end }
    var id: UUID
    var kind: Kind
    var limit: Double?
    var workshop: String
    var date: Date
}

enum AssistCrypto {
    static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    static let info = Data("gyra-assist-v1".utf8)

    static func topic(_ code: String, _ leaf: String) -> String {
        let h = Data(SHA256.hash(data: Data(("gyra-assist:" + code).utf8))).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "gyra/v1/assist/\(h)/\(leaf)"
    }

    /// Chiffré pour `to`, authentifié par `from` : le destinataire sait qui l’a envoyé.
    static func seal<T: Encodable>(_ value: T, to: Curve25519.KeyAgreement.PublicKey, from: Curve25519.KeyAgreement.PrivateKey) -> Data? {
        guard let plain = try? JSONEncoder().encode(value),
              var s = try? HPKE.Sender(recipientKey: to, ciphersuite: suite, info: info, authenticatedBy: from),
              let ct = try? s.seal(plain) else { return nil }
        return s.encapsulatedKey + ct
    }

    static func open<T: Decodable>(_ data: Data, as: T.Type, with key: Curve25519.KeyAgreement.PrivateKey,
                                   from sender: Curve25519.KeyAgreement.PublicKey) -> T? {
        guard data.count > 32,
              var r = try? HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info,
                                          encapsulatedKey: Data(data.prefix(32)), authenticatedBy: sender),
              let plain = try? r.open(Data(data.dropFirst(32))) else { return nil }
        return try? JSONDecoder().decode(T.self, from: plain)
    }

    static func pub(_ b64: String?) -> Curve25519.KeyAgreement.PublicKey? {
        guard let b64, let d = Data(base64Encoded: b64) else { return nil }
        return try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: d)
    }
}

private let assistBase = URL(string: "https://gyrocare.be/api/gyra/assist")!

private func assistPost(_ path: String, _ body: [String: String]) async -> (Data, Int)? {
    var req = URLRequest(url: assistBase.appendingPathComponent(path), timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    guard let (d, r) = try? await URLSession.shared.data(for: req) else { return nil }
    return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
}

// MARK: - Côté client

@MainActor
@Observable
final class AssistService {
    enum Phase: Equatable { case off, opening, waiting, active(String), failed(String) }

    private(set) var phase: Phase = .off
    private(set) var code: String?
    private(set) var expires: Date?
    private(set) var lastSent: Date?
    /// Dernière commande appliquée (affichée au client).
    private(set) var lastAction: String?

    /// L’appli fournit l’état de la roue (avec ou sans boîte noire complète) et applique le bridage.
    @ObservationIgnored var stateProvider: ((Bool) -> AssistState?)?
    @ObservationIgnored var onLock: ((Double, String) -> Void)?

    @ObservationIgnored private var key = Curve25519.KeyAgreement.PrivateKey()
    @ObservationIgnored private var workshopKey: Curve25519.KeyAgreement.PublicKey?
    @ObservationIgnored private var workshopName = ""
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var seen: Set<UUID> = []
    @ObservationIgnored private let mqtt = MQTTClient.shared

    var isOn: Bool { phase != .off && !(phase.isFailed) }

    func start(name: String, wheel: String) {
        stop()
        key = Curve25519.KeyAgreement.PrivateKey()
        phase = .opening
        Task {
            let body = ["pub": key.publicKey.rawRepresentation.base64EncodedString(), "name": name, "wheel": wheel]
            guard let (d, status) = await assistPost("open", body), status == 200,
                  let r = try? JSONDecoder().decode(OpenResponse.self, from: d) else {
                phase = .failed(L("as.failOpen")); return
            }
            code = r.code
            expires = Date(timeIntervalSince1970: r.expires)
            phase = .waiting
            mqtt.connect(MQTTConfig.current)
            loop = Task { [weak self] in await self?.run() }
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        if let code {
            mqtt.unsubscribe(AssistCrypto.topic(code, "cmd"))
            // On efface l’état conservé sur le serveur MQTT.
            mqtt.publish(AssistCrypto.topic(code, "state"), Data(), retain: true)
            Task { _ = await assistPost("\(code)/close", [:]) }
        }
        code = nil; expires = nil; workshopKey = nil; lastSent = nil
        phase = .off
    }

    private struct OpenResponse: Decodable { var code: String; var expires: Double }
    private struct Status: Decodable { var claimed: Bool; var workshopPub: String?; var workshopName: String?; var expires: Double; var closed: Bool }

    private func run() async {
        // 1. Attendre que l’atelier saisisse le code.
        while !Task.isCancelled, let code, workshopKey == nil {
            if let (d, _) = try? await URLSession.shared.data(from: assistBase.appendingPathComponent("\(code)/status")),
               let s = try? JSONDecoder().decode(Status.self, from: d) {
                if s.closed { phase = .failed(L("as.expired")); return }
                if s.claimed, let pub = AssistCrypto.pub(s.workshopPub) {
                    workshopKey = pub
                    workshopName = s.workshopName ?? L("as.workshop")
                    expires = Date(timeIntervalSince1970: s.expires)
                    phase = .active(workshopName)
                    listen(code: code, workshop: pub)
                    Notifier.post(L("as.connectedT"), L("as.connectedB", ["w": workshopName]))
                    break
                }
            }
            try? await Task.sleep(for: .seconds(3))
        }
        // 2. Partager l’état toutes les 15 s tant que la session est ouverte.
        while !Task.isCancelled, code != nil {
            if let e = expires, Date() > e { stop(); phase = .failed(L("as.expired")); return }
            send(blackbox: false)
            try? await Task.sleep(for: .seconds(15))
        }
    }

    private func listen(code: String, workshop: Curve25519.KeyAgreement.PublicKey) {
        let k = key
        mqtt.subscribe(AssistCrypto.topic(code, "cmd")) { [weak self] _, payload in
            guard let cmd = AssistCrypto.open(payload, as: AssistCommand.self, with: k, from: workshop) else { return }
            Task { @MainActor [weak self] in self?.handle(cmd) }
        }
    }

    private func handle(_ c: AssistCommand) {
        // Une commande ne s’applique qu’une fois, et pas si elle est trop ancienne.
        guard !seen.contains(c.id), Date().timeIntervalSince(c.date) < 1800 else { return }
        seen.insert(c.id)
        switch c.kind {
        case .lock:
            onLock?(min(25, c.limit ?? 25), c.workshop)
            lastAction = "Bridage non confirmé par le contrôleur"
            send(blackbox: false)
        case .refresh: send(blackbox: false)
        case .blackbox:
            lastAction = L("as.didBox", ["w": c.workshop])
            send(blackbox: true)
        case .end:
            stop()
            lastAction = L("as.ended", ["w": c.workshop])
        }
    }

    private func send(blackbox: Bool) {
        guard let code, let w = workshopKey, let state = stateProvider?(blackbox),
              let sealed = AssistCrypto.seal(state, to: w, from: key) else { return }
        mqtt.publish(AssistCrypto.topic(code, "state"), sealed, retain: true)
        lastSent = .now
    }
}

extension AssistService.Phase {
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

// MARK: - Côté atelier (menu caché)

@MainActor
@Observable
final class WorkshopAssist {
    struct Session: Identifiable {
        var id: String { code }
        var code: String
        var name: String
        var wheel: String
        var clientKey: Curve25519.KeyAgreement.PublicKey
        var state: AssistState?
        var updated: Date?
    }

    private(set) var sessions: [Session] = []
    private(set) var busy = false
    @ObservationIgnored private let mqtt = MQTTClient.shared

    static var workshopName: String {
        get { SharedStore.defaults.string(forKey: "gyra.workshopName") ?? "Atelier" }
        set { SharedStore.defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "gyra.workshopName") }
    }

    private var myKey: Curve25519.KeyAgreement.PrivateKey { FleetKeys.workshopKey ?? FleetKeys.makeWorkshopKey() }

    private struct Claim: Decodable { var code: String; var clientPub: String; var name: String; var wheel: String; var message: String? }

    /// Renvoie un message d’erreur, ou nil si la session est ouverte.
    func claim(_ raw: String) async -> String? {
        let code = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard code.count == 8 else { return L("as.badCode") }
        if sessions.contains(where: { $0.code == code }) { return nil }
        busy = true
        defer { busy = false }
        let key = myKey
        guard let (d, status) = await assistPost("claim", ["code": code, "workshopPub": key.publicKey.rawRepresentation.base64EncodedString(),
                                                            "workshopName": Self.workshopName]) else { return L("up.offline") }
        struct Err: Decodable { var message: String? }
        guard status == 200, let c = try? JSONDecoder().decode(Claim.self, from: d), let client = AssistCrypto.pub(c.clientPub) else {
            return (try? JSONDecoder().decode(Err.self, from: d))?.message ?? L("as.badCode")
        }
        sessions.append(Session(code: code, name: c.name, wheel: c.wheel, clientKey: client))
        mqtt.connect(MQTTConfig.current)
        mqtt.subscribe(AssistCrypto.topic(code, "state")) { [weak self] _, payload in
            guard !payload.isEmpty, let s = AssistCrypto.open(payload, as: AssistState.self, with: key, from: client) else { return }
            Task { @MainActor [weak self] in
                guard let self, let i = self.sessions.firstIndex(where: { $0.code == code }) else { return }
                // Garder la boîte noire déjà reçue si ce nouvel état ne la contient pas.
                var st = s
                if st.incidents.allSatisfy({ $0.window == nil }), let old = self.sessions[i].state?.incidents, old.contains(where: { $0.window != nil }) {
                    st.incidents = old
                }
                self.sessions[i].state = st
                self.sessions[i].updated = .now
            }
        }
        send(.refresh, to: code)
        return nil
    }

    func send(_ kind: AssistCommand.Kind, to code: String, limit: Double? = nil) {
        guard let s = sessions.first(where: { $0.code == code }) else { return }
        let cmd = AssistCommand(id: UUID(), kind: kind, limit: limit, workshop: Self.workshopName, date: .now)
        guard let sealed = AssistCrypto.seal(cmd, to: s.clientKey, from: myKey) else { return }
        mqtt.publish(AssistCrypto.topic(code, "cmd"), sealed, retain: true)
        // « Fin » reste conservé sur le serveur pour que le client la reçoive même s’il est hors ligne.
        if kind == .end { close(code, clearCommand: false) }
    }

    func close(_ code: String, clearCommand: Bool = true) {
        mqtt.unsubscribe(AssistCrypto.topic(code, "state"))
        if clearCommand { mqtt.publish(AssistCrypto.topic(code, "cmd"), Data(), retain: true) }
        sessions.removeAll { $0.code == code }
    }
}

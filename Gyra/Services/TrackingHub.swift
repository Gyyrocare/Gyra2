import CoreLocation
import CryptoKit
import Foundation
import Observation

/// Toutes les fonctions de suivi passent par MQTT (même serveur et même connexion que l’intercom) :
///
/// | Fonction | Sujet | Conservé | Chiffrement |
/// |---|---|---|---|
/// | Position en direct, sortie de groupe | gyra/v1/g/<canal>/pos/<id> | oui (filtré à 2 min) | clé du canal |
/// | Classement du club | gyra/v1/c/<club>/stats/<id> | oui | — (pseudo, km du mois) |
/// | Sorties organisées | gyra/v1/c/<club>/rides/<sortie>[/p/<id>] | oui | — |
/// | Prises du club | gyra/v1/c/<club>/sockets/<id> | oui | — |
/// | Carte des dangers | gyra/v1/hz/<id> | oui (7 jours) | — |
/// | Anti-vol | gyra/v1/theft/<roue>[/seen] | oui | HPKE vers le propriétaire |
/// | Flotte atelier | gyra/v1/c/<club>/fleet/<id> | oui | HPKE vers l’atelier |
/// | Comparaison au modèle | dans stats (Wh/km) | oui | — |
@MainActor
@Observable
final class TrackingHub {
    static let club = "gyrocare"
    private static let root = "gyra/v1"

    private(set) var state: MQTTClient.State = .offline
    private(set) var live: [ClubMember] = []
    private(set) var stats: [String: StatsMsg] = [:]
    private(set) var rides: [String: RideMsg] = [:]
    private(set) var participants: [String: [String: ParticipantMsg]] = [:]
    private(set) var sockets: [String: SocketMsg] = [:]
    private(set) var hazards: [String: HazardMsg] = [:]
    private(set) var stolenTags: Set<String> = []
    private(set) var sightings: [SightingMsg] = []
    private(set) var fleetWheels: [String: FleetMsg] = [:]
    private(set) var fleetKeyPublished: Data?

    /// Une alerte arrive (vol repéré…) : l’appli affiche et notifie.
    var onSighting: ((SightingMsg) -> Void)?

    @ObservationIgnored private let mqtt = MQTTClient.shared
    @ObservationIgnored private var positions: [String: PositionMsg] = [:]
    @ObservationIgnored private var groupTopic: String?
    @ObservationIgnored private var ownTheftTag: String?
    @ObservationIgnored private var lastPosition = Date.distantPast
    @ObservationIgnored private var lastFleet = Date.distantPast
    @ObservationIgnored private var lastSightingSent: [String: Date] = [:]
    @ObservationIgnored private var started = false
    /// Compte connecté : son identifiant et sa photo accompagnent la position et les inscriptions.
    @ObservationIgnored var account: (id: String, avatarVer: Int)?
    /// Je mène le groupe : les autres me voient en évidence (couronne) et peuvent me suivre.
    @ObservationIgnored var iLead = false
    /// Mon alerte en cours : la position part toutes les 5 s, même roue déconnectée.
    @ObservationIgnored var myAlert: String?
    /// Un autre membre vient de lancer une alerte (ou de la changer).
    @ObservationIgnored var onGroupAlert: ((ClubMember) -> Void)?

    /// Membres du groupe en alerte en ce moment.
    var groupAlerts: [ClubMember] { live.filter { $0.alert != nil && !$0.isMe } }

    var myID: String { IntercomService.deviceID.uuidString }

    // MARK: Démarrage

    func start(channel: String) {
        guard !started else { return }
        started = true
        mqtt.observeState { [weak self] st in Task { @MainActor [weak self] in self?.state = st } }
        mqtt.connect(MQTTConfig.current)
        let c = "\(Self.root)/c/\(Self.club)"
        listen("\(c)/stats/+") { hub, topic, d in hub.stats[Self.last(topic)] = d.isEmpty ? nil : try? JSONDecoder().decode(StatsMsg.self, from: d) }
        // Sorties et dangers : sur le serveur (compte obligatoire, limites anti-spam), relus toutes les 30 s.
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshServer()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        listen("\(c)/sockets/+") { hub, topic, d in hub.sockets[Self.last(topic)] = d.isEmpty ? nil : try? JSONDecoder().decode(SocketMsg.self, from: d) }
        listen("\(Self.root)/theft/+") { hub, topic, d in
            let tag = Self.last(topic)
            if d.isEmpty { hub.stolenTags.remove(tag) } else { hub.stolenTags.insert(tag) }
        }
        listen("\(c)/fleetkey") { hub, _, d in hub.fleetKeyPublished = d.isEmpty ? nil : d }
        if FleetKeys.workshopKey != nil {
            listen("\(c)/fleet/+") { hub, topic, d in hub.fleetMessage(Self.last(topic), d) }
        }
        setChannel(channel)
    }

    /// Le canal du groupe (le même que l’intercom) : positions chiffrées avec sa clé.
    func setChannel(_ channel: String) {
        if let t = groupTopic { mqtt.unsubscribe(t) }
        positions.removeAll(); live = []
        let key = IntercomService.key(channel)
        let base = IntercomService.topic(channel).replacingOccurrences(of: "gyra/ic/", with: "\(Self.root)/g/")
        groupTopic = "\(base)/pos/+"
        groupKey = key
        groupBase = base
        mqtt.subscribe("\(base)/pos/+") { [weak self] topic, payload in
            guard let box = try? ChaChaPoly.SealedBox(combined: payload),
                  let plain = try? ChaChaPoly.open(box, using: key),
                  let msg = try? JSONDecoder().decode(PositionMsg.self, from: plain) else { return }
            Task { @MainActor [weak self] in self?.positionMessage(msg) }
        }
    }
    @ObservationIgnored private var groupKey: SymmetricKey?
    @ObservationIgnored private var groupBase: String?

    func reconnect() {
        mqtt.disconnect()
        mqtt.connect(MQTTConfig.current)
    }

    private func listen(_ filter: String, _ apply: @escaping @MainActor (TrackingHub, String, Data) -> Void) {
        mqtt.subscribe(filter) { [weak self] topic, payload in
            Task { @MainActor [weak self] in
                guard let self else { return }
                apply(self, topic, payload)
            }
        }
    }

    private static func last(_ topic: String) -> String { String(topic.split(separator: "/").last ?? "") }

    private func put<T: Encodable>(_ topic: String, _ value: T?, retain: Bool = true) {
        let data = value.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        mqtt.publish(topic, data, retain: retain)
    }

    // MARK: Position en direct (groupe)

    /// Appelé à chaque télémétrie : position en temps réel (chaque seconde en roulant ou en alerte, 5 s à l’arrêt).
    func tick(location: CLLocation?, name: String, speed: Double, battery: Double, rangeKm: Double, share: Bool) {
        let share = share || myAlert != nil
        let every: TimeInterval = (myAlert != nil || speed > 2) ? 0.9 : 5
        guard share, let loc = location, Date().timeIntervalSince(lastPosition) >= every,
              let key = groupKey, let base = groupBase else { return }
        lastPosition = .now
        let msg = PositionMsg(id: myID, name: name, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                              speed: speed, battery: battery, rangeKm: rangeKm, date: .now, uid: account?.id, av: account?.avatarVer,
                              alert: myAlert, lead: iLead ? true : nil)
        guard let plain = try? JSONEncoder().encode(msg), let sealed = try? ChaChaPoly.seal(plain, using: key).combined else { return }
        mqtt.publish("\(base)/pos/\(myID)", sealed, retain: true)
        positionMessage(msg)
    }

    /// Envoie la position tout de suite (alerte lancée ou levée).
    func publishNow(location: CLLocation?, name: String, speed: Double, battery: Double, rangeKm: Double) {
        lastPosition = .distantPast
        tick(location: location, name: name, speed: speed, battery: battery, rangeKm: rangeKm, share: true)
    }

    /// Le partage est coupé : on efface sa dernière position conservée (sauf alerte en cours).
    func stopSharing() {
        guard myAlert == nil, let base = groupBase else { return }
        mqtt.publish("\(base)/pos/\(myID)", Data(), retain: true)
    }

    private func positionMessage(_ m: PositionMsg) {
        let previousAlert = positions[m.id]?.alert
        positions[m.id] = m
        let fresh = Date().addingTimeInterval(-120)
        positions = positions.filter { $0.value.date > fresh }
        live = positions.values.sorted { $0.name < $1.name }.map { p in
            ClubMember(id: UUID(uuidString: p.id) ?? UUID(), name: p.name, km: 0, streak: 0, battery: p.battery, rangeKm: p.rangeKm,
                       isMe: p.id == myID, colorIndex: Self.color(p.id),
                       coordinate: .init(latitude: p.lat, longitude: p.lon), userID: p.uid, avatarVer: p.av ?? 0,
                       speed: p.speed, updated: p.date, alert: p.alert, leader: p.lead == true)
        }
        if m.id != myID, let a = m.alert, a != previousAlert, let member = live.first(where: { $0.id.uuidString == m.id }) {
            onGroupAlert?(member)
        }
    }

    static func color(_ id: String) -> Int { Int(id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 8) }

    // MARK: Classement et comparaison au modèle

    func publishStats(name: String, monthKm: Double, streak: Int, trips: Int, model: String, whPerKm: Double?) {
        let msg = StatsMsg(name: name, month: Self.monthKey(.now), km: monthKm, streak: streak, trips: trips,
                           model: model, whPerKm: whPerKm, date: .now)
        put("\(Self.root)/c/\(Self.club)/stats/\(myID)", msg)
        stats[myID] = msg
    }

    /// Classement lu sur gyrocare.be ; si le site ne répond pas, celui reçu par MQTT.
    func refreshLeaderboard(period: String = "month") async -> [ClubMember] {
        let fetched = period == "month" ? await GyraAPI.leaderboard(month: Self.monthKey(.now)) : await GyraAPI.leaderboard(period: period)
        guard let board = fetched, !board.riders.isEmpty else { return period == "month" ? leaderboard : [] }
        return board.riders.map { r in
            ClubMember(id: UUID(uuidString: r.id) ?? UUID(), name: r.name, km: r.km, streak: r.streak, battery: 0, rangeKm: 0,
                       isMe: r.id == myID || r.id == account?.id, colorIndex: Self.color(r.id),
                       userID: (r.account ?? false) || r.avatarVer > 0 ? r.id : nil, avatarVer: r.avatarVer, medals: r.medals ?? 0)
        }
    }

    var leaderboard: [ClubMember] {
        let month = Self.monthKey(.now)
        return stats.filter { $0.value.month == month && $0.value.km > 0 }
            .map { id, s in
                ClubMember(id: UUID(uuidString: id) ?? UUID(), name: s.name, km: s.km, streak: s.streak, battery: 0, rangeKm: 0,
                           isMe: id == myID, colorIndex: Self.color(id))
            }
            .sorted { $0.km > $1.km }
    }

    func modelAverage(model: String) -> Double? {
        let vals = stats.filter { $0.key != myID && $0.value.model == model }.compactMap(\.value.whPerKm).filter { $0 > 0 }
        guard vals.count >= 2 else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }

    static func monthKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)"
    }

    // MARK: Sorties de groupe

    // MARK: Serveur (sorties, dangers)

    struct RideMeta { var club: String; var routeID: String?; var routeName: String?; var routeKm: Double?; var organizer: String?; var locked = false }
    @ObservationIgnored private(set) var rideMeta: [String: RideMeta] = [:]
    /// Auteur de chaque danger (pour pouvoir supprimer le sien ; les modérateurs suppriment tout).
    @ObservationIgnored private(set) var hazardOwner: [String: String] = [:]
    /// Qui a signalé chaque danger (pseudo, photo).
    @ObservationIgnored private(set) var hazardAuthor: [String: (name: String, avatarVer: Int)] = [:]

    private func api(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> (Data, Int)? {
        var req = URLRequest(url: URL(string: "https://gyrocare.be/api/gyra/" + path)!, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let t = Keychain.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard let (d, r) = try? await URLSession.shared.data(for: req) else { return nil }
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func failure(_ r: (Data, Int)?) -> String? {
        guard let r else { return L("up.offline") }
        if r.1 == 200 { return nil }
        if r.1 == 401 { return L("chat.needT") }
        return ((try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any])?["message"] as? String ?? L("acc.fail")
    }

    func refreshServer() async {
        if let (d, c) = await api("GET", "hazards"), c == 200,
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let list = o["hazards"] as? [[String: Any]] {
            var hz: [String: HazardMsg] = [:], own: [String: String] = [:], who: [String: (name: String, avatarVer: Int)] = [:]
            for x in list {
                guard let id = x["id"] as? String, let la = (x["lat"] as? NSNumber)?.doubleValue, let lo = (x["lon"] as? NSNumber)?.doubleValue else { continue }
                hz[id] = HazardMsg(lat: la, lon: lo, kind: x["kind"] as? String ?? "reported",
                                   date: Date(timeIntervalSince1970: (x["created"] as? NSNumber)?.doubleValue ?? 0))
                own[id] = x["userID"] as? String
                who[id] = (x["author"] as? String ?? "?", (x["authorAvatarVer"] as? NSNumber)?.intValue ?? 0)
            }
            hazardAuthor = who; hazardOwner = own
            hazards = hz
        }
        if let (d, c) = await api("GET", "rides"), c == 200,
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let list = o["rides"] as? [[String: Any]] {
            var rs: [String: RideMsg] = [:], ps: [String: [String: ParticipantMsg]] = [:], meta: [String: RideMeta] = [:]
            for x in list {
                guard let id = x["id"] as? String else { continue }
                let num: (String) -> Double? = { (x[$0] as? NSNumber)?.doubleValue }
                rs[id] = RideMsg(title: x["title"] as? String ?? "", date: Date(timeIntervalSince1970: num("date") ?? 0),
                                 meetingPoint: x["meetingPoint"] as? String ?? "", organizerID: x["organizerID"] as? String ?? "",
                                 lat: num("lat"), lon: num("lon"))
                meta[id] = RideMeta(club: x["club"] as? String ?? Self.club, routeID: x["routeID"] as? String,
                                    routeName: x["routeName"] as? String, routeKm: num("routeKm"), organizer: x["organizer"] as? String,
                                    locked: (x["locked"] as? NSNumber)?.boolValue ?? false)
                var pp: [String: ParticipantMsg] = [:]
                for p in x["participants"] as? [[String: Any]] ?? [] {
                    guard let pid = p["id"] as? String else { continue }
                    pp[pid] = ParticipantMsg(name: p["name"] as? String ?? "", battery: (p["battery"] as? NSNumber)?.doubleValue ?? 0,
                                             rangeKm: (p["rangeKm"] as? NSNumber)?.doubleValue ?? 0, uid: pid,
                                             av: (p["avatarVer"] as? NSNumber)?.intValue,
                                             eta: (p["eta"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
                }
                ps[id] = pp
            }
            rides = rs; participants = ps; rideMeta = meta
        }
    }

    var upcomingRides: [GroupRide] {
        // Une sortie reste visible 8 h après le départ : un retardataire peut encore la rejoindre en route.
        let cutoff = Date().addingTimeInterval(-8 * 3600)
        let me = account?.id
        return rides.filter { $0.value.date > cutoff }.map { id, r in
            let ps = (participants[id] ?? [:]).map { pid, p in
                ClubMember(id: UUID(uuidString: pid) ?? UUID(), name: p.name, km: 0, streak: 0, battery: p.battery, rangeKm: p.rangeKm,
                           isMe: pid == me, colorIndex: Self.color(pid), userID: pid, avatarVer: p.av ?? 0, eta: p.eta)
            }.sorted { $0.name < $1.name }
            let m = rideMeta[id]
            return GroupRide(id: UUID(uuidString: id) ?? UUID(), title: r.title, date: r.date, meetingPoint: r.meetingPoint, participants: ps,
                             organizer: r.organizerID == me,
                             coordinate: r.lat.flatMap { la in r.lon.map { CLLocationCoordinate2D(latitude: la, longitude: $0) } },
                             club: m?.club ?? Self.club, routeID: m?.routeID, routeName: m?.routeName, routeKm: m?.routeKm,
                             locked: m?.locked ?? false)
        }.sorted { $0.date < $1.date }
    }

    /// Renvoie un message d’erreur (pas connecté, limite atteinte…), ou nil si c’est bon.
    func proposeRide(title: String, date: Date, meetingPoint: String, at c: CLLocationCoordinate2D? = nil,
                     club: String = TrackingHub.club, routeID: String? = nil, password: String? = nil) async -> String? {
        var b: [String: Any] = ["title": title, "date": Int(date.timeIntervalSince1970), "meetingPoint": meetingPoint, "club": club]
        if let password, !password.isEmpty { b["password"] = password }
        if let c { b["lat"] = c.latitude; b["lon"] = c.longitude }
        if let routeID { b["routeId"] = routeID }
        let r = await api("POST", "rides", b)
        await refreshServer()
        return failure(r)
    }

    func cancelRide(_ id: UUID) async -> String? {
        let r = await api("DELETE", "rides/\(id.uuidString)")
        await refreshServer()
        return failure(r)
    }

    func setJoined(_ ride: UUID, joined: Bool, name: String, battery: Double, rangeKm: Double, eta: Date? = nil) async -> String? {
        var b: [String: Any] = ["battery": battery, "rangeKm": rangeKm]
        if let eta { b["eta"] = eta.timeIntervalSince1970 }
        let r = await api("POST", "rides/\(ride.uuidString)/\(joined ? "join" : "leave")", b)
        await refreshServer()
        return failure(r)
    }

    /// Entrer dans le groupe en direct d’une sortie (mot de passe si elle est protégée) : renvoie la clé du groupe.
    func joinLive(_ ride: UUID, name: String, battery: Double, rangeKm: Double, password: String?) async -> (key: String?, error: String?, needsPassword: Bool) {
        var b: [String: Any] = ["battery": battery, "rangeKm": rangeKm]
        if let password, !password.isEmpty { b["password"] = password }
        guard let r = await api("POST", "rides/\(ride.uuidString)/join", b) else { return (nil, L("up.offline"), false) }
        let o = (try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any]
        await refreshServer()
        if r.1 == 200, let key = o?["key"] as? String { return (key, nil, false) }
        return (nil, o?["message"] as? String ?? L("acc.fail"), (o?["locked"] as? NSNumber)?.boolValue ?? false)
    }

    func isJoined(_ ride: UUID) -> Bool { account.map { participants[ride.uuidString]?[$0.id] != nil } ?? false }

    // MARK: Prises du club

    func addSocket(name: String, at c: CLLocationCoordinate2D) {
        let id = UUID().uuidString
        let msg = SocketMsg(name: name, lat: c.latitude, lon: c.longitude)
        put("\(Self.root)/c/\(Self.club)/sockets/\(id)", msg)
        sockets[id] = msg
    }

    func removeSocket(_ id: String) {
        put("\(Self.root)/c/\(Self.club)/sockets/\(id)", Optional<SocketMsg>.none)
        sockets[id] = nil
    }

    // MARK: Carte des dangers

    func shareHazard(_ c: CLLocationCoordinate2D, kind: String) async -> String? {
        let r = await api("POST", "hazards", ["lat": c.latitude, "lon": c.longitude, "kind": kind])
        await refreshServer()
        return failure(r)
    }

    /// « Toujours là » : prolonge le signalement pour tout le monde.
    func confirmHazard(_ id: String) async -> String? {
        let r = await api("POST", "hazards/\(id)/confirm")
        await refreshServer()
        return failure(r)
    }

    func deleteHazard(_ id: String) async -> String? {
        let r = await api("DELETE", "hazards/\(id)")
        await refreshServer()
        return failure(r)
    }

    // MARK: Anti-vol

    /// Étiquette d’une roue : empreinte de son nom Bluetooth (le même sur tous les iPhone).
    static func theftTag(_ wheelName: String) -> String {
        Data(SHA256.hash(data: Data(("gyra-theft:" + wheelName.uppercased()).utf8))).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// Déclarer sa roue volée : on publie sa clé publique ; les repérages ne pourront être lus que par toi.
    func reportStolen(wheelName: String, stolen: Bool) {
        let tag = Self.theftTag(wheelName)
        let topic = "\(Self.root)/theft/\(tag)"
        if stolen {
            mqtt.publish(topic, FleetKeys.ownerKey.publicKey.rawRepresentation, retain: true)
            ownTheftTag = tag
            mqtt.subscribe("\(topic)/seen") { [weak self] _, payload in
                guard !payload.isEmpty, let plain = FleetKeys.open(payload, with: FleetKeys.ownerKey),
                      let msg = try? JSONDecoder().decode(SightingMsg.self, from: plain) else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.sightings.insert(msg, at: 0)
                    self.onSighting?(msg)
                }
            }
        } else {
            mqtt.publish(topic, Data(), retain: true)
            mqtt.publish("\(topic)/seen", Data(), retain: true)
            mqtt.unsubscribe("\(topic)/seen")
            ownTheftTag = nil
            sightings = []
        }
    }

    /// Une roue passe à portée Bluetooth : si elle est déclarée volée, on envoie (chiffré pour le propriétaire)
    /// où et quand on l’a croisée. Personne d’autre, ni le serveur, ne peut lire ce repérage.
    func wheelSeen(name: String, rssi: Int, at loc: CLLocation?) {
        let tag = Self.theftTag(name)
        guard stolenTags.contains(tag), tag != ownTheftTag, let loc,
              Date().timeIntervalSince(lastSightingSent[tag] ?? .distantPast) > 120 else { return }
        lastSightingSent[tag] = .now
        let topic = "\(Self.root)/theft/\(tag)"
        // La clé publique du propriétaire est le message conservé du sujet : on la lit une fois.
        // (Le filtre général « theft/+ » reste actif à côté.)
        let once = Once()
        let msg = SightingMsg(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, rssi: rssi, date: .now)
        mqtt.subscribe(topic) { _, payload in
            guard !payload.isEmpty, let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: payload), once.first() else { return }
            if let plain = try? JSONEncoder().encode(msg), let sealed = FleetKeys.seal(plain, to: pub) {
                MQTTClient.shared.publish("\(topic)/seen", sealed, retain: true)
                // Trophée « Gardien » : tu as aidé le réseau anti-vol.
                let d = SharedStore.defaults
                d.set(d.integer(forKey: "gyra.sightingsSent") + 1, forKey: "gyra.sightingsSent")
            }
            MQTTClient.shared.unsubscribe(topic)
        }
    }

    /// Au redémarrage, si la roue est toujours déclarée volée, on se réabonne aux repérages.
    func resumeTheft(wheelName: String, stolen: Bool) {
        if stolen { reportStolen(wheelName: wheelName, stolen: true) }
    }

    // MARK: Flotte atelier (suivi à distance chiffré)

    /// Un envoi flotte est attendu (atelier actif, 5 min écoulées).
    var fleetDue: Bool { fleetKeyPublished != nil && Date().timeIntervalSince(lastFleet) > 300 }

    /// Côté client : état de la roue envoyé (chiffré pour l’atelier) toutes les 5 min quand elle est connectée.
    func publishFleet(customer: String, wheel: String, battery: Double, limit: Double, odometer: Double, unlockAttempts: Int, enabled: Bool) {
        guard enabled, let keyData = fleetKeyPublished, let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: keyData),
              Date().timeIntervalSince(lastFleet) > 300 else { return }
        lastFleet = .now
        let msg = FleetMsg(customer: customer, wheel: wheel, battery: battery, limit: limit, odometer: odometer,
                           unlockAttempts: unlockAttempts, date: .now)
        guard let plain = try? JSONEncoder().encode(msg), let sealed = FleetKeys.seal(plain, to: pub) else { return }
        mqtt.publish("\(Self.root)/c/\(Self.club)/fleet/\(myID)", sealed, retain: true)
    }

    /// Côté atelier : active cet iPhone comme poste atelier (génère la clé, publie la clé publique).
    func enableWorkshopFleet() {
        let key = FleetKeys.workshopKey ?? FleetKeys.makeWorkshopKey()
        mqtt.publish("\(Self.root)/c/\(Self.club)/fleetkey", key.publicKey.rawRepresentation, retain: true)
        fleetKeyPublished = key.publicKey.rawRepresentation
        listen("\(Self.root)/c/\(Self.club)/fleet/+") { hub, topic, d in hub.fleetMessage(Self.last(topic), d) }
    }

    private func fleetMessage(_ id: String, _ d: Data) {
        guard let key = FleetKeys.workshopKey else { return }
        guard !d.isEmpty, let plain = FleetKeys.open(d, with: key), let msg = try? JSONDecoder().decode(FleetMsg.self, from: plain) else {
            fleetWheels[id] = nil; return
        }
        fleetWheels[id] = msg
    }

    var fleet: [FleetWheel] {
        fleetWheels.map { id, f in
            let stale = Date().timeIntervalSince(f.date) > 7 * 86_400
            return FleetWheel(id: UUID(uuidString: id) ?? UUID(), customer: f.customer, wheel: f.wheel, battery: f.battery, limit: f.limit,
                              status: f.unlockAttempts > 0 || f.limit > 25.5 ? "alert" : stale ? "invoice" : "ok", appointment: nil,
                              lastSeen: f.date, odometer: f.odometer)
        }.sorted { $0.customer < $1.customer }
    }
}

// MARK: - Messages

struct PositionMsg: Codable { var id: String; var name: String; var lat: Double; var lon: Double; var speed: Double; var battery: Double; var rangeKm: Double; var date: Date; var uid: String? = nil; var av: Int? = nil; var alert: String? = nil; var lead: Bool? = nil }
struct StatsMsg: Codable { var name: String; var month: String; var km: Double; var streak: Int; var trips: Int; var model: String; var whPerKm: Double?; var date: Date }
struct RideMsg: Codable { var title: String; var date: Date; var meetingPoint: String; var organizerID: String; var lat: Double? = nil; var lon: Double? = nil }
struct ParticipantMsg: Codable { var name: String; var battery: Double; var rangeKm: Double; var uid: String? = nil; var av: Int? = nil; var eta: Date? = nil }
struct SocketMsg: Codable { var name: String; var lat: Double; var lon: Double }
struct HazardMsg: Codable { var lat: Double; var lon: Double; var kind: String; var date: Date }
struct SightingMsg: Codable, Hashable { var lat: Double; var lon: Double; var rssi: Int; var date: Date }
struct FleetMsg: Codable { var customer: String; var wheel: String; var battery: Double; var limit: Double; var odometer: Double; var unlockAttempts: Int; var date: Date }

// MARK: - Clés

/// Chiffrement à clé publique (HPKE, Curve25519 + ChaCha20-Poly1305) : seul le destinataire peut lire.
enum FleetKeys {
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let info = Data("gyra-v1".utf8)

    /// Clé du propriétaire (repérages de sa roue volée).
    static let ownerKey: Curve25519.KeyAgreement.PrivateKey = {
        if let d = SharedStore.defaults.data(forKey: "gyra.ownerKey"), let k = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d) { return k }
        let k = Curve25519.KeyAgreement.PrivateKey()
        SharedStore.defaults.set(k.rawRepresentation, forKey: "gyra.ownerKey")
        return k
    }()

    /// Clé de l’atelier : n’existe que sur l’iPhone de l’atelier.
    static var workshopKey: Curve25519.KeyAgreement.PrivateKey? {
        SharedStore.defaults.data(forKey: "gyra.workshopKey").flatMap { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }
    }

    static func makeWorkshopKey() -> Curve25519.KeyAgreement.PrivateKey {
        let k = Curve25519.KeyAgreement.PrivateKey()
        SharedStore.defaults.set(k.rawRepresentation, forKey: "gyra.workshopKey")
        return k
    }

    static func seal(_ plain: Data, to pub: Curve25519.KeyAgreement.PublicKey) -> Data? {
        guard var sender = try? HPKE.Sender(recipientKey: pub, ciphersuite: suite, info: info),
              let ct = try? sender.seal(plain) else { return nil }
        return sender.encapsulatedKey + ct
    }

    static func open(_ data: Data, with key: Curve25519.KeyAgreement.PrivateKey) -> Data? {
        guard data.count > 32 else { return nil }
        let enc = data.prefix(32), ct = data.dropFirst(32)
        guard var r = try? HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: Data(enc)) else { return nil }
        return try? r.open(Data(ct))
    }
}

// MARK: - Le « cloud » de l’appli, sur MQTT

@MainActor
struct MQTTCloud: GyraCloud {
    let hub: TrackingHub
    func leaderboard() async -> [ClubMember] { await hub.refreshLeaderboard() }
    func upcomingRides() async -> [GroupRide] { hub.upcomingRides }
    func liveGroup() async -> [ClubMember] { hub.live }
    func clubSockets() async -> [CLLocationCoordinate2D] { hub.sockets.values.map { .init(latitude: $0.lat, longitude: $0.lon) } }
    func modelComparison(model: String) async -> Double? {
        if let v = await GyraAPI.modelAverage(model) { return v }
        return hub.modelAverage(model: model)
    }
    func reportStolen(wheelName: String, stolen: Bool) async { hub.reportStolen(wheelName: wheelName, stolen: stolen) }
    func stolenSightings(wheelName: String) async -> [CLLocationCoordinate2D] { hub.sightings.map { .init(latitude: $0.lat, longitude: $0.lon) } }
    func uploadSighting(beaconName: String, at: CLLocationCoordinate2D) async {
        hub.wheelSeen(name: beaconName, rssi: -70, at: CLLocation(latitude: at.latitude, longitude: at.longitude))
    }
    func shareHazard(_ h: CLLocationCoordinate2D, kind: String) async { _ = await hub.shareHazard(h, kind: kind) }
    func fleet() async -> [FleetWheel] { hub.fleet }
}

/// Vrai une seule fois (utilisable depuis n’importe quel fil).
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

import CoreLocation
import Foundation

/// Fonctions communautaires (club, sorties de groupe, réseau anti-vol, carte des dangers partagée,
/// prises du club, flotte atelier). Elles demandent un serveur : ce protocole le décrit,
/// et `OfflineCloud` le remplace (sans données) tant que le serveur Gyrocare n’existe pas.
@MainActor
protocol GyraCloud {
    func leaderboard() async -> [ClubMember]
    func upcomingRides() async -> [GroupRide]
    func liveGroup() async -> [ClubMember]
    func clubSockets() async -> [CLLocationCoordinate2D]
    func modelComparison(model: String) async -> Double?          // Wh/km moyen du modèle
    /// Réseau anti-vol : chaque iPhone signale (chiffré, anonyme) les roues volées qu’il croise.
    func reportStolen(wheelName: String, stolen: Bool) async
    func stolenSightings(wheelName: String) async -> [CLLocationCoordinate2D]
    func uploadSighting(beaconName: String, at: CLLocationCoordinate2D) async
    func shareHazard(_ h: CLLocationCoordinate2D, kind: String) async
    func fleet() async -> [FleetWheel]
}

struct ClubMember: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var km: Double
    var streak: Int
    var battery: Double
    var rangeKm: Double
    var isMe = false
    var colorIndex: Int
    var coordinate: CLLocationCoordinate2D?
    /// Compte de la communauté (photo de profil).
    var userID: String? = nil
    var avatarVer: Int = 0
    /// Sortie en direct : vitesse et heure de la dernière position reçue.
    var speed: Double = 0
    var updated: Date? = nil
    /// Alerte de groupe en cours (panne, crevaison, batterie, chute, aide).
    var alert: String? = nil
    /// Meneur du groupe pendant la sortie.
    var leader = false
    /// Défis du mois réussis.
    var medals: Int = 0
    /// Sortie en direct : heure d’arrivée annoncée (« j’arrive »).
    var eta: Date? = nil
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct GroupRide: Identifiable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var meetingPoint: String
    var participants: [ClubMember]
    var organizer = false
    /// Point de rendez-vous sur la carte (si l’organisateur l’a placé).
    var coordinate: CLLocationCoordinate2D? = nil
    /// Club organisateur (« gyrocare » : toute la communauté).
    var club: String = "gyrocare"
    /// Tracé de la balade (importé de Komoot ou partagé), à suivre ensemble.
    var routeID: String? = nil
    var routeName: String? = nil
    var routeKm: Double? = nil
    /// Balade protégée par un mot de passe.
    var locked = false
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.participants == b.participants }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct FleetWheel: Identifiable, Hashable {
    var id = UUID()
    var customer: String
    var wheel: String
    var battery: Double
    var limit: Double
    var status: String        // ok, alert, rdv, invoice
    var appointment: Date?
    var lastSeen: Date? = nil
    var odometer: Double? = nil
}

/// Tant que le serveur Gyrocare n’existe pas : aucune donnée inventée, les écrans affichent un état vide.
@MainActor
struct OfflineCloud: GyraCloud {
    func leaderboard() async -> [ClubMember] { [] }
    func upcomingRides() async -> [GroupRide] { [] }
    func liveGroup() async -> [ClubMember] { [] }
    func clubSockets() async -> [CLLocationCoordinate2D] { [] }
    func modelComparison(model: String) async -> Double? { nil }
    func reportStolen(wheelName: String, stolen: Bool) async {}
    func stolenSightings(wheelName: String) async -> [CLLocationCoordinate2D] { [] }
    func uploadSighting(beaconName: String, at: CLLocationCoordinate2D) async {}
    func shareHazard(_ h: CLLocationCoordinate2D, kind: String) async {}
    func fleet() async -> [FleetWheel] { [] }
}

import Foundation

/// Bridage définitif : posé UNIQUEMENT par l’atelier (menu caché, sur place ou par l’assistance à distance).
/// Il débloque le certificat et l’écran Contrôle (preuve en cas de contrôle) et la protection anti-débridage :
/// si la limite est modifiée par la roue ou une autre appli (DarknessBot…), Gyra la remet aussitôt.
/// Il ne se retire que depuis le menu caché.
struct WheelLock: Codable, Equatable {
    var date: Date
    var limit: Double
    var owner: String
    var serial: String
    var model: String
    /// Posé par l’atelier (anciennes versions : nil = non officiel, sans certificat).
    var official: Bool? = nil
    var isOfficial: Bool { official == true }
    /// Pays du client au moment du bridage (« FR » ou « BE ») : drapeau et texte légal du certificat.
    var country: String? = nil
    var countryCode: String { country == "FR" ? "FR" : "BE" }
}

/// Seuil local par roue pour les alertes de vitesse.
enum PersonalLimits {
    private static let key = "gyra.personalLimits"
    static var all: [String: Double] {
        get { (SharedStore.defaults.dictionary(forKey: key) as? [String: Double]) ?? [:] }
        set { SharedStore.defaults.set(newValue, forKey: key) }
    }
    static func get(_ id: UUID) -> Double? { all[id.uuidString] }
    static func set(_ id: UUID, _ v: Double?) { var a = all; a[id.uuidString] = v; all = a }
}

enum WheelLocks {
    private static let key = "gyra.locks"

    static var all: [String: WheelLock] {
        get {
            guard let d = SharedStore.defaults.data(forKey: key), let v = try? JSONDecoder().decode([String: WheelLock].self, from: d) else { return [:] }
            return v
        }
        set { if let d = try? JSONEncoder().encode(newValue) { SharedStore.defaults.set(d, forKey: key) } }
    }

    static func get(_ id: UUID) -> WheelLock? { all[id.uuidString] }

    static func set(_ id: UUID, _ lock: WheelLock?) {
        var a = all
        a[id.uuidString] = lock
        all = a
    }

    /// Les versions précédentes bridaient toutes les roues d’office : elles restent bridées.
    static func migrate(_ wheels: [KnownWheel], limit: Double) {
        let flag = "gyra.locks.migrated"
        guard !SharedStore.defaults.bool(forKey: flag) else { return }
        for w in wheels where PersonalLimits.get(w.id) == nil { PersonalLimits.set(w.id, limit) }
        SharedStore.defaults.set(true, forKey: flag)
    }

    /// Bridages posés par la version précédente (avant l’atelier seul) : non officiels → limite personnelle.
    static func demoteUnofficial() {
        let flag = "gyra.locks.v2"
        guard !SharedStore.defaults.bool(forKey: flag) else { return }
        var a = all
        for (k, l) in a where !l.isOfficial {
            if let id = UUID(uuidString: k) { PersonalLimits.set(id, l.limit) }
            a[k] = nil
        }
        all = a
        SharedStore.defaults.set(true, forKey: flag)
    }
}

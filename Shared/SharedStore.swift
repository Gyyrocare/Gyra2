import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Données partagées entre l’appli et l’extension widgets (App Group).
enum SharedStore {
    static let groupID = "group.be.gyrocare.gyra"
    static let defaults: UserDefaults = UserDefaults(suiteName: groupID) ?? .standard

    static func save(_ snap: WidgetSnapshot) {
        if let data = try? JSONEncoder().encode(snap) { defaults.set(data, forKey: "widget.snapshot") }
    }
    static func load() -> WidgetSnapshot {
        guard let data = defaults.data(forKey: "widget.snapshot"),
              let s = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { return .empty }
        return s
    }
}

struct WidgetSnapshot: Codable, Hashable {
    struct GarageEntry: Codable, Hashable { var model: String; var battery: Double; var charging: Bool }
    var model: String
    var brand: String
    var battery: Double
    var rangeKm: Double
    var weekKm: Double
    var limit: Double
    var charging: Bool
    var garage: [GarageEntry]
    var updated: Date

    static let placeholder = WidgetSnapshot(model: "Lynx S", brand: "Leaperkim", battery: 72, rangeKm: 38, weekKm: 84,
                                            limit: 25, charging: false,
                                            garage: [.init(model: "Lynx S", battery: 72, charging: false), .init(model: "P6", battery: 81, charging: true)],
                                            updated: .now)
    /// Avant la première connexion d’une roue : rien d’inventé.
    static let empty = WidgetSnapshot(model: "—", brand: "", battery: 0, rangeKm: 0, weekKm: 0,
                                      limit: 25, charging: false, garage: [], updated: .now)
}

#if canImport(ActivityKit)
/// Live Activity et Dynamic Island pendant un trajet.
struct GyraActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speed: Double
        var battery: Double
        var margin: Double
        var pwmKnown: Bool? = nil
        var pwmEstimated: Bool? = nil
        var limit: Double
        var charging: Bool
        /// Suivi de parcours (montre, écran verrouillé) : km restants, progression, hors tracé.
        var routeLeftKm: Double? = nil
        var routeProgress: Double? = nil
        var offRoute: Bool? = nil
        /// Groupe : nom du meneur et distance jusqu’à lui (mètres).
        var leaderName: String? = nil
        var leaderDistance: Double? = nil
        /// Autonomie restante estimée (km) et température de la roue.
        var rangeKm: Double? = nil
        var temperature: Double? = nil
    }
    var wheelName: String
}
#endif

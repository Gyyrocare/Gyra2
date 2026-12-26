import Foundation

enum RideProfile: String, Codable, CaseIterable { case city, ride, rain, night, sport, trail, distance }
enum EngineStyle: String, Codable, CaseIterable { case electric, vtwin, turbine, retro }
enum HornTarget: String, Codable, CaseIterable { case both, wheel, phone }
enum LightMode: String, Codable { case auto, on, off }

struct EmergencyContact: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var phone: String
    var ntfyTopic: String?
    var primary: Bool
}

struct Alarms: Codable, Hashable {
    var speed: Double = 24
    var pwm: Double = 80
    var temperature: Double = 70
    var current: Double = 60
}

/// Réglages de l’atelier (menu caché). Jamais partagés par QR code.
struct WorkshopConfig: Codable, Hashable {
    var maxSpeed: Double = 25                 // jamais au-dessus de 25 km/h sur la voie publique
    var pedestrianSpeed: Double = 10          // « allure du pas », réglable
    var gpsCalibration: Double = 1.0          // vitesse GPS / vitesse roue
    var allowHelmetUnlock = false             // alerte locale sans X1 Plus (clé historique)
    var manualCells: Int? = nil
    var zones: [LimitZone] = []
}

struct LimitZone: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var limit: Double
    var polygon: [Coordinate]
}



struct GyraSettings: Codable {
    var demoMode = false
    var onboardingDone = false
    var profile = RideProfile.city
    var pedals = PedalMode.medium
    var light = LightMode.auto
    var alarms = Alarms()
    var voiceOn = true
    var voiceSpeed = true
    var voiceBattery = true
    var voicePWM = true
    var marginBeeps = true
    var engineSound = false
    var engineStyle = EngineStyle.electric
    var hornTarget = HornTarget.both
    var sunsetLight = true
    var tunnelLight = true
    var winterMode = true
    var rainAuto = true
    var softOnCobbles = true
    var sosLight = true
    var fallDetection = true
    var shareLocationWhenConnected = false
    var goingHomeAuto = true
    var proximityLock = true
    var instantTheftAlert = true
    var offPeakReminder = true
    var storageReminder = true
    var chargeTarget: Double = 90
    var electricityPrice: Double = 0.31        // €/kWh
    var carriedWeightKg: Double = 0
    var emptyCalibrationWhKm: Double? = nil
    var contacts: [EmergencyContact] = []
    var home: Coordinate? = nil
    var knownWheels: [KnownWheel] = []
    var currentWheelID: UUID? = nil
    var workshop = WorkshopConfig()
    var hornCommandIndex = 0
}

/// Les réglages vivent dans le stockage partagé (l’extension widgets en lit une partie).
enum SettingsStore {
    private static let key = "gyra.settings"
    static func load() -> GyraSettings {
        guard let d = SharedStore.defaults.data(forKey: key), let s = try? JSONDecoder().decode(GyraSettings.self, from: d) else { return GyraSettings() }
        return s
    }
    static func save(_ s: GyraSettings) {
        if let d = try? JSONEncoder().encode(s) { SharedStore.defaults.set(d, forKey: key) }
    }

    /// Réglages partageables par QR : alarmes, annonces, profils. Jamais le bridage ni l’atelier.
    struct Shareable: Codable {
        var alarms: Alarms
        var voiceOn: Bool, voiceSpeed: Bool, voiceBattery: Bool, voicePWM: Bool, marginBeeps: Bool
        var profile: RideProfile
        var pedals: PedalMode
    }
    static func shareable(_ s: GyraSettings) -> Shareable {
        Shareable(alarms: s.alarms, voiceOn: s.voiceOn, voiceSpeed: s.voiceSpeed, voiceBattery: s.voiceBattery,
                  voicePWM: s.voicePWM, marginBeeps: s.marginBeeps, profile: s.profile, pedals: s.pedals)
    }
}

import Foundation

/// Langues de l’appli. Le choix se fait dans Réglages > Langue, indépendamment de la langue de l’iPhone.
enum AppLanguage: String, CaseIterable, Codable, Identifiable {
    case fr, nl, en
    var id: String { rawValue }
    var locale: Locale { Locale(identifier: ["fr": "fr_BE", "nl": "nl_BE", "en": "en_GB"][rawValue]!) }
    var label: String { ["fr": "Français", "nl": "Nederlands", "en": "English"][rawValue]! }
    var speechCode: String { ["fr": "fr-BE", "nl": "nl-BE", "en": "en-GB"][rawValue]! }
}

enum L10n {
    private static var cache: [AppLanguage: Bundle] = [:]

    static var language: AppLanguage = {
        if let raw = SharedStore.defaults.string(forKey: "lang"), let l = AppLanguage(rawValue: raw) { return l }
        let pref = String(Locale.preferredLanguages.first?.prefix(2) ?? "fr")
        return AppLanguage(rawValue: pref) ?? .fr
    }() {
        didSet { SharedStore.defaults.set(language.rawValue, forKey: "lang") }
    }

    static var bundle: Bundle {
        if let b = cache[language] { return b }
        let b = Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        cache[language] = b
        return b
    }
}

/// Texte traduit. Les variables s’écrivent {v} dans le catalogue, comme dans le prototype.
func L(_ key: String, _ args: [String: Any] = [:]) -> String {
    var s = L10n.bundle.localizedString(forKey: key, value: key, table: nil)
    for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: "\(v)") }
    return s
}

/// Nombre au format de la langue choisie (virgule en FR/NL, point en EN).
func nf(_ v: Double, _ digits: Int = 0) -> String {
    let f = NumberFormatter()
    f.locale = L10n.language.locale
    f.numberStyle = .decimal
    f.minimumFractionDigits = digits
    f.maximumFractionDigits = digits
    return f.string(from: NSNumber(value: v)) ?? "\(v)"
}

func clockString(_ d: Date = .now, seconds: Bool = false) -> String {
    let f = DateFormatter()
    f.locale = L10n.language.locale
    f.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
    return f.string(from: d)
}

func dateString(_ d: Date, _ template: String = "d MMM") -> String {
    let f = DateFormatter()
    f.locale = L10n.language.locale
    f.setLocalizedDateFormatFromTemplate(template)
    return f.string(from: d)
}

func durationString(minutes: Double) -> String {
    let h = Int(minutes) / 60, m = Int(minutes.rounded()) % 60
    return h > 0 ? "\(h) h \(String(format: "%02d", m))" : "\(m) min"
}

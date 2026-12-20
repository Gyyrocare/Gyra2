import CryptoKit
import Foundation

/// API du club sur gyrocare.be (Cloudflare Worker + D1) : classement durable et comparaison au modèle.
/// Chaque envoi est signé (Ed25519) avec une clé qui ne quitte pas l’iPhone : personne ne peut
/// modifier le score d’un autre membre.
enum GyraAPI {
    static let base = URL(string: "https://gyrocare.be/api/gyra")!

    struct Board: Decodable {
        struct Rider: Decodable { var id: String; var name: String; var km: Double; var trips: Int; var streak: Int; var avatarVer: Int; var medals: Int?; var account: Bool? }
        var month: String
        var riders: [Rider]
    }

    private static let signingKey: Curve25519.Signing.PrivateKey = {
        if let d = SharedStore.defaults.data(forKey: "gyra.apiKey"), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) { return k }
        let k = Curve25519.Signing.PrivateKey()
        SharedStore.defaults.set(k.rawRepresentation, forKey: "gyra.apiKey")
        return k
    }()

    static func postStats(id: String, name: String, month: String, km: Double, trips: Int, streak: Int, model: String, whPerKm: Double?) async -> Bool {
        var payload: [String: Any] = [
            "id": id, "pub": signingKey.publicKey.rawRepresentation.base64EncodedString(), "name": name, "month": month,
            "km": (km * 10).rounded() / 10, "trips": trips, "streak": streak, "model": model, "ts": Int(Date().timeIntervalSince1970),
        ]
        if let whPerKm { payload["whPerKm"] = (whPerKm * 10).rounded() / 10 }
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let sig = try? signingKey.signature(for: body) else { return false }
        var req = URLRequest(url: base.appendingPathComponent("stats"), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Gyra-Signature")
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// Classement général sur l’année ou depuis toujours (tous les membres avec un compte).
    static func leaderboard(period: String) async -> Board? {
        var c = URLComponents(url: base.appendingPathComponent("leaderboard"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "period", value: period)]
        struct R: Decodable { var riders: [Board.Rider] }
        guard let url = c.url, let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200, let r = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        return Board(month: period, riders: r.riders)
    }

    static func leaderboard(month: String) async -> Board? {
        var c = URLComponents(url: base.appendingPathComponent("leaderboard"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "month", value: month)]
        guard let url = c.url, let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Board.self, from: data)
    }

    static func modelAverage(_ model: String) async -> Double? {
        var c = URLComponents(url: base.appendingPathComponent("model"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "model", value: model)]
        struct R: Decodable { var whPerKm: Double? }
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return (try? JSONDecoder().decode(R.self, from: data))?.whPerKm
    }
}

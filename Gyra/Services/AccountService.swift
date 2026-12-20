import CommonCrypto
import Foundation
import Observation
import Security
import UIKit
import AuthenticationServices

/// Compte de la communauté : nom d’utilisateur + mot de passe, pseudo et photo visibles par tous.
/// Le mot de passe ne quitte jamais l’iPhone : seule une clé dérivée (PBKDF2-SHA256, 150 000 tours) est envoyée,
/// et le serveur n’en garde qu’une empreinte salée. Le jeton de session est rangé dans le trousseau.
@MainActor
@Observable
final class AccountService {
    struct User: Codable, Equatable {
        var id: String
        var username: String
        var display: String
        var avatarVer: Int
        /// member, moderator, admin, superadmin (Gyrocare)
        var role: String? = nil
        var email: String? = nil
        var newsletter: Bool? = nil
        var google: Bool? = nil
        var isModerator: Bool { ["moderator", "admin", "superadmin"].contains(role ?? "") }
        var isAdmin: Bool { ["admin", "superadmin"].contains(role ?? "") }
    }

    private(set) var user: User?
    private(set) var busy = false
    var isSignedIn: Bool { user != nil }

    nonisolated private static let base = URL(string: "https://gyrocare.be/api/gyra")!
    private static let userKey = "gyra.account"

    init() {
        if let d = SharedStore.defaults.data(forKey: Self.userKey), let u = try? JSONDecoder().decode(User.self, from: d), Keychain.token != nil {
            user = u
        }
    }

    // MARK: Connexion

    /// Renvoie un message d’erreur à afficher, ou nil si c’est bon.
    func register(username: String, display: String, password: String, email: String = "", newsletter: Bool = false, terms: Bool = true) async -> String? {
        let u = username.lowercased().trimmingCharacters(in: .whitespaces)
        guard u.range(of: "^[a-z0-9_.-]{3,20}$", options: .regularExpression) != nil else { return L("acc.badUser") }
        guard password.count >= 8 else { return L("acc.shortPw") }
        let mail = email.trimmingCharacters(in: .whitespaces)
        if !mail.isEmpty, mail.range(of: "^[^\\s@]+@[^\\s@]+\\.[A-Za-z]{2,}$", options: .regularExpression) == nil { return L("su.badEmail") }
        guard terms else { return L("su.needTerms") }
        let key = await Task.detached { Self.derive(password, username: u) }.value
        var body: [String: Any] = ["username": u, "display": display, "key": key, "terms": true, "newsletter": newsletter && !mail.isEmpty]
        if !mail.isEmpty { body["email"] = mail }
        return await sign("auth/register", any: body)
    }

    // MARK: Google

    /// Identifiant OAuth iOS de Gyra (fourni par le serveur : vide tant que Gyrocare ne l’a pas créé).
    private(set) var googleIOSClient = ""
    @ObservationIgnored private var authSession: ASWebAuthenticationSession?
    func loadAuthConfig() async {
        guard let (data, status) = await request("GET", "auth/config"), status == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let g = o["google"] as? [String: Any] else { return }
        googleIOSClient = g["ios"] as? String ?? ""
    }

    /// Connexion Google dans une fenêtre sécurisée d’Apple (OAuth + PKCE), puis vérification par le serveur.
    /// Renvoie un message d’erreur, "" si l’utilisateur a annulé, nil si c’est bon.
    func signInWithGoogle(newsletter: Bool) async -> String? {
        if googleIOSClient.isEmpty { await loadAuthConfig() }
        let client = googleIOSClient
        guard !client.isEmpty else { return L("su.googleOff") }
        let scheme = "com.googleusercontent.apps." + client.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        let redirect = scheme + ":/oauth2redirect"
        let verifier = Self.randomURLSafe(48)
        let challenge = Self.sha256URLSafe(verifier)
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [.init(name: "client_id", value: client), .init(name: "redirect_uri", value: redirect),
                        .init(name: "response_type", value: "code"), .init(name: "scope", value: "openid email profile"),
                        .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
                        .init(name: "prompt", value: "select_account")]
        guard let authURL = c.url else { return L("acc.fail") }
        let callback: URL? = await withCheckedContinuation { cont in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, _ in cont.resume(returning: url) }
            session.presentationContextProvider = AuthAnchor.shared
            authSession = session            // à garder en vie pendant la connexion
            if !session.start() { cont.resume(returning: nil) }
        }
        guard let callback else { return "" }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return L("acc.fail") }
        busy = true
        // Échange du code contre le jeton d’identité (client iOS : pas de secret, PKCE).
        var tr = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tr.httpMethod = "POST"
        tr.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var f = URLComponents()
        f.queryItems = [.init(name: "code", value: code), .init(name: "client_id", value: client), .init(name: "redirect_uri", value: redirect),
                        .init(name: "grant_type", value: "authorization_code"), .init(name: "code_verifier", value: verifier)]
        tr.httpBody = f.percentEncodedQuery?.data(using: .utf8)
        guard let (td, _) = try? await URLSession.shared.data(for: tr),
              let tj = try? JSONSerialization.jsonObject(with: td) as? [String: Any], let idToken = tj["id_token"] as? String
        else { busy = false; return L("acc.fail") }
        return await sign("auth/google", any: ["idToken": idToken, "terms": true, "newsletter": newsletter])
    }

    /// Nouveautés par e-mail : activer / désactiver.
    func setNewsletter(_ on: Bool) async {
        guard let (data, status) = await request("PUT", "me", any: ["newsletter": on]), status == 200,
              let u = try? JSONDecoder().decode(User.self, from: data) else { return }
        setUser(u)
    }

    nonisolated private static func urlSafe(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated private static func randomURLSafe(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return urlSafe(Data(b))
    }

    nonisolated private static func sha256URLSafe(_ s: String) -> String {
        var h = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Array(s.utf8)
        CC_SHA256(d, CC_LONG(d.count), &h)
        return urlSafe(Data(h))
    }

    func login(username: String, password: String) async -> String? {
        let u = username.lowercased().trimmingCharacters(in: .whitespaces)
        busy = true
        let key = await Task.detached { Self.derive(password, username: u) }.value
        return await sign("auth/login", ["username": u, "key": key])
    }

    private func sign(_ path: String, _ body: [String: String]) async -> String? {
        await sign(path, any: body)
    }

    private func sign(_ path: String, any body: [String: Any]) async -> String? {
        busy = true
        defer { busy = false }
        guard let (data, status) = await request("POST", path, any: body) else { return L("up.offline") }
        struct R: Decodable { var token: String?; var user: User?; var message: String? }
        let r = try? JSONDecoder().decode(R.self, from: data)
        guard status == 200, let token = r?.token, let u = r?.user else { return r?.message ?? L("acc.fail") }
        Keychain.token = token
        setUser(u)
        return nil
    }

    func logout() async {
        _ = await request("POST", "auth/logout")
        Keychain.token = nil
        user = nil
        SharedStore.defaults.removeObject(forKey: Self.userKey)
    }

    /// Supprime le compte et ses données en ligne (classement, photo). Les trajets restent sur l’iPhone.
    func deleteAccount() async -> Bool {
        guard let (_, status) = await request("DELETE", "me"), status == 200 else { return false }
        Keychain.token = nil
        user = nil
        SharedStore.defaults.removeObject(forKey: Self.userKey)
        return true
    }

    // MARK: Profil

    func refresh() async {
        guard isSignedIn, let (data, status) = await request("GET", "me") else { return }
        if status == 401 { Keychain.token = nil; user = nil; SharedStore.defaults.removeObject(forKey: Self.userKey); return }
        if let u = try? JSONDecoder().decode(User.self, from: data) { setUser(u) }
    }

    func setDisplay(_ name: String) async -> Bool {
        guard let (data, status) = await request("PUT", "me", json: ["display": name]), status == 200,
              let u = try? JSONDecoder().decode(User.self, from: data) else { return false }
        setUser(u)
        return true
    }

    /// Photo carrée 256 px, JPEG ~30 Ko.
    func setAvatar(_ image: UIImage) async -> Bool {
        guard let jpeg = Self.square(image, side: 256).jpegData(compressionQuality: 0.8) else { return false }
        guard let (data, status) = await request("PUT", "me/avatar", body: jpeg, type: "image/jpeg"), status == 200,
              let u = try? JSONDecoder().decode(User.self, from: data) else { return false }
        setUser(u)
        AvatarCache.shared.store(jpeg, id: u.id, version: u.avatarVer)
        return true
    }

    // MARK: Données

    func postStats(month: String, km: Double, trips: Int, streak: Int, model: String, whPerKm: Double?, medals: Int = 0) async {
        guard isSignedIn else { return }
        var b: [String: Any] = ["month": month, "km": (km * 10).rounded() / 10, "trips": trips, "streak": streak, "model": model, "medals": medals]
        if let whPerKm { b["whPerKm"] = (whPerKm * 10).rounded() / 10 }
        _ = await request("POST", "me/stats", any: b)
    }

    /// Bridage définitif enregistré en ligne : le QR du certificat renvoie vers cette preuve.
    func postLock(serial: String, model: String, limit: Double, country: String = "BE") async {
        guard isSignedIn else { return }
        _ = await request("POST", "me/locks", any: ["serial": serial, "model": model, "limit": limit, "country": country])
    }

    func removeLock(serial: String) async {
        guard isSignedIn, let s = serial.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        _ = await request("DELETE", "me/locks/\(s)")
    }

    nonisolated static func verifyURL(serial: String) -> String {
        "https://gyrocare.be/api/gyra/verify/" + (serial.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? serial)
    }

    nonisolated static func avatarURL(id: String, version: Int) -> URL? {
        guard version > 0 else { return nil }
        return URL(string: "\(base.absoluteString)/avatar/\(id)?v=\(version)")
    }

    // MARK: Outils

    private func setUser(_ u: User) {
        user = u
        if let d = try? JSONEncoder().encode(u) { SharedStore.defaults.set(d, forKey: Self.userKey) }
    }

    func request(_ method: String, _ path: String, json: [String: String]? = nil, any: [String: Any]? = nil,
                         body: Data? = nil, type: String = "application/json") async -> (Data, Int)? {
        // « appendingPathComponent » encoderait le « ? » des paramètres : on garde la requête telle quelle.
        let url = URL(string: Self.base.absoluteString + "/" + path) ?? Self.base.appendingPathComponent(path)
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(type, forHTTPHeaderField: "Content-Type")
        if let t = Keychain.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let json { req.httpBody = try? JSONSerialization.data(withJSONObject: json) }
        if let any { req.httpBody = try? JSONSerialization.data(withJSONObject: any) }
        if let body { req.httpBody = body }
        guard let (d, r) = try? await URLSession.shared.data(for: req) else { return nil }
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated static func derive(_ password: String, username: String) -> String {
        let salt = Array(("gyra:" + username).utf8)
        let pw = Array(password.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, pw.count, salt, salt.count,
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 150_000, &out, out.count)
        return Data(out).base64EncodedString()
    }

    static func square(_ img: UIImage, side: CGFloat) -> UIImage {
        let s = min(img.size.width, img.size.height)
        let crop = CGRect(x: (img.size.width - s) / 2, y: (img.size.height - s) / 2, width: s, height: s)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { _ in
            img.draw(in: CGRect(x: -crop.minX * side / s, y: -crop.minY * side / s, width: img.size.width * side / s, height: img.size.height * side / s))
        }
    }
}

/// Jeton de session dans le trousseau iOS.
enum Keychain {
    /// Jeton de session du compte Gyra.
    static var token: String? {
        get { read("be.gyra.session") }
        set { write("be.gyra.session", newValue) }
    }

    /// Mot de passe du serveur MQTT de l’intercom (menu atelier).
    static var mqttPassword: String? {
        get { read("be.gyra.mqtt") }
        set { write("be.gyra.mqtt", newValue) }
    }

    private static func read(_ service: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func write(_ service: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Cache des photos de profil (mémoire + disque), par identifiant et version.
final class AvatarCache: @unchecked Sendable {
    static let shared = AvatarCache()
    private let mem = NSCache<NSString, UIImage>()
    private let folder: URL = {
        let f = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("avatars")
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()

    private func key(_ id: String, _ v: Int) -> String { "\(id)-\(v)" }

    func image(id: String, version: Int) -> UIImage? {
        let k = key(id, version)
        if let i = mem.object(forKey: k as NSString) { return i }
        if let d = try? Data(contentsOf: folder.appendingPathComponent(k + ".jpg")), let i = UIImage(data: d) {
            mem.setObject(i, forKey: k as NSString)
            return i
        }
        return nil
    }

    func store(_ data: Data, id: String, version: Int) {
        let k = key(id, version)
        try? data.write(to: folder.appendingPathComponent(k + ".jpg"))
        if let i = UIImage(data: data) { mem.setObject(i, forKey: k as NSString) }
    }

    func load(id: String, version: Int) async -> UIImage? {
        if let i = image(id: id, version: version) { return i }
        guard let url = AccountService.avatarURL(id: id, version: version),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        store(d, id: id, version: version)
        return UIImage(data: d)
    }
}

/// Fenêtre d’ancrage pour la connexion Google.
final class AuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AuthAnchor()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}

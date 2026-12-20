import Foundation
import Observation

/// Discussions de la communauté (serveur Cloudflare) : salons publics et messages privés entre membres.
/// Il faut un compte. Les nouveaux messages privés arrivent toutes les 30 s (notification locale) ;
/// une conversation ouverte se met à jour toutes les 3 s.
@MainActor
@Observable
final class ChatService {
    struct Channel: Decodable, Identifiable, Hashable {
        var id: String
        var name: String
        var topic: String?
        var kind: String
        var createdBy: String?
        var lastMsg: Double?
        var lastBody: String?
        var lastAuthor: String?
        var unread: Int?
        var peerID: String?
        var peerAvatarVer: Int?
        var isDM: Bool { kind == "dm" }
    }

    struct Message: Decodable, Identifiable, Hashable {
        var id: Int
        var userID: String
        var body: String
        var created: Double
        var name: String
        var avatarVer: Int
        var date: Date { Date(timeIntervalSince1970: created) }
    }

    struct Member: Decodable, Identifiable, Hashable {
        var id: String
        var username: String
        var display: String
        var avatarVer: Int
    }

    private(set) var channels: [Channel] = []
    private(set) var admin = false
    private(set) var dmUnread = 0

    @ObservationIgnored weak var account: AccountService?
    @ObservationIgnored private var lastNotified = 0

    var publicChannels: [Channel] { channels.filter { !$0.isDM } }
    var directs: [Channel] { channels.filter(\.isDM) }

    private func get<T: Decodable>(_ path: String, as: T.Type) async -> T? {
        guard let account, account.isSignedIn, let (d, s) = await account.request("GET", path), s == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    private static func enc(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_"))) ?? id }

    func loadChannels() async {
        struct R: Decodable { var channels: [Channel]; var admin: Bool }
        guard let r = await get("chat/channels", as: R.self) else { return }
        channels = r.channels
        admin = r.admin
        dmUnread = r.channels.filter(\.isDM).reduce(0) { $0 + ($1.unread ?? 0) }
    }

    struct Page: Decodable {
        struct Info: Decodable { var id: String; var name: String; var topic: String?; var kind: String; var createdBy: String?; var peerID: String?; var peerAvatarVer: Int? }
        var channel: Info
        var messages: [Message]
        var admin: Bool
    }

    func messages(_ channel: String, after: Int = 0, before: Int = 0) async -> Page? {
        var q = "chat/channels/\(Self.enc(channel))/messages"
        if after > 0 { q += "?after=\(after)" } else if before > 0 { q += "?before=\(before)" }
        return await get(q, as: Page.self)
    }

    /// Renvoie le message envoyé, ou un texte d’erreur.
    func send(_ body: String, to channel: String) async -> Result<Message, ChatError> {
        guard let account, let (d, s) = await account.request("POST", "chat/channels/\(Self.enc(channel))/messages", any: ["body": body]) else {
            return .failure(.init(message: L("up.offline")))
        }
        struct E: Decodable { var message: String? }
        guard s == 200, let m = try? JSONDecoder().decode(Message.self, from: d) else {
            return .failure(.init(message: (try? JSONDecoder().decode(E.self, from: d))?.message ?? L("acc.fail")))
        }
        return .success(m)
    }

    func delete(_ message: Message) async -> Bool {
        guard let account, let (_, s) = await account.request("DELETE", "chat/messages/\(message.id)") else { return false }
        return s == 200
    }

    func markRead(_ channel: String, last: Int) async {
        guard let account, last > 0 else { return }
        _ = await account.request("POST", "chat/channels/\(Self.enc(channel))/read", any: ["last": last])
        if let i = channels.firstIndex(where: { $0.id == channel }) {
            channels[i].unread = 0
            dmUnread = channels.filter(\.isDM).reduce(0) { $0 + ($1.unread ?? 0) }
        }
    }

    func createChannel(name: String, topic: String) async -> Result<Channel, ChatError> {
        guard let account, let (d, s) = await account.request("POST", "chat/channels", any: ["name": name, "topic": topic]) else {
            return .failure(.init(message: L("up.offline")))
        }
        struct E: Decodable { var message: String? }
        guard s == 200, let c = try? JSONDecoder().decode(Channel.self, from: d) else {
            return .failure(.init(message: (try? JSONDecoder().decode(E.self, from: d))?.message ?? L("acc.fail")))
        }
        channels.append(c)
        return .success(c)
    }

    func deleteChannel(_ c: Channel) async -> Bool {
        guard let account, let (_, s) = await account.request("DELETE", "chat/channels/\(Self.enc(c.id))"), s == 200 else { return false }
        channels.removeAll { $0.id == c.id }
        return true
    }

    func members() async -> [Member] {
        struct R: Decodable { var members: [Member] }
        return await get("chat/members", as: R.self)?.members ?? []
    }

    /// Toutes les 30 s : messages privés non lus → badge et notification.
    func pollUnread() async {
        guard account?.isSignedIn == true else { dmUnread = 0; return }
        struct R: Decodable { var dm: Int }
        guard let r = await get("chat/unread", as: R.self) else { return }
        if r.dm > dmUnread, r.dm > lastNotified {
            await loadChannels()
            if let c = directs.first(where: { ($0.unread ?? 0) > 0 }) {
                Notifier.post(L("chat.newFrom", ["n": c.name]), c.lastBody ?? "")
            }
        }
        lastNotified = r.dm
        dmUnread = r.dm
    }
}

struct ChatError: Error { var message: String }

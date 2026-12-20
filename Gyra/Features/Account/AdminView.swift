import SwiftUI

/// Administration : Gyrocare (super-administrateur) nomme les administrateurs ; un administrateur nomme les modérateurs ;
/// administrateurs et modérateurs peuvent suspendre un membre et supprimer n’importe quel contenu
/// (messages, salons, sorties, dangers, photos, annonces, endroits, parcours, clubs).
struct AdminView: View {
    @Environment(AppState.self) private var app
    struct U: Decodable, Identifiable, Hashable { var id: String; var username: String; var display: String; var avatarVer: Int; var role: String; var banned: Bool }
    @State private var users: [U] = []
    @State private var query = ""
    @State private var message: String?

    private var myRole: String { app.account.user?.role ?? "member" }

    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("adm.title"), subtitle: L("adm.role.\(myRole)"))
            infoCard(icon: "shield.lefthalf.filled", tone: .red, title: L("adm.powersT"), body: L("adm.powersB"))
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3)
                TextField(L("adm.search"), text: $query).onSubmit { Task { await load() } }
            }
            .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            if let message { Text(message).font(.caption).foregroundStyle(Theme.warn) }
            VStack(spacing: 0) {
                ForEach(users) { u in row(u) }
            }
            .pane()
        }
        .task { await load() }
        .onChange(of: query) { _, _ in Task { try? await Task.sleep(for: .milliseconds(350)); await load() } }
    }

    private func row(_ u: U) -> some View {
        HStack(spacing: 10) {
            Avatar(name: u.display, color: AvatarColors.at(TrackingHub.color(u.id)), size: 34, userID: u.id, avatarVer: u.avatarVer)
            VStack(alignment: .leading, spacing: 2) {
                Text(u.display + (u.banned ? " · " + L("adm.banned") : "")).font(.subheadline.weight(.semibold))
                    .foregroundStyle(u.banned ? Theme.crit : Theme.fg)
                Text("@\(u.username) · " + L("adm.role.\(u.role)")).font(.caption).foregroundStyle(Theme.fg3)
            }
            Spacer()
            if u.role != "superadmin" {
                Menu {
                    if app.account.user?.isAdmin == true {
                        if u.role != "moderator" { Button(L("adm.makeMod")) { Task { await set(u, ["role": "moderator"]) } } }
                        if myRole == "superadmin", u.role != "admin" { Button(L("adm.makeAdmin")) { Task { await set(u, ["role": "admin"]) } } }
                        if u.role != "member", (u.role != "admin" || myRole == "superadmin") {
                            Button(L("adm.makeMember")) { Task { await set(u, ["role": "member"]) } }
                        }
                    }
                    if u.role == "member" || app.account.user?.isAdmin == true {
                        Button(u.banned ? L("adm.unban") : L("adm.ban"), role: u.banned ? nil : .destructive) {
                            Task { await set(u, ["banned": !u.banned]) }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .accessibilityLabel(L("a11y.options"))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func load() async {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let r = await app.account.request("GET", "admin/users?q=\(q)"), r.1 == 200 else { message = L("adm.denied"); return }
        struct R: Decodable { var users: [U] }
        users = (try? JSONDecoder().decode(R.self, from: r.0))?.users ?? []
        message = nil
    }

    private func set(_ u: U, _ body: [String: Any]) async {
        guard let r = await app.account.request("POST", "admin/users/\(u.id)", any: body) else { message = L("up.offline"); return }
        if r.1 != 200 {
            message = ((try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any])?["message"] as? String ?? L("adm.denied")
        } else {
            message = nil
            app.toast(.ok, "checkmark.shield", L("adm.done"))
        }
        await load()
    }
}

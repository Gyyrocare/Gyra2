import PhotosUI
import SwiftUI

/// Compte de la communauté : connexion / inscription, puis profil (pseudo et photo visibles par tous).
struct AccountView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        ScreenScroll {
            if let u = app.account.user {
                ProfileEditor(user: u)
            } else {
                SignInForm()
            }
        }
        .task { await app.account.refresh(); app.syncAccount() }
    }
}

// MARK: - Connexion / inscription

/// Pages publiques (GitHub) : conditions d’utilisation et politique de confidentialité de Gyrocare.
enum Legal {
    static let terms = URL(string: "https://github.com/CareSncb/gyra-releases/blob/main/legal/conditions.md")!
    static let privacy = URL(string: "https://github.com/CareSncb/gyra-releases/blob/main/legal/confidentialite.md")!
}

private struct SignInForm: View {
    @Environment(AppState.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var creating = true
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var accepted = false
    @State private var newsletter = false
    @State private var error: String?

    var body: some View {
        LargeTitle(title: creating ? L("su.createT") : L("su.loginT"), subtitle: creating ? L("su.createLead") : L("su.loginLead"))
        if creating { Text(L("su.private")).font(.subheadline).foregroundStyle(Theme.fg2).frame(maxWidth: .infinity, alignment: .leading) }

        // Google (masqué tant que Gyrocare n’a pas configuré l’identifiant OAuth).
        if !app.account.googleIOSClient.isEmpty {
            Button { Task { await google() } } label: {
                HStack(spacing: 10) {
                    Text("G").font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [Color(hex: 0x4285F4), Color(hex: 0x34A853), Color(hex: 0xFBBC05), Color(hex: 0xEA4335)],
                                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(L("su.google")).font(.headline).foregroundStyle(.black)
                }
                .frame(maxWidth: .infinity).frame(height: 52).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain).disabled(app.account.busy)
            Text(L("su.googleNote")).font(.caption).foregroundStyle(Theme.fg3).frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Rectangle().fill(Theme.line2).frame(height: 1)
                Text(L("su.or").uppercased()).font(.caption.weight(.semibold)).tracking(1.5).foregroundStyle(Theme.fg3).fixedSize()
                Rectangle().fill(Theme.line2).frame(height: 1)
            }
        }

        VStack(spacing: 10) {
            field(L("su.username"), text: $username, icon: "at").textContentType(.username)
            if creating {
                field(L("su.email"), text: $email, icon: "envelope.fill").textContentType(.emailAddress).keyboardType(.emailAddress)
            }
            HStack(spacing: 10) {
                Image(systemName: "key.fill").foregroundStyle(Theme.fg3).frame(width: 20)
                Group {
                    if showPassword { TextField(creating ? L("su.password") : L("su.passwordLogin"), text: $password) }
                    else { SecureField(creating ? L("su.password") : L("su.passwordLogin"), text: $password) }
                }
                .textContentType(creating ? .newPassword : .password).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill").foregroundStyle(Theme.fg2) }
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 14).frame(height: 50).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
        }

        if creating {
            // Case à cocher (bouton) et texte à part : les liens du texte restent touchables.
            HStack(alignment: .top, spacing: 12) {
                Button { accepted.toggle() } label: {
                    Image(systemName: accepted ? "checkmark.square.fill" : "square").font(.title2)
                        .foregroundStyle(accepted ? Theme.cyan : Theme.fg2)
                }
                .buttonStyle(.plain)
                Text(LocalizedStringKey(termsMarkdown))
                    .font(.subheadline).foregroundStyle(Theme.fg).tint(Theme.cyan).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(L("su.zero")).font(.caption).foregroundStyle(Theme.fg3).frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: $newsletter) { Text(L("su.news")).font(.subheadline).foregroundStyle(Theme.fg2) }
                .tint(Theme.cyan)
        }

        if let error, !error.isEmpty {
            Label(error, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.warn)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Button {
            Task { await submit() }
        } label: {
            HStack {
                if app.account.busy { ProgressView().tint(.white) }
                Text(creating ? L("su.create") : L("su.loginBtn"))
            }
        }
        .buttonStyle(.gyraPrimary)
        .disabled(app.account.busy || username.isEmpty || password.isEmpty || (creating && !accepted))

        Button(creating ? L("su.haveAccount") : L("su.noAccount")) { creating.toggle(); error = nil }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.cyan)

        HStack(spacing: 18) {
            Button(L("su.termsShort")) { openURL(Legal.terms) }
            Button(L("su.privacyShort")) { openURL(Legal.privacy) }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(Theme.fg2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await app.account.loadAuthConfig() }
    }

    private var termsMarkdown: String {
        L("su.termsA") + " [" + L("su.terms") + "](" + Legal.terms.absoluteString + ") " + L("su.and") + " [" + L("su.privacy") + "](" + Legal.privacy.absoluteString + ")."
    }

    private func submit() async {
        error = nil
        if creating {
            error = await app.account.register(username: username, display: username, password: password,
                                               email: email, newsletter: newsletter, terms: accepted)
        } else {
            error = await app.account.login(username: username, password: password)
        }
        if error == nil { welcome() }
    }

    private func google() async {
        error = nil
        error = await app.account.signInWithGoogle(newsletter: newsletter)
        if error == nil { welcome() }
    }

    private func welcome() {
        app.syncAccount()
        app.toast(.ok, "person.crop.circle.badge.checkmark", L("acc.welcome", ["n": app.account.user?.display ?? ""]))
        app.publishStats()
    }

    private func field(_ title: String, text: Binding<String>, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.fg3).frame(width: 20)
            TextField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .padding(.horizontal, 14).frame(height: 50).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Profil

private struct ProfileEditor: View {
    @Environment(AppState.self) private var app
    let user: AccountService.User
    @State private var display = ""
    @State private var pick: PhotosPickerItem?
    @State private var uploading = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 12) {
            PhotosPicker(selection: $pick, matching: .images) {
                ZStack(alignment: .bottomTrailing) {
                    Avatar(name: user.display, color: AvatarColors.at(TrackingHub.color(user.id)), size: 112,
                           userID: user.id, avatarVer: user.avatarVer)
                    Image(systemName: uploading ? "arrow.up.circle.fill" : "camera.circle.fill")
                        .font(.system(size: 32)).foregroundStyle(.white, Theme.violet)
                        .background(Circle().fill(Theme.ink).padding(2))
                }
            }
            .buttonStyle(.plain)
            .disabled(uploading)
            Text(user.display).font(.title(26))
            Text("@\(user.username)").font(.subheadline).foregroundStyle(Theme.fg2)
            Text(L("acc.public")).font(.caption).foregroundStyle(Theme.fg3).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 12)
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task {
                uploading = true
                defer { uploading = false; pick = nil }
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else { return }
                if await app.account.setAvatar(img) {
                    app.syncAccount()
                    app.toast(.ok, "camera.fill", L("acc.photoDone"))
                } else {
                    app.toast(.warn, "exclamationmark.triangle.fill", L("acc.fail"))
                }
            }
        }

        SectionHeader(title: L("acc.display"))
        HStack {
            TextField(L("acc.display"), text: $display)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            Button(L("save")) {
                Task {
                    if await app.account.setDisplay(display.trimmingCharacters(in: .whitespaces)) {
                        app.syncAccount()
                        app.toast(.ok, "person.fill", L("acc.nameDone"))
                    }
                }
            }
            .buttonStyle(.gyraSecondary).frame(width: 110)
            .disabled(display.trimmingCharacters(in: .whitespaces).isEmpty || display == user.display)
        }

        if user.isModerator {
            NavigationLink { AdminView() } label: { Label(L("adm.title"), systemImage: "shield.lefthalf.filled") }
                .buttonStyle(.gyraPrimary)
        }

        // Sauvegarde : trajets, roues et réglages, récupérés sur un nouveau téléphone (iPhone ou Android).
        VStack(alignment: .leading, spacing: 10) {
            Label(L("bk.title"), systemImage: "icloud.fill").font(.headline)
            Text(app.backupInfo?.date.map { L("bk.last", ["d": dateString($0, "d MMMM HH:mm"), "s": nf(Double(app.backupInfo?.size ?? 0) / 1024)]) } ?? L("bk.never"))
                .font(.subheadline).foregroundStyle(Theme.fg2)
            Text(L("bk.lead")).font(.caption).foregroundStyle(Theme.fg3)
            HStack {
                Button { Task { await app.backupNow() } } label: { Label(L("bk.now"), systemImage: "icloud.and.arrow.up") }.buttonStyle(.gyraSecondary)
                Button { Task { await app.restoreBackup() } } label: { Label(L("bk.restore"), systemImage: "icloud.and.arrow.down") }
                    .buttonStyle(.gyraSecondary).disabled(app.backupInfo?.date == nil)
            }
        }
        .padding(16).pane()
        .task { await app.refreshBackupInfo() }

        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { user.newsletter ?? false }, set: { on in Task { await app.account.setNewsletter(on) } })) {
                Label(L("su.newsProfile"), systemImage: "envelope.fill").font(.headline)
            }
            .tint(Theme.cyan).disabled(user.email == nil)
            Text(user.email ?? L("su.newsNoEmail")).font(.caption).foregroundStyle(Theme.fg3)
            HStack(spacing: 18) {
                Link(L("su.termsShort"), destination: Legal.terms)
                Link(L("su.privacyShort"), destination: Legal.privacy)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(Theme.cyan)
        }
        .padding(16).pane()

        GroupedList {
            Button {
                Task { await app.account.logout(); app.syncAccount() }
            } label: { ListRow(icon: "rectangle.portrait.and.arrow.right", title: L("acc.logout")) }
            .buttonStyle(.plain)
            Button { confirmDelete = true } label: { ListRow(icon: "trash.fill", tone: .crit, title: L("acc.delete"), subtitle: L("acc.deleteB")) }
                .buttonStyle(.plain)
        }
        .onAppear { display = user.display }
        .confirmationDialog(L("acc.deleteT"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("acc.deleteGo"), role: .destructive) {
                Task {
                    if await app.account.deleteAccount() {
                        app.syncAccount()
                        app.toast(.ok, "trash", L("acc.deleted"))
                    }
                }
            }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text(L("acc.deleteB")) }
    }
}

/// Bouton de profil (en-tête du Club) : photo si connecté, sinon invitation à créer un compte.
struct ProfileButton: View {
    @Environment(AppState.self) private var app
    var body: some View {
        NavigationLink { AccountView() } label: {
            if let u = app.account.user {
                Avatar(name: u.display, color: AvatarColors.at(TrackingHub.color(u.id)), size: 40, userID: u.id, avatarVer: u.avatarVer)
            } else {
                Label(L("acc.loginShort"), systemImage: "person.crop.circle.badge.plus").font(.subheadline.bold())
                    .padding(.horizontal, 12).padding(.vertical, 8).background(Theme.pane2, in: Capsule())
            }
        }
        .buttonStyle(.plain)
    }
}

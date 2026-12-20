import SwiftUI

/// Membre à afficher (depuis le classement).
struct ProfileTarget: Identifiable, Hashable {
    var id: String
    var name: String
}

// MARK: - Profil d’un membre

struct MemberProfileView: View {
    let target: ProfileTarget
    @Environment(AppState.self) private var app
    @State private var profile: ProfileService.Profile?
    @State private var loading = true
    @State private var duelDays = 7
    @State private var duelMsg: String?
    @State private var selected: Trophy?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Avatar(name: target.name, color: AvatarColors.at(TrackingHub.color(target.id)), size: 64,
                           userID: target.id, avatarVer: profile?.avatarVer ?? 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile?.display ?? target.name).font(.title2.bold())
                        if let p = profile {
                            Text("@\(p.username)").font(.subheadline).foregroundStyle(Theme.fg3)
                            if let since = p.since {
                                Text(L("prof.since", ["d": dateString(Date(timeIntervalSince1970: since), "MMMM yyyy")])).font(.caption).foregroundStyle(Theme.fg3)
                            }
                        }
                    }
                    Spacer()
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let p = profile {
                    HStack {
                        KV(label: L("prof.total"), value: nf(p.totalKm), unit: " km")
                        KV(label: L("prof.month"), value: nf(p.monthKm, 1), unit: " km")
                        KV(label: L("prof.troph"), value: "\(p.trophies.count)")
                    }
                    .padding(16).pane()

                    SectionHeader(title: L("prof.wheels"))
                    if p.wheels.isEmpty {
                        Text(L("prof.noWheels")).font(.subheadline).foregroundStyle(Theme.fg3)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(p.wheels, id: \.self) { w in
                                HStack {
                                    IconTile(icon: "circle.circle", tone: .cyan)
                                    Text(w.model).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("\(nf(w.km)) km").font(.num(15)).foregroundStyle(Theme.fg2)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 8)
                            }
                        }
                        .pane()
                    }

                    SectionHeader(title: L("prof.trophies"))
                    let list = Self.trophies(p.trophies)
                    if list.isEmpty {
                        Text(L("prof.noTroph")).font(.subheadline).foregroundStyle(Theme.fg3)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
                            ForEach(list) { t in
                                Button { selected = t } label: {
                                    VStack(spacing: 4) {
                                        TrophyBadge(trophy: t, size: 50)
                                        Text(Self.name(t)).font(.system(size: 10.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                                            .foregroundStyle(Theme.fg2)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16).pane()
                    }

                    if app.account.isSignedIn, app.account.user?.id != p.id {
                        SectionHeader(title: L("duel.title"))
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("duel.lead", ["n": p.display])).font(.subheadline).foregroundStyle(Theme.fg2)
                            Picker("", selection: $duelDays) {
                                Text(L("duel.d1")).tag(1); Text(L("duel.d7")).tag(7); Text(L("duel.d30")).tag(30)
                            }
                            .pickerStyle(.segmented)
                            Button {
                                Task {
                                    duelMsg = await app.profiles.challenge(p.id, days: duelDays) ?? L("duel.sent")
                                }
                            } label: { Label(L("duel.send"), systemImage: "flag.2.crossed.fill") }
                            .buttonStyle(.gyraPrimary)
                            if let duelMsg { Text(duelMsg).font(.caption).foregroundStyle(Theme.fg2) }
                        }
                        .padding(16).pane()
                    }
                } else {
                    infoCard(icon: "wifi.slash", tone: .neutral, title: L("prof.fail"), body: L("up.offline"))
                }
            }
            .padding(20)
        }
        .background(Theme.ink2)
        .task {
            profile = await app.profiles.profile(target.id)
            loading = false
        }
        .sheet(item: $selected) { t in TrophyDetail(trophy: t).presentationDetents([.medium]) }
    }

    /// Les trophées gagnés par le membre, avec les icônes et couleurs de ton catalogue.
    static func trophies(_ ids: [String]) -> [Trophy] {
        let catalog = TrophyCatalog.build(trips: [], hazards: [], maintenance: [], incidents: 1, hasContact: false)
        var out: [Trophy] = []
        for id in ids {
            if let t = catalog.first(where: { $0.id == id }) {
                out.append(Trophy(id: t.id, category: t.category, icon: t.icon, color: t.color, have: t.need, need: t.need, unit: t.unit))
            } else if id.hasPrefix("m") {
                out.append(Trophy(id: id, category: .regular, icon: "calendar.badge.checkmark", color: Theme.warn, have: 1, need: 1))
            }
        }
        return out
    }

    static func name(_ t: Trophy) -> String {
        if t.id.hasPrefix("m"), let s = SeasonCard.parse(t.id) { return SeasonCard.title(year: s.0, month: s.1) }
        return L("tr.\(t.id)")
    }
}

// MARK: - Duels

struct DuelsCard: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let duels = app.profiles.duels
        if app.account.isSignedIn {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(L("duel.title"), systemImage: "flag.2.crossed.fill").font(.headline)
                    Spacer()
                }
                if duels.isEmpty {
                    Text(L("duel.empty")).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                ForEach(duels) { d in row(d) }
            }
            .padding(16).pane()
            .task { await app.profiles.refreshDuels() }
        }
    }

    @ViewBuilder private func row(_ d: ProfileService.Duel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("duel.vs", ["n": d.other.name])).font(.subheadline.weight(.semibold))
                Spacer()
                Text(status(d)).font(.caption).foregroundStyle(Theme.fg3)
            }
            if d.status == "active" || d.status == "done" {
                let mx = max(1, d.me.km, d.other.km)
                bar(L("duel.you"), d.me.km, mx, Theme.cyan)
                bar(d.other.name, d.other.km, mx, Theme.violet)
                if d.status == "done" {
                    Pill(text: d.me.km == d.other.km ? L("duel.tie") : d.iWin ? L("duel.won") : L("duel.lost"),
                         tone: d.iWin ? .ok : d.me.km == d.other.km ? .neutral : .warn)
                }
            }
            if d.status == "pending" {
                if d.mine == "b" {
                    HStack {
                        Button(L("duel.accept")) { Task { await app.profiles.act(d, "accept") } }.buttonStyle(.gyraPrimary)
                        Button(L("duel.decline")) { Task { await app.profiles.act(d, "decline") } }.buttonStyle(.gyraSecondary)
                    }
                } else {
                    Button(L("duel.cancel")) { Task { await app.profiles.act(d, "cancel") } }.font(.subheadline)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func bar(_ label: String, _ km: Double, _ mx: Double, _ c: Color) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 80, alignment: .leading).lineLimit(1)
            Meter(value: km / mx, color: c)
            Text("\(nf(km, 1)) km").font(.num(13)).frame(width: 64, alignment: .trailing)
        }
    }

    private func status(_ d: ProfileService.Duel) -> String {
        switch d.status {
        case "pending": return d.mine == "b" ? L("duel.invited") : L("duel.waiting")
        case "active": return d.endDate.map { L("duel.until", ["d": dateString($0, "d MMM HH:mm")]) } ?? ""
        case "declined": return L("duel.declined")
        default: return L("duel.over")
        }
    }
}

// MARK: - Trophée du mois

struct SeasonCard: View {
    let trips: [Trip]

    static func parse(_ id: String) -> (Int, Int)? {
        let p = id.dropFirst().split(separator: "_")
        guard p.count == 2, let y = Int(p[0]), let m = Int(p[1]) else { return nil }
        return (y, m)
    }

    static func title(year: Int, month: Int) -> String {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        let d = Calendar.current.date(from: c) ?? .now
        return L("season.name", ["m": dateString(d, "MMMM yyyy"), "t": L("season.t\(month)")])
    }

    var body: some View {
        let s = SeasonTrophy.current(trips)
        let earned = SeasonTrophy.earned(trips)
        let end = Calendar.current.dateInterval(of: .month, for: .now)?.end ?? .now
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    CapLabel(L("season.cap"))
                    Text(L("season.t\(s.month)")).font(.headline)
                }
                Spacer()
                Image(systemName: s.done ? "checkmark.seal.fill" : "calendar.badge.clock").font(.title2)
                    .foregroundStyle(s.done ? Theme.ok : Theme.warn)
            }
            Text(L("season.d\(s.month)")).font(.subheadline).foregroundStyle(Theme.fg2)
            Meter(value: s.progress, color: s.done ? Theme.ok : Theme.warn)
            HStack {
                Text("\(nf(min(s.have, s.need), s.unit == "km" ? 1 : 0)) / \(nf(s.need)) \(s.unit)").font(.caption).foregroundStyle(Theme.fg2)
                Spacer()
                Text(s.done ? L("season.won") : L("season.left", ["d": nf(max(0, end.timeIntervalSinceNow / 86_400).rounded(.up))]))
                    .font(.caption.weight(.semibold)).foregroundStyle(s.done ? Theme.ok : Theme.warn)
            }
            if !earned.isEmpty {
                Text(L("season.count", ["n": earned.count])).font(.caption).foregroundStyle(Theme.fg3)
            }
        }
        .padding(16).pane()
    }
}

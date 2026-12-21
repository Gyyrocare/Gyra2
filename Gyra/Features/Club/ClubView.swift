import MapKit
import SwiftData
import SwiftUI

struct ClubView: View {
    @Environment(AppState.self) private var app
    @State private var segment = 0

    var body: some View {
        ScreenScroll {
            HStack(alignment: .center) {
                LargeTitle(title: L("tab.club"), subtitle: L("club.name"))
                Button { withAnimation(.snappy) { segment = 3 } } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 17))
                        .frame(width: 44, height: 44).pane(22, interactive: true)
                        .overlay(alignment: .topTrailing) {
                            if app.chat.dmUnread > 0 {
                                Text("\(app.chat.dmUnread)").font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.red, in: Capsule()).offset(x: 4, y: -4)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("club.chat"))
                ProfileButton()
            }
            // Tous les onglets visibles, sur deux lignes si besoin (rien de caché à droite).
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), spacing: 8)], spacing: 8) {
                Group {
                    ForEach([(0, "club.rank", "trophy"), (1, "club.rides", "person.3"), (5, "clb.tab", "person.3.sequence"), (2, "club.troph", "medal"),
                             (3, "club.chat", "bubble.left.and.bubble.right"), (4, "club.ads", "tag")], id: \.0) { i, key, icon in
                        Button { withAnimation(.snappy) { segment = i } } label: {
                            VStack(spacing: 5) {
                                Image(systemName: icon).font(.title3)
                                Text(L(key))
                                if i == 3, app.chat.dmUnread > 0 {
                                    Text("\(app.chat.dmUnread)").font(.caption2.bold()).foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.red, in: Capsule())
                                }
                            }
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(6).frame(maxWidth: .infinity, minHeight: 70)
                            .foregroundStyle(segment == i ? Theme.ink : Theme.fg2)
                            .background(segment == i ? Theme.cyan : Theme.ink3, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(segment == i ? .isSelected : [])
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch segment {
            case 0: RankingSection()
            case 1: GroupRidesSection()
            case 2: TrophiesSection()
            case 3: DiscussionsSection()
            case 5: ClubsSection()
            default: AdsSection()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - Classement

struct RankingSection: View {
    @Environment(AppState.self) private var app
    @State private var members: [ClubMember] = []
    @State private var profileOf: ProfileTarget?
    /// 0 = classement général (tous les membres), 1 = classement des clubs.
    @State private var scope = 0
    @State private var period = "month"
    @State private var clubSort = 0
    @State private var clubRanks: [ClubService.ClubRank] = []
    @State private var openClub: ClubService.ClubRank?
    @State private var modelAvg: Double?
    @Query(sort: \Trip.start, order: .reverse) private var allTrips: [Trip]
    private var trips: [Trip] { allTrips.filter { !$0.tags.contains("edited") } }

    /// Tes chiffres réels du mois, tirés de tes trajets.
    private var monthCard: some View {
        let cal = Calendar.current
        let month = trips.filter { cal.isDate($0.start, equalTo: .now, toGranularity: .month) }
        let km = month.reduce(0) { $0 + $1.distanceKm }
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text(L("club.myMonth")).font(.headline); Spacer(); Pill(text: dateString(.now, "MMMM"), tone: .violet) }
            HStack {
                KV(label: L("club.km"), value: nf(km, km < 100 ? 1 : 0), unit: " km")
                KV(label: L("club.trips"), value: "\(month.count)")
                KV(label: L("club.best"), value: "\(TrophiesSection.longestStreak(month.map(\.start)))", unit: " " + L("club.days"))
            }
        }
        .padding(16).pane()
    }

    var body: some View {
        VStack(spacing: 14) {
            monthCard
            ChallengesCard()

            // Classement général (tout le monde y est d’office) ou comparaison des clubs.
            Picker("", selection: $scope) {
                Text(L("rk.general")).tag(0)
                Text(L("rk.clubs")).tag(1)
            }
            .pickerStyle(.segmented)
            Picker("", selection: $period) {
                Text(L("rk.month")).tag("month")
                Text(L("rk.year")).tag("year")
                Text(L("rk.all")).tag("all")
            }
            .pickerStyle(.segmented)

            if scope == 1 { clubsBoard } else {

            if members.isEmpty {
                infoCard(icon: "person.3.fill", tone: .violet, title: L("club.emptyT"), body: L("club.emptyB"))
            }

            if members.count >= 3 {
                HStack(alignment: .bottom, spacing: 8) {
                    podium(members[1], rank: 2, height: 80)
                    podium(members[0], rank: 1, height: 104)
                    podium(members[2], rank: 3, height: 64)
                }
                .padding(16).pane()
            }

            if !members.isEmpty { VStack(spacing: 0) {
                ForEach(Array(members.enumerated()), id: \.element.id) { i, m in
                    HStack(spacing: 12) {
                        Avatar(name: name(m), color: AvatarColors.at(m.colorIndex), isMe: m.isMe, userID: m.userID, avatarVer: m.avatarVer)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(i + 1). \(name(m))\(m.medals > 0 ? "  🏅\(m.medals)" : "")").font(.system(size: 15, weight: .medium))
                            Label(L("club.streak", ["n": m.streak]), systemImage: "flame").font(.system(size: 12.5)).foregroundStyle(Theme.fg3)
                        }
                        Spacer()
                        Text("\(nf(m.km)) km").font(.num(15, .medium)).foregroundStyle(Theme.fg2)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .contentShape(Rectangle())
                    .onTapGesture { if let id = m.userID { profileOf = ProfileTarget(id: id, name: name(m)) } }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(m.userID != nil ? .isButton : [])
                }
            }
            .pane() }
            }

            DuelsCard()

            if let me = members.first(where: \.isMe) {
                infoCard(icon: "flame.fill", tone: .red, title: L("club.myStreak", ["n": me.streak]), body: L("club.streakB"))
            }
            if let modelAvg {
                infoCard(icon: "chart.xyaxis.line", tone: .cyan, title: L("club.compare"),
                    body: L("club.compareB", ["m": app.currentWheel.model, "c": nf(app.battery.whPerKm, 1), "o": nf(modelAvg, 1)]))
            }
        }
        .task(id: period) {
            clubRanks = await app.clubs.ranking(period: period)
        }
        .sheet(item: $openClub) { c in NavigationStack { ClubDetailView(clubID: c.id, name: c.name, period: period) } }
        .task(id: period) {
            app.publishStats()
            while !Task.isCancelled {
                members = await app.tracking.refreshLeaderboard(period: period)
                modelAvg = await app.cloud.modelComparison(model: app.currentWheel.model)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .sheet(item: $profileOf) { t in MemberProfileView(target: t).presentationDetents([.large]) }
    }

    private func name(_ m: ClubMember) -> String { m.isMe ? L("you") : m.name }

    /// Clubs comparés : km cumulés, moyenne par membre ou membres actifs.
    private var clubsBoard: some View {
        let sorted: [ClubService.ClubRank] = {
            switch clubSort {
            case 1: return clubRanks.sorted { $0.avg > $1.avg }
            case 2: return clubRanks.sorted { ($0.active ?? 0, $0.km) > ($1.active ?? 0, $1.km) }
            default: return clubRanks.sorted { $0.km > $1.km }
            }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $clubSort) {
                Text(L("rk.sortKm")).tag(0)
                Text(L("rk.sortAvg")).tag(1)
                Text(L("rk.sortActive")).tag(2)
            }
            .pickerStyle(.segmented)
            if sorted.isEmpty {
                infoCard(icon: "person.3.sequence.fill", tone: .violet, title: L("rk.noClubT"), body: L("rk.noClubB"))
            } else {
                let top = max(1, sorted.first.map { clubSort == 1 ? $0.avg : clubSort == 2 ? Double($0.active ?? 0) : $0.km } ?? 1)
                VStack(spacing: 0) {
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { i, c in
                        let v = clubSort == 1 ? c.avg : clubSort == 2 ? Double(c.active ?? 0) : c.km
                        Button { openClub = c } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(i + 1). \(c.name)").font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                    Text(clubSort == 2 ? "\(c.active ?? 0) / \(c.members)" : "\(nf(v, clubSort == 1 ? 1 : 0)) km")
                                        .font(.num(15, .medium)).foregroundStyle(Theme.fg2)
                                }
                                Meter(value: v / top, color: i == 0 ? Theme.warn : Theme.violet)
                                Text(L("rk.clubLine", ["c": c.city ?? "", "m": c.members, "a": c.active ?? 0, "v": nf(c.avg, 1)]))
                                    .font(.caption).foregroundStyle(Theme.fg3)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .pane()
            }
        }
    }

    private func podium(_ m: ClubMember, rank: Int, height: CGFloat) -> some View {
        VStack(spacing: 6) {
            Avatar(name: name(m), color: AvatarColors.at(m.colorIndex), isMe: m.isMe, size: 54, userID: m.userID, avatarVer: m.avatarVer)
            Text(name(m)).font(.caption.bold())
            VStack(spacing: 2) {
                Text("\(rank)").font(.num(26, .bold, width: .expanded))
                Text("\(nf(m.km)) km").font(.caption2).foregroundStyle(Theme.fg3)
            }
            .padding(.top, 10)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
            .background(rank == 1 ? AnyShapeStyle(LinearGradient(colors: [Theme.red.opacity(0.22), Theme.red.opacity(0.04)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Theme.pane2),
                        in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 8, bottomTrailingRadius: 8, topTrailingRadius: 16))
        }
        .contentShape(Rectangle())
        .onTapGesture { if let id = m.userID { profileOf = ProfileTarget(id: id, name: name(m)) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(m.userID != nil ? .isButton : [])
    }
}

func infoCard(icon: String, tone: Tone, title: String, body: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
        IconTile(icon: icon, tone: tone)
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(body).font(.subheadline).foregroundStyle(Theme.fg2)
        }
        Spacer(minLength: 0)
    }
    .padding(16).pane()
}

// MARK: - Sorties de groupe

struct GroupRidesSection: View {
    @Environment(AppState.self) private var app
    @State private var live: [ClubMember] = []
    @State private var rides: [GroupRide] = []
    @State private var proposing = false
    @State private var pwRide: GroupRide?
    @State private var pwText = ""

    var body: some View {
        VStack(spacing: 14) {
            GroupAlertButton()
            if !live.isEmpty { VStack(spacing: 0) {
                Map(interactionModes: []) {
                    UserAnnotation()
                    ForEach(live) { m in
                        if let c = m.coordinate { Annotation("", coordinate: c) { Avatar(name: m.isMe ? L("you") : m.name, color: AvatarColors.at(m.colorIndex), size: 26, userID: m.userID, avatarVer: m.avatarVer) } }
                    }
                }
                .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: 190)
                .overlay(alignment: .topLeading) { Pill(text: "● " + L("grp.live"), tone: .crit).padding(12) }
                ForEach(live.filter { !$0.isMe }) { m in
                    Button {
                        app.followMember = m.id
                        app.selectedTab = 1
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(name: m.name, color: AvatarColors.at(m.colorIndex), size: 34, userID: m.userID, avatarVer: m.avatarVer)
                                .overlay { if m.alert != nil { Circle().strokeBorder(Theme.crit, lineWidth: 3).padding(-3) } }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.alert.map { "\(m.name) · \(L("alert.\($0)"))" } ?? m.name).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(m.alert != nil ? Theme.crit : Theme.fg)
                                Text(L("fol.row", ["v": nf(m.speed), "b": nf(m.battery), "r": nf(m.rangeKm)])).font(.caption).foregroundStyle(Theme.fg2)
                            }
                            Spacer()
                            Label(L("fol.start"), systemImage: "location.fill").font(.caption.bold()).foregroundStyle(Theme.cyan)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
                if let behind = behindMember {
                    HStack(alignment: .top, spacing: 12) {
                        IconTile(icon: "person.2.fill", tone: .warn)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("grp.behind", ["n": behind.0, "d": behind.1])).font(.headline)
                            Text(L("grp.behindB")).font(.subheadline).foregroundStyle(Theme.fg2)
                        }
                        Spacer()
                    }
                    .padding(16)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 28))
            .pane() }

            IntercomCard()

            GroupedList {
                ToggleRow(icon: "house.fill", tone: .ok, title: L("home.title"),
                          subtitle: L("home.body", ["n": app.settings.contacts.first?.name ?? "—", "h": clockString(Date().addingTimeInterval(22 * 60))]),
                          isOn: Binding(get: { app.settings.goingHomeAuto }, set: { app.settings.goingHomeAuto = $0 }))
                ToggleRow(icon: "location.fill", tone: .cyan, title: L("grp.share"), subtitle: L("grp.shareB"),
                          isOn: Binding(get: { app.settings.shareLocationWhenConnected }, set: {
                              app.settings.shareLocationWhenConnected = $0
                              if !$0 { app.tracking.stopSharing() }
                          }))
                ToggleRow(icon: "speaker.wave.2.fill", tone: .violet, title: L("gv.title"), subtitle: L("gv.sub"),
                          isOn: Binding(get: { app.groupVoice }, set: { app.groupVoice = $0 }))
                ToggleRow(icon: "wrench.and.screwdriver.fill", tone: .red, title: L("fl.share"), subtitle: L("fl.shareB"),
                          isOn: Binding(get: { app.fleetSharing }, set: { app.fleetSharing = $0 }))
            }

            AlbumsSection()
            HStack {
                SectionHeader(title: L("grp.next"))
                Spacer()
                Button {
                    if app.account.isSignedIn { proposing = true }
                    else { app.toast(.warn, "person.crop.circle.badge.plus", L("chat.needT"), L("grp.needAccount")) }
                } label: { Label(L("grp.propose"), systemImage: "plus.circle.fill").font(.subheadline.bold()) }
                    .tint(Theme.violet)
            }
            if rides.isEmpty {
                infoCard(icon: "calendar", tone: .violet, title: L("grp.emptyT"), body: L("grp.emptyB"))
            }
            // Sorties de la communauté (club Gyrocare) et de tes clubs.
            ForEach(rides.filter { r in r.club == TrackingHub.club || app.clubs.myClubs.contains(where: { c in c.id == r.club }) }) { r in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(r.title).font(.headline)
                            Text(dateString(r.date, "EEEE d MMMM HH:mm")).font(.subheadline).foregroundStyle(Theme.fg2)
                        }
                        Spacer(); IconTile(icon: "calendar", tone: .violet)
                    }
                    HStack {
                        Label(r.meetingPoint, systemImage: "mappin").font(.subheadline).foregroundStyle(Theme.fg2)
                        Spacer()
                        if r.club != TrackingHub.club { Pill(text: app.clubs.name(of: r.club), tone: .violet, icon: "person.3.fill") }
                    }
                    if r.routeID != nil {
                        Label("\(r.routeName ?? L("gpx.route"))\(r.routeKm.map { " · " + nf($0, 1) + " km" } ?? "")",
                              systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
                            .font(.subheadline).foregroundStyle(Theme.cyan)
                    }
                    if r.locked { Label(L("lk.locked"), systemImage: "lock.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.warn) }
                    // Rejoindre en direct : avant le départ, ou en retard pendant la sortie.
                    let inside = app.balade?.rideID == r.id.uuidString
                    let started = r.date <= .now
                    Button {
                        if inside { app.leaveBalade() }
                        else if !app.account.isSignedIn { app.toast(.warn, "person.crop.circle.badge.plus", L("chat.needT"), L("grp.needAccount")) }
                        else {
                            Task {
                                let res = await app.joinBalade(r)
                                if res.needsPassword { pwRide = r } else if let e = res.error { app.toast(.warn, "exclamationmark.triangle", e) }
                            }
                        }
                    } label: {
                        Label(inside ? L("bl.leave") : started ? L("bl.joinLate") : L("bl.join"),
                              systemImage: inside ? "xmark" : started ? "figure.run" : "figure.wave")
                    }
                    .buttonStyle(.gyraPrimary)
                    NavigationLink { AlbumView(ride: r.id.uuidString, title: r.title) } label: {
                        Label(L("alb.open"), systemImage: "photo.on.rectangle.angled")
                    }
                    .buttonStyle(.gyraSecondary)
                    ForEach(r.participants) { p in
                        HStack {
                            Avatar(name: p.name, color: AvatarColors.at(p.colorIndex), size: 30, userID: p.userID, avatarVer: p.avatarVer)
                            VStack(alignment: .leading) {
                                Text(p.name).font(.subheadline.weight(.medium))
                                Text(L("grp.bat", ["b": nf(p.battery), "r": nf(p.rangeKm)])).font(.caption).foregroundStyle(Theme.fg3)
                            }
                            Spacer()
                            if let eta = p.eta, eta > Date().addingTimeInterval(-1800) {
                                Pill(text: eta <= .now ? L("live.there") : L("live.etaIn", ["m": nf(max(1, eta.timeIntervalSinceNow / 60))]), tone: .cyan)
                            } else {
                                Pill(text: p.rangeKm >= 30 ? L("grp.ok") : L("grp.short"), tone: p.rangeKm >= 30 ? .ok : .warn)
                            }
                        }
                    }
                    if let c = r.coordinate {
                        let d = app.location.location.map { $0.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) }
                        HStack {
                            Link(destination: URL(string: "http://maps.apple.com/?daddr=\(c.latitude),\(c.longitude)")!) {
                                Label(d.map { L("live.go", ["d": $0 < 1000 ? "\(Int($0)) m" : String(format: "%.1f km", $0 / 1000)]) } ?? L("live.goNoDist"),
                                      systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            }
                            .buttonStyle(.gyraSecondary)
                            // J’arrive : heure d’arrivée estimée à 18 km/h de moyenne jusqu’au rendez-vous.
                            Button {
                                let eta = Date().addingTimeInterval((d ?? 0) / 1000 / 18 * 3600)
                                Task { if let e = await app.tracking.setJoined(r.id, joined: true, name: app.intercom.riderName, battery: app.truePercent, rangeKm: app.rangeKm, eta: eta) { app.toast(.warn, "exclamationmark.triangle", e) } }
                                app.toast(.ok, "figure.wave", L("live.comingT"), L("live.etaIn", ["m": nf(max(1, eta.timeIntervalSinceNow / 60))]))
                                Task { rides = await app.cloud.upcomingRides() }
                            } label: { Label(L("live.coming"), systemImage: "figure.wave") }
                            .buttonStyle(.gyraPrimary)
                        }
                    }
                    let isIn = app.tracking.isJoined(r.id)
                    Button {
                        Task { if let e = await app.tracking.setJoined(r.id, joined: !isIn, name: app.intercom.riderName, battery: app.truePercent, rangeKm: app.rangeKm) { app.toast(.warn, "exclamationmark.triangle", e) } }
                        if !isIn {
                            Notifier.schedule(r.title, L("grp.reminder"), at: r.date.addingTimeInterval(-3600), id: "ride-\(r.id)")
                            app.toast(.ok, "calendar.badge.checkmark", L("grp.joinedT"), L("grp.reminder"))
                        }
                        Task { rides = await app.cloud.upcomingRides() }
                    } label: { Label(isIn ? L("grp.joined") : L("grp.join"), systemImage: isIn ? "checkmark" : "plus") }
                    .buttonStyle(.gyraPrimary)
                    if r.organizer || app.account.user?.isModerator == true {
                        Button(L("grp.cancel"), role: .destructive) {
                            Task { if let e = await app.tracking.cancelRide(r.id) { app.toast(.warn, "exclamationmark.triangle", e) } }
                            Task { rides = await app.cloud.upcomingRides() }
                        }
                        .font(.subheadline).frame(maxWidth: .infinity)
                    }
                }
                .padding(16).pane()
            }
        }
        .task {
            while !Task.isCancelled {
                live = await app.cloud.liveGroup()
                rides = await app.cloud.upcomingRides()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .alert(L("lk.askT"), isPresented: Binding(get: { pwRide != nil }, set: { if !$0 { pwRide = nil } })) {
            SecureField(L("lk.field"), text: $pwText)
            Button(L("lk.enter")) {
                if let r = pwRide {
                    let pw = pwText
                    Task {
                        let res = await app.joinBalade(r, password: pw)
                        if let e = res.error { app.toast(.warn, "lock.fill", e) }
                    }
                }
                pwText = ""; pwRide = nil
            }
            Button(L("cancel"), role: .cancel) { pwText = ""; pwRide = nil }
        } message: { Text(L("lk.askB")) }
        .sheet(isPresented: $proposing) {
            ProposeRideSheet { title, date, place, here, routeID in
                Task {
                    if let e = await app.tracking.proposeRide(title: title, date: date, meetingPoint: place,
                                                              at: here ? app.location.location?.coordinate : nil, routeID: routeID,
                                                              password: ProposeRideSheet.takePassword()) {
                        app.toast(.warn, "exclamationmark.triangle", e)
                    }
                    rides = await app.cloud.upcomingRides()
                }
            }
            .presentationDetents([.medium])
        }
    }

    /// Membre le plus en retard (distance à toi).
    private var behindMember: (String, String)? {
        guard !live.isEmpty, let me = app.location.location else { return nil }
        let others = live.filter { !$0.isMe }.compactMap { m -> (String, Double)? in
            guard let c = m.coordinate else { return nil }
            return (m.name, me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)))
        }
        guard let far = others.max(by: { $0.1 < $1.1 }), far.1 > 250 else { return nil }
        return (far.0, nf((far.1 / 50).rounded() * 50))
    }
}

// MARK: - Trophées

struct TrophiesSection: View {
    @Query private var allTrips: [Trip]
    private var trips: [Trip] { allTrips.filter { !$0.tags.contains("edited") } }
    @Query private var hazards: [HazardReport]
    @Query private var maintenance: [MaintenanceRecord]
    @State private var storyImage: UIImage?

    @Environment(AppState.self) private var app
    @Query private var incidents: [Incident]
    @State private var selected: Trophy?

    private var trophies: [Trophy] {
        TrophyCatalog.build(trips: trips, hazards: hazards, maintenance: maintenance,
                            incidents: incidents.count, hasContact: !app.settings.contacts.isEmpty)
    }

    var body: some View {
        let list = trophies
        VStack(spacing: 14) {
            SeasonCard(trips: trips)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading) {
                        CapLabel(L("tr.count"))
                        HStack(alignment: .firstTextBaseline) { Text("\(list.filter(\.unlocked).count)").font(.num(34)); Text("/ \(list.count)").foregroundStyle(Theme.fg3) }
                    }
                    Spacer(); IconTile(icon: "trophy.fill", tone: .violet)
                }
                if let next = list.filter({ !$0.unlocked && $0.progress > 0 }).max(by: { $0.progress < $1.progress }) {
                    Button { selected = next } label: {
                        HStack(spacing: 12) {
                            TrophyBadge(trophy: next, size: 34)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("tr.next", ["t": L("tr.\(next.id)")])).font(.subheadline.weight(.semibold))
                                Meter(value: next.progress, color: next.color)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16).pane()

            ForEach(Trophy.Category.allCases, id: \.self) { cat in
                let items = list.filter { $0.category == cat }
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(L("cat.\(cat.rawValue)"), systemImage: cat.icon).font(.headline)
                        Spacer()
                        Text("\(items.filter(\.unlocked).count) / \(items.count)").font(.num(13)).foregroundStyle(Theme.fg3)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 14) {
                        ForEach(items) { t in
                            Button { selected = t } label: {
                                VStack(spacing: 6) {
                                    TrophyBadge(trophy: t)
                                    Text(L("tr.\(t.id)")).font(.system(size: 11)).foregroundStyle(t.unlocked ? Theme.fg2 : Theme.fg3)
                                        .multilineTextAlignment(.center).lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(t.unlocked ? L("tr.unlocked") : L("tr.locked"))
                        }
                    }
                }
                .padding(16).pane()
            }

            SectionHeader(title: L("yr.title"))
            story.frame(height: 520)
            if let storyImage {
                ShareLink(item: Image(uiImage: storyImage), preview: SharePreview(L("yr.title"), image: Image(uiImage: storyImage))) {
                    Label(L("yr.share"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.gyraPrimary)
            }
            infoCard(icon: "book.fill", tone: .neutral, title: L("log.title"), body: journal)
        }
        .onAppear { storyImage = Documents.image(story.frame(width: 360, height: 640)) }
        .sheet(item: $selected) { t in TrophyDetail(trophy: t).presentationDetents([.medium]) }
    }

    private var story: some View {
        let year = Calendar.current.component(.year, from: .now)
        let mine = trips.filter { Calendar.current.component(.year, from: $0.start) == year }
        let km = mine.reduce(0) { $0 + $1.distanceKm }
        let night = mine.filter { Calendar.current.component(.hour, from: $0.start) >= 21 }.reduce(0) { $0 + $1.minutes } / 60
        return VStack(alignment: .leading) {
            HStack { Wordmark(size: 26); Spacer(); CapLabel("\(year)", color: Theme.fg) }
            Spacer()
            CapLabel(L("yr.km"), color: Theme.fg)
            Text(nf(km)).font(.num(92, .bold, width: .compressed))
            Text(L("yr.line", ["r": mine.count, "h": nf(night)])).font(.headline)
            Spacer()
            HStack {
                KV(label: L("yr.best"), value: nf(mine.map(\.distanceKm).max() ?? 0, 1), unit: " km")
                KV(label: L("yr.streak"), value: "\(Self.longestStreak(mine.map(\.start)))", unit: " j")
                KV(label: "CO₂", value: "−\(nf(km * 0.13))", unit: " kg")
            }
            HStack {
                KV(label: L("yr.days"), value: "\(Set(mine.map { Calendar.current.startOfDay(for: $0.start) }).count)")
                KV(label: L("yr.zones"), value: "\(TrophyCatalog.geo(mine).zones)")
                KV(label: L("yr.trophies"), value: "\(trophies.filter(\.unlocked).count)")
                KV(label: L("yr.top"), value: nf(mine.map(\.maxSpeed).max() ?? 0), unit: " km/h")
            }
        }
        .padding(24)
        .background {
            ZStack {
                Color(hex: 0x0A0B10)
                RadialGradient(colors: [Theme.red.opacity(0.55), .clear], center: .init(x: 0.8, y: 0.1), startRadius: 0, endRadius: 320)
                RadialGradient(colors: [Theme.cyan.opacity(0.35), .clear], center: .init(x: 0.1, y: 0.9), startRadius: 0, endRadius: 300)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.line2))
    }

    /// Journal de bord du mois, rédigé à partir des trajets.
    private var journal: String {
        let cal = Calendar.current
        let month = trips.filter { cal.isDate($0.start, equalTo: .now, toGranularity: .month) }
        let km = month.reduce(0) { $0 + $1.distanceKm }
        let club = month.filter { $0.tags.contains("club") }.count
        let rain = month.filter { $0.tags.contains("rain") }.count
        let best = month.map(\.score).max() ?? 0
        return L("log.auto", ["km": nf(km), "n": month.count, "c": club, "r": rain, "s": best])
    }

    static func longestStreak(_ dates: [Date]) -> Int {
        let cal = Calendar.current
        let days = Set(dates.map { cal.startOfDay(for: $0) }).sorted()
        var best = 0, cur = 0
        var prev: Date?
        for d in days {
            if let p = prev, cal.dateComponents([.day], from: p, to: d).day == 1 { cur += 1 } else { cur = 1 }
            best = max(best, cur); prev = d
        }
        return best
    }
}

struct Hexagon: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.25))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.75))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.75))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.25))
            p.closeSubpath()
        }
    }
}

/// Intercom de groupe : maintenir pour parler, ou micro ouvert mains libres (détection de voix).
struct IntercomCard: View {
    @Environment(AppState.self) private var app
    @State private var name = ""
    @State private var channel = ""
    @State private var internet = true
    @State private var sensitivity = 0.6
    @FocusState private var editing: Bool
    @FocusState private var editingChannel: Bool

    var body: some View {
        let ic = app.intercom
        VStack(spacing: 14) {
            HStack {
                Text(L("ic.title")).font(.headline)
                Spacer()
                Pill(text: ic.peers.isEmpty ? L("ic.alone") : L("ic.peers", ["n": ic.peers.count]), tone: ic.peers.isEmpty ? .neutral : .ok)
            }
            ZStack {
                Circle().fill(RadialGradient(colors: [Theme.violet.opacity(ic.sending ? 0.6 : 0.35), Theme.violet.opacity(0.08)], center: .center, startRadius: 0, endRadius: 60))
                Circle().strokeBorder(Theme.violet.opacity(ic.talking ? 0.9 : 0.45), lineWidth: ic.talking ? 2 : 1)
                Image(systemName: ic.talking ? "mic.fill" : "mic").font(.system(size: 40)).foregroundStyle(Theme.violet)
            }
            .frame(width: 120, height: 120)
            .scaleEffect(ic.sending ? 1.08 : 1)
            .shadow(color: Theme.violet.opacity(ic.sending ? 0.7 : 0), radius: 30)
            .animation(.snappy, value: ic.sending)
            .onLongPressGesture(minimumDuration: 30, maximumDistance: 60) {} onPressingChanged: { p in
                withAnimation(.snappy) { p ? ic.startTalking() : ic.stopTalking() }
            }
            .accessibilityLabel(L("ic.hold"))

            Text(status).font(.subheadline).foregroundStyle(Theme.fg2).multilineTextAlignment(.center)
                .contentTransition(.opacity)

            Button {
                withAnimation(.snappy) { app.toggleIntercom() }
            } label: {
                Label(ic.openMic ? L("ic.openStop") : L("ic.openStart"), systemImage: ic.openMic ? "mic.slash.fill" : "waveform")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent).tint(ic.openMic ? Theme.red : Theme.violet)

            if ic.openMic {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("ic.sens")).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(sensitivity < 0.35 ? L("ic.sensLow") : sensitivity > 0.7 ? L("ic.sensHigh") : L("ic.sensMid"))
                            .font(.caption).foregroundStyle(Theme.fg2)
                    }
                    Slider(value: $sensitivity, in: 0...1).tint(Theme.violet)
                        .onChange(of: sensitivity) { _, v in app.intercom.sensitivity = v }
                    Text(L("ic.sensB")).font(.caption).foregroundStyle(Theme.fg3)
                }
            }

            if ic.micDenied {
                Text(L("ic.micDenied")).font(.footnote).foregroundStyle(Theme.warn).multilineTextAlignment(.center)
            }
            if !ic.members.isEmpty {
                VStack(spacing: 0) {
                    ForEach(ic.members) { m in
                        HStack(spacing: 10) {
                            Image(systemName: ic.speaker == m.name ? "waveform" : "person.fill")
                                .foregroundStyle(ic.speaker == m.name ? Theme.violet : Theme.fg3).frame(width: 22)
                            Text(m.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Pill(text: m.isLocal ? L("ic.viaLocal") : L("ic.viaNet"), tone: m.isLocal ? .ok : .cyan)
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "number").foregroundStyle(Theme.fg3)
                TextField(L("ic.channel"), text: $channel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editingChannel)
                    .submitLabel(.done)
                    .onSubmit { saveChannel() }
                if editingChannel { Button(L("ic.save")) { saveChannel() }.font(.subheadline.bold()) }
            }
            .padding(12)
            .background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            Text(L("ic.channelB")).font(.caption).foregroundStyle(Theme.fg3).frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(netTone.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("ic.internet")).font(.subheadline.weight(.semibold))
                    Text(netText).font(.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
                Toggle(L("ic.internet"), isOn: $internet).labelsHidden().tint(Theme.ok)
            }
            .onChange(of: internet) { _, on in app.intercom.internetOn = on }

            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle").foregroundStyle(Theme.fg3)
                TextField(L("ic.name"), text: $name)
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { save() }
                if editing { Button(L("ic.save")) { save() }.font(.subheadline.bold()) }
            }
            .padding(12)
            .background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            Text(L("ic.nameB")).font(.caption).foregroundStyle(Theme.fg3).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity).padding(16).pane()
        .onAppear {
            name = ic.riderName
            channel = ic.channel
            internet = ic.internetOn
            sensitivity = ic.sensitivity
            ic.join()
        }
    }

    private var status: String {
        let ic = app.intercom
        if let who = ic.speaker { return L("ic.speaking", ["n": who]) }
        if ic.sending { return L("ic.talking") }
        if ic.openMic { return L("ic.openListening") }
        return L("ic.mode")
    }

    private var netTone: Tone {
        guard app.intercom.internetOn else { return .neutral }
        switch app.intercom.netState {
        case .online: return .ok
        case .connecting: return .warn
        case .offline: return .crit
        }
    }

    private var netText: String {
        guard app.intercom.internetOn else { return L("ic.netOff") }
        switch app.intercom.netState {
        case .online: return L("ic.netOn", ["h": MQTTConfig.current.host])
        case .connecting: return L("ic.netWait")
        case .offline: return L("ic.netDown")
        }
    }

    private func saveChannel() {
        editingChannel = false
        app.intercom.channel = channel
        channel = app.intercom.channel
        app.tracking.setChannel(channel)
        app.toast(.violet, "number", L("ic.channelSet", ["c": channel]))
    }

    private func save() {
        editing = false
        app.intercom.riderName = name
        app.intercom.rejoin()
        name = app.intercom.riderName
    }
}

/// Proposer une sortie au club (publiée sur MQTT, visible par tous les membres).
struct ProposeRideSheet: View {
    /// titre, date, lieu, rendez-vous ici, tracé choisi (identifiant de parcours)
    /// Tracé déjà choisi (identifiant, nom), par exemple reçu de Komoot.
    var presetRoute: (String, String)? = nil
    var onCreate: (String, Date, String, Bool, String?) -> Void
    @Environment(AppState.self) private var app
    @State private var here = true
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var place = ""
    @State private var date = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
    @State private var importing = false
    @State private var routeID: String?
    @State private var routeName: String?
    @State private var busy = false
    @State private var password = ""
    /// Mot de passe saisi (transmis à la création de la sortie, puis oublié).
    static var lastPassword: String?
    static func takePassword() -> String? { defer { lastPassword = nil }; return lastPassword }
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("grp.propose")).font(.title3.bold())
                TextField(L("grp.pTitle"), text: $title)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                TextField(L("grp.pPlace"), text: $place)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                DatePicker(L("grp.pDate"), selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                Toggle(L("live.here"), isOn: $here).font(.subheadline)
                // Balade privée : mot de passe à donner aux participants (facultatif).
                SecureField(L("lk.set"), text: $password)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                    .onChange(of: password) { _, v in ProposeRideSheet.lastPassword = v.isEmpty ? nil : v }
                // Tracé de la balade : import GPX (Komoot : « Télécharger » → GPX) ou parcours déjà partagé.
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("gpx.route")).font(.subheadline.weight(.semibold))
                    if let routeName {
                        HStack {
                            Label(routeName, systemImage: "point.bottomleft.forward.to.point.topright.scurvepath").font(.subheadline)
                            Spacer()
                            Button { routeID = nil; self.routeName = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fg3) }
                                .accessibilityLabel(L("a11y.clear"))
                        }
                    }
                    Button { importing = true } label: { Label(busy ? L("gpx.busy") : L("gpx.import"), systemImage: "square.and.arrow.down") }
                        .buttonStyle(.gyraSecondary).disabled(busy)
                    Text(L("gpx.howto")).font(.caption).foregroundStyle(Theme.fg3)
                    if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
                }
                .padding(14).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 16))
                Button(L("grp.pSend")) {
                    onCreate(title.trimmingCharacters(in: .whitespaces), date, place.trimmingCharacters(in: .whitespaces), here, routeID)
                    dismiss()
                }
                .buttonStyle(.gyraPrimary)
                .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty || place.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(20)
        }
        .onAppear {
            if let p = presetRoute, routeID == nil { routeID = p.0; routeName = p.1; if title.isEmpty { title = p.1 } }
        }
        .sheet(isPresented: $importing) {
            RouteFilePicker(onPick: { url in importing = false; pickedFile(url) }, onCancel: { importing = false })
                .ignoresSafeArea()
        }
    }

    /// Fichier choisi (copie locale) : lu, publié comme parcours et attaché à la sortie.
    private func pickedFile(_ url: URL) {
            Task {
                busy = true; error = nil
                guard let gpx = GPXOpen.read(url) else {
                    error = L("gpx.bad"); busy = false; return
                }
                let name = gpx.name
                let r = await app.community.uploadRoute(name: name, points: gpx.points)
                if let id = r.id {
                    routeID = id
                    routeName = "\(name) · \(nf(GPXImport.km(gpx.points), 1)) km"
                    if title.isEmpty { title = name }
                } else { error = r.error }
                busy = false
            }
    }
}

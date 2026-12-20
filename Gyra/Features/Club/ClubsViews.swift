import MapKit
import PhotosUI
import SwiftUI

// MARK: - Clubs régionaux

struct ClubsSection: View {
    @Environment(AppState.self) private var app
    @State private var creating = false
    @State private var search = ""

    var body: some View {
        let all = app.clubs.clubs
        let mine = all.filter { $0.mine == true }
        let others = all.filter { $0.mine != true && (search.isEmpty || "\($0.name) \($0.city ?? "")".localizedCaseInsensitiveContains(search)) }
        VStack(alignment: .leading, spacing: 14) {
            infoCard(icon: "person.3.sequence.fill", tone: .violet, title: L("clb.title"), body: L("clb.lead"))
            if app.account.isSignedIn {
                Button { creating = true } label: { Label(L("clb.create"), systemImage: "plus") }.buttonStyle(.gyraPrimary)
            } else {
                Text(L("clb.needAccount")).font(.subheadline).foregroundStyle(Theme.fg3)
            }
            if !mine.isEmpty {
                SectionHeader(title: L("clb.mine"))
                VStack(spacing: 0) { ForEach(mine) { c in row(c) } }.pane()
            }
            SectionHeader(title: L("clb.all"))
            TextField(L("clb.search"), text: $search)
                .padding(.horizontal, 14).frame(height: 44).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            VStack(spacing: 0) { ForEach(others) { c in row(c) } }.pane()
        }
        .task { await app.clubs.refresh() }
        .sheet(isPresented: $creating) { CreateClubSheet().presentationDetents([.medium]) }
    }

    private func row(_ c: ClubService.Club) -> some View {
        NavigationLink { ClubDetailView(clubID: c.id, name: c.name) } label: {
            HStack(spacing: 12) {
                IconTile(icon: c.id == "gyrocare" ? "wrench.and.screwdriver.fill" : "person.3.fill", tone: c.mine == true ? .violet : .neutral)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.subheadline.weight(.semibold))
                    Text("\(c.city ?? "") · \(L("clb.members", ["n": c.members ?? 0]))").font(.caption).foregroundStyle(Theme.fg3)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct CreateClubSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var city = ""
    @State private var desc = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("clb.create")).font(.title3.bold())
            field(L("clb.name"), $name)
            field(L("clb.city"), $city)
            field(L("clb.desc"), $desc)
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
            Button(L("clb.createGo")) {
                Task {
                    error = await app.clubs.create(name: name, city: city, description: desc)
                    if error == nil { dismiss() }
                }
            }
            .buttonStyle(.gyraPrimary)
            .disabled(name.trimmingCharacters(in: .whitespaces).count < 3 || city.trimmingCharacters(in: .whitespaces).count < 2)
            Spacer()
        }
        .padding(20)
    }
    private func field(_ p: String, _ b: Binding<String>) -> some View {
        TextField(p, text: b).padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ClubDetailView: View {
    let clubID: String
    let name: String
    /// Période du classement du club (mois, année, depuis toujours).
    @State var period = "month"
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ClubService.Detail?
    @State private var msg: String?
    @State private var profileOf: ProfileTarget?
    @State private var proposing = false

    var body: some View {
        ScreenScroll {
            LargeTitle(title: detail?.club.name ?? name, subtitle: detail?.club.city)
            if let d = detail {
                if let desc = d.club.description, !desc.isEmpty { Text(desc).font(.subheadline).foregroundStyle(Theme.fg2) }
                HStack {
                    KV(label: L("clb.membersT"), value: "\(d.members.count)")
                    KV(label: L("rk.\(period)"), value: nf(d.monthKm), unit: " km")
                    KV(label: L("clb.founder"), value: d.club.owner ?? "—")
                }
                .padding(16).pane()
                if app.account.isSignedIn {
                    if d.mine {
                        NavigationLink { ConversationView(channelID: d.channel, title: d.club.name) } label: {
                            Label(L("clb.chat"), systemImage: "bubble.left.and.bubble.right.fill")
                        }
                        .buttonStyle(.gyraPrimary)
                        Button { proposing = true } label: { Label(L("clb.ride"), systemImage: "calendar.badge.plus") }
                            .buttonStyle(.gyraSecondary)
                        if d.club.ownerID == app.account.user?.id {
                            Button(L("clb.delete"), role: .destructive) { Task { msg = await app.clubs.delete(clubID); if msg == nil { dismiss() } } }
                                .font(.subheadline)
                        } else {
                            Button(L("clb.leave")) { Task { msg = await app.clubs.leave(clubID); await load() } }.font(.subheadline)
                        }
                    } else {
                        Button { Task { msg = await app.clubs.join(clubID); await load() } } label: { Label(L("clb.join"), systemImage: "person.badge.plus") }
                            .buttonStyle(.gyraPrimary)
                    }
                }
                if let msg { Text(msg).font(.caption).foregroundStyle(Theme.warn) }

                let rides = app.tracking.upcomingRides.filter { $0.club == clubID }
                if !rides.isEmpty {
                    SectionHeader(title: L("clb.rides"))
                    ForEach(rides) { r in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(r.title).font(.subheadline.weight(.semibold))
                                Text(dateString(r.date, "EEEE d MMMM HH:mm") + " · " + r.meetingPoint).font(.caption).foregroundStyle(Theme.fg3)
                            }
                            Spacer()
                            Text("\(r.participants.count) 👤").font(.caption)
                        }
                        .padding(14).pane()
                    }
                }

                SectionHeader(title: L("clb.ranking"))
                Picker("", selection: $period) {
                    Text(L("rk.month")).tag("month"); Text(L("rk.year")).tag("year"); Text(L("rk.all")).tag("all")
                }
                .pickerStyle(.segmented)
                VStack(spacing: 0) {
                    ForEach(Array(d.members.enumerated()), id: \.element.id) { i, m in
                        HStack(spacing: 12) {
                            Avatar(name: m.name, color: AvatarColors.at(TrackingHub.color(m.id)), size: 34, userID: m.id, avatarVer: m.avatarVer)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(i + 1). \(m.name)\(m.role == "owner" ? " ★" : "")").font(.system(size: 15, weight: .medium))
                                Text(L("clb.total", ["k": nf(m.totalKm)])).font(.caption).foregroundStyle(Theme.fg3)
                            }
                            Spacer()
                            Text("\(nf(m.km, 1)) km").font(.num(15, .medium)).foregroundStyle(Theme.fg2)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .contentShape(Rectangle())
                        .onTapGesture { profileOf = ProfileTarget(id: m.id, name: m.name) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint(L("a11y.profile", ["n": m.name]))
                    }
                }
                .pane()
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: period) { await load() }
        .sheet(item: $profileOf) { t in MemberProfileView(target: t).presentationDetents([.large]) }
        .sheet(isPresented: $proposing) {
            ProposeRideSheet { title, date, place, here, routeID in
                Task {
                    if let e = await app.tracking.proposeRide(title: title, date: date, meetingPoint: place,
                                                              at: here ? app.location.location?.coordinate : nil, club: clubID, routeID: routeID, password: ProposeRideSheet.takePassword()) {
                        app.toast(.warn, "exclamationmark.triangle", e)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func load() async { detail = await app.clubs.detail(clubID, period: period) }
}

// MARK: - Albums photo des sorties

struct AlbumView: View {
    let ride: String
    let title: String
    @Environment(AppState.self) private var app
    @State private var photos: [ClubService.Photo] = []
    @State private var picks: [PhotosPickerItem] = []
    @State private var uploading = 0
    @State private var opened: ClubService.Photo?
    @State private var error: String?

    var body: some View {
        ScreenScroll {
            LargeTitle(title: title, subtitle: L("alb.sub", ["n": photos.count]))
            if app.account.isSignedIn {
                PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .images) {
                    Label(uploading > 0 ? L("alb.sending", ["n": uploading]) : L("alb.add"), systemImage: "photo.badge.plus")
                }
                .buttonStyle(.gyraPrimary)
                .disabled(uploading > 0)
                Text(L("alb.where")).font(.caption).foregroundStyle(Theme.fg3)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
            let geo = photos.filter { $0.lat != nil }
            if !geo.isEmpty {
                Map {
                    ForEach(geo) { p in
                        Annotation("", coordinate: .init(latitude: p.lat!, longitude: p.lon!)) {
                            Button { opened = p } label: { PhotoThumb(photo: p, size: 40) }.buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 22))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(photos) { p in
                    Button { opened = p } label: { PhotoThumb(photo: p, size: 110) }.buttonStyle(.plain)
                }
            }
        }
        .task { photos = await app.clubs.photos(ride: ride) }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            Task {
                uploading = items.count
                let here = app.location.location.map { ($0.coordinate.latitude, $0.coordinate.longitude) }
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        error = await app.clubs.upload(data, ride: ride, rideTitle: title, caption: "", fallback: here)
                    }
                    uploading -= 1
                }
                picks = []
                photos = await app.clubs.photos(ride: ride)
            }
        }
        .sheet(item: $opened) { p in PhotoDetail(photo: p) { photos.removeAll { x in x.id == p.id } } }
    }
}

struct PhotoThumb: View {
    let photo: ClubService.Photo
    var size: CGFloat
    var body: some View {
        AsyncImage(url: photo.url) { img in img.resizable().scaledToFill() } placeholder: { Theme.pane2 }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size > 60 ? 12 : 8))
            .overlay(RoundedRectangle(cornerRadius: size > 60 ? 12 : 8).strokeBorder(.white.opacity(size > 60 ? 0 : 0.9), lineWidth: 2))
    }
}

struct PhotoDetail: View {
    let photo: ClubService.Photo
    var onDelete: () -> Void
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 12) {
            AsyncImage(url: photo.url) { img in img.resizable().scaledToFit() } placeholder: { ProgressView() }
                .frame(maxWidth: .infinity, maxHeight: 520)
            HStack {
                Avatar(name: photo.author, color: AvatarColors.at(TrackingHub.color(photo.userID ?? "")), size: 30,
                       userID: photo.userID, avatarVer: photo.authorAvatarVer)
                VStack(alignment: .leading) {
                    Text(photo.author).font(.subheadline.weight(.semibold))
                    Text(dateString(Date(timeIntervalSince1970: photo.created), "d MMMM HH:mm")).font(.caption).foregroundStyle(Theme.fg3)
                }
                Spacer()
                if photo.userID == app.account.user?.id || app.account.user?.isModerator == true {
                    Button(role: .destructive) {
                        Task { if await app.clubs.deletePhoto(photo) { onDelete(); dismiss() } }
                    } label: { Image(systemName: "trash") }
                    .accessibilityLabel(L("a11y.delete"))
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.vertical, 20)
        .background(Theme.ink2)
        .presentationDetents([.large])
    }
}

/// Albums des sorties passées (une sortie = un album), même après la fin de la sortie.
struct AlbumsSection: View {
    @Environment(AppState.self) private var app
    @State private var albums: [ClubService.Album] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !albums.isEmpty {
                SectionHeader(title: L("alb.title"))
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(albums) { a in
                            NavigationLink { AlbumView(ride: a.ride, title: a.title ?? L("alb.title")) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    AsyncImage(url: a.cover.flatMap { URL(string: "https://gyrocare.be/api/gyra/photos/\($0)/img") }) { i in
                                        i.resizable().scaledToFill()
                                    } placeholder: { Theme.pane2 }
                                    .frame(width: 130, height: 100).clipShape(RoundedRectangle(cornerRadius: 14))
                                    Text(a.title ?? "—").font(.caption.weight(.semibold)).lineLimit(1)
                                    Text(L("alb.count", ["n": a.count])).font(.caption2).foregroundStyle(Theme.fg3)
                                }
                                .frame(width: 130)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .task { albums = await app.clubs.albums() }
    }
}

import MapKit
import PhotosUI
import SwiftData
import SwiftUI

// MARK: - 9 · Défis du mois

struct Challenge: Identifiable {
    var id: String
    var icon: String
    var have: Double
    var need: Double
    var unit: String
    var done: Bool { have >= need }
    var progress: Double { min(1, have / max(1, need)) }
}

enum Challenges {
    /// Défis du mois en cours, calculés sur tes trajets. Chaque défi réussi = une médaille visible au classement.
    static func month(_ trips: [Trip], now: Date = .now) -> [Challenge] {
        let cal = Calendar.current
        let m = trips.filter { cal.isDate($0.start, equalTo: now, toGranularity: .month) }
        let km = m.reduce(0) { $0 + $1.distanceKm }
        let group = m.filter { $0.tags.contains("club") }.count
        let longest = m.map(\.distanceKm).max() ?? 0
        // Plus longue série de jours d’affilée dans le mois.
        let days = Set(m.map { cal.startOfDay(for: $0.start) }).sorted()
        var best = 0, run = 0
        var prev: Date?
        for d in days {
            if let p = prev, cal.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            best = max(best, run); prev = d
        }
        return [
            Challenge(id: "km", icon: "road.lanes", have: km, need: 200, unit: "km"),
            Challenge(id: "trips", icon: "point.topleft.down.to.point.bottomright.curvepath.fill", have: Double(m.count), need: 15, unit: ""),
            Challenge(id: "group", icon: "person.3.fill", have: Double(group), need: 2, unit: ""),
            Challenge(id: "streak", icon: "flame.fill", have: Double(best), need: 5, unit: L("club.days")),
            Challenge(id: "long", icon: "arrow.up.right", have: longest, need: 25, unit: "km"),
        ]
    }

    static func medals(_ trips: [Trip]) -> Int { month(trips).filter(\.done).count }
}

struct ChallengesCard: View {
    @Query private var allTrips: [Trip]
    private var trips: [Trip] { allTrips.filter { !$0.tags.contains("edited") } }
    var body: some View {
        let list = Challenges.month(trips)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("ch.title", ["m": dateString(.now, "MMMM")])).font(.headline)
                    Text(L("ch.sub")).font(.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
                Text("🏅 \(list.filter(\.done).count)/\(list.count)").font(.num(18))
            }
            ForEach(list) { c in
                HStack(spacing: 12) {
                    Image(systemName: c.done ? "checkmark.seal.fill" : c.icon)
                        .foregroundStyle(c.done ? Theme.ok : Theme.violet).frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("ch.\(c.id)", ["n": nf(c.need)])).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(nf(min(c.have, c.need), c.unit == "km" ? 1 : 0)) / \(nf(c.need)) \(c.unit)").font(.caption).foregroundStyle(Theme.fg2)
                        }
                        Meter(value: c.progress, color: c.done ? Theme.ok : Theme.violet)
                    }
                }
            }
        }
        .padding(16).pane()
    }
}

// MARK: - 8 · Parcours partagés

struct RoutesView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismissSheet
    @State private var mine: [StoredRoute] = LocalRoutes.all()
    /// 0 = base de la communauté, 1 = itinéraires OpenStreetMap à proximité
    @State private var source = 0
    @State private var sort = "near"
    @State private var query = ""
    @State private var lengthFilter = 0
    @State private var routes: [CommunityService.RouteSummary] = []
    @State private var osm: [OSMRoutes.Route] = []
    @State private var loading = true
    @State private var importing = false
    @State private var importMsg: String?

    private var range: (Double, Double) { [(0.0, 10_000.0), (0, 20), (20, 50), (50, 10_000)][lengthFilter] }

    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("rt.title"), subtitle: L("rx.lead"))
            HStack {
                NavigationLink { RoutePlannerView() } label: { Label(L("rp2.title"), systemImage: "pencil.and.outline") }
                    .buttonStyle(.gyraPrimary)
                Button { importing = true } label: { Label(L("rx.import"), systemImage: "square.and.arrow.down") }
                    .buttonStyle(.gyraSecondary)
            }
            if let importMsg { Text(importMsg).font(.caption).foregroundStyle(Theme.fg2) }
            if !mine.isEmpty {
                SectionHeader(title: L("gin.mine"))
                VStack(spacing: 0) {
                    ForEach(mine) { r in
                        HStack(spacing: 12) {
                            IconTile(icon: "doc.text.fill", tone: .cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(nf(r.km, 1)) km · \(dateString(r.date, "d MMM"))").font(.caption).foregroundStyle(Theme.fg3)
                            }
                            Spacer()
                            Button { app.importedRoute = r; app.startRoute(r.detail); app.selectedTab = 1; dismissSheet() } label: {
                                Image(systemName: "location.north.line.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(Theme.cyan)
                            Button { LocalRoutes.remove(r.id); mine = LocalRoutes.all() } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).foregroundStyle(Theme.fg3)
                                .accessibilityLabel(L("a11y.delete"))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
                .pane()
            }
            Picker("", selection: $source) {
                Text(L("rx.community")).tag(0)
                Text(L("rx.marked")).tag(1)
            }
            .pickerStyle(.segmented)
            if source == 0 {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3)
                    TextField(L("rx.search"), text: $query).submitLabel(.search)
                }
                .padding(.horizontal, 14).frame(height: 44).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                Picker("", selection: $sort) {
                    Text(L("rx.near")).tag("near"); Text(L("rt.recent")).tag("recent")
                    Text(L("rx.popular")).tag("popular"); Text(L("rt.week")).tag("week")
                }
                .pickerStyle(.segmented)
                Picker("", selection: $lengthFilter) {
                    Text(L("rx.all")).tag(0); Text("< 20 km").tag(1); Text("20–50 km").tag(2); Text("> 50 km").tag(3)
                }
                .pickerStyle(.segmented)
            } else {
                Text(L("rx.osmLead")).font(.caption).foregroundStyle(Theme.fg3)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3)
                    TextField(L("rx.markedSearch"), text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .padding(.horizontal, 14).frame(height: 44).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            }
            if loading { ProgressView().frame(maxWidth: .infinity).padding(30) }
            else if source == 0 && routes.isEmpty {
                infoCard(icon: "map", tone: .cyan, title: L("rt.emptyT"), body: L("rt.emptyB"))
            } else if source == 1 && osm.isEmpty {
                infoCard(icon: "map", tone: .violet, title: L("rx.osmEmptyT"), body: L("rx.osmEmptyB"))
            }
            VStack(spacing: 0) {
                if source == 0 {
                    ForEach(routes) { r in
                        NavigationLink { RouteDetailView(id: r.id) } label: {
                            HStack(spacing: 12) {
                                Avatar(name: r.author, color: AvatarColors.at(TrackingHub.color(r.userID)), size: 40, userID: r.userID, avatarVer: r.authorAvatarVer)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.name).font(.subheadline.weight(.semibold))
                                    Text("\(nf(r.distanceKm, 1)) km · \(nf(r.durationMin)) min · \(L("rt.diff\(r.difficulty)"))").font(.caption).foregroundStyle(Theme.fg2)
                                    Text(L("rt.by", ["n": r.author, "r": sort == "week" ? (r.weekRides ?? 0) : r.rides])
                                         + (r.startKm.map { " · " + L("rx.from", ["k": nf($0, 1)]) } ?? ""))
                                        .font(.caption2).foregroundStyle(Theme.fg3)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.fg3)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                        if r.id != routes.last?.id { Divider().overlay(Theme.line) }
                    }
                } else {
                    ForEach(osm) { r in
                        NavigationLink { OSMRouteView(route: r) } label: {
                            HStack(spacing: 12) {
                                IconTile(icon: "signpost.right.and.left.fill", tone: .violet)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.name).font(.subheadline.weight(.semibold))
                                    Text("≈ \(nf(r.km, 0)) km\(r.network.isEmpty ? "" : " · " + r.network)\(r.paved.map { " · " + L("rx.paved", ["p": $0]) } ?? "")")
                                        .font(.caption).foregroundStyle(Theme.fg2)
                                    if let me = app.location.location?.coordinate {
                                        Text(L("rx.from", ["k": nf(RangePlanner.dist(me, r.center), 1)])).font(.caption2).foregroundStyle(Theme.fg3)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.fg3)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .pane()
        }
        .task(id: "\(source)-\(sort)-\(lengthFilter)-\(query)") {
            try? await Task.sleep(for: .milliseconds(300))
            loading = true
            if source == 0 {
                routes = await app.community.searchRoutes(query: query, sort: sort, near: app.location.location?.coordinate,
                                                          minKm: range.0, maxKm: range.1)
            } else if let c = app.location.location?.coordinate {
                osm = await OSMRoutes.near(c, query: query)
            }
            loading = false
        }
        .sheet(isPresented: $importing) {
            RouteFilePicker(onPick: { url in importing = false; picked(url) }, onCancel: { importing = false })
                .ignoresSafeArea()
        }
    }

    private func picked(_ url: URL) {
            Task {
                guard let gpx = GPXOpen.read(url) else { importMsg = L("gpx.bad"); return }
                // Même chemin qu’un fichier ouvert depuis Fichiers : gardé sur le téléphone et affiché sur la carte.
                app.receiveGPX(gpx)
                dismissSheet()
            }
    }
}

struct RouteDetailView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var route: CommunityService.RouteDetail?

    var body: some View {
        ScreenScroll {
            if let r = route {
                LargeTitle(title: r.name, subtitle: L("rt.byShort", ["n": r.author]))
                Map(initialPosition: .rect(Self.rect(r.coordinates)), interactionModes: [.pan, .zoom]) {
                    MapPolyline(coordinates: r.coordinates).stroke(Theme.cyan, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    if let s = r.coordinates.first { Annotation("", coordinate: s) { MapBadge(icon: "flag.fill", color: Theme.ok) } }
                    if let e = r.coordinates.last { Annotation("", coordinate: e) { MapBadge(icon: "flag.checkered", color: Theme.red) } }
                }
                .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 24))
                HStack {
                    KV(label: L("fol.dist"), value: nf(r.distanceKm, 1), unit: " km")
                    KV(label: L("rt.duration"), value: nf(r.durationMin), unit: " min")
                    KV(label: L("rt.diff"), value: L("rt.diff\(r.difficulty)"))
                    if let wh = r.whPerKm { KV(label: "Wh/km", value: nf(wh)) }
                }
                .padding(16).pane()
                if !r.description.isEmpty { Text(r.description).font(.subheadline).foregroundStyle(Theme.fg2).frame(maxWidth: .infinity, alignment: .leading) }
                Text(L("rt.rides", ["n": r.rides])).font(.caption).foregroundStyle(Theme.fg3)
                Button {
                    app.startRoute(r)
                    app.selectedTab = 1
                    dismiss()
                } label: { Label(L("rt.follow"), systemImage: "location.north.line.fill") }
                .buttonStyle(.gyraPrimary)
                if r.userID == app.account.user?.id || app.account.user?.isModerator == true {
                    Button(role: .destructive) {
                        Task { if await app.community.deleteRoute(r.id) { dismiss() } }
                    } label: { Label(L("chat.delete"), systemImage: "trash") }
                    .buttonStyle(.gyraSecondary)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .task { route = await app.community.route(id) }
    }

    static func rect(_ c: [CLLocationCoordinate2D]) -> MKMapRect {
        let pts = c.map(MKMapPoint.init)
        guard let f = pts.first else { return .world }
        var r = MKMapRect(origin: f, size: .init(width: 0, height: 0))
        for p in pts { r = r.union(MKMapRect(origin: p, size: .init(width: 0, height: 0))) }
        return r.insetBy(dx: -r.size.width * 0.15 - 300, dy: -r.size.height * 0.15 - 300)
    }
}

/// Publier un de ses trajets comme parcours.
struct ShareRouteSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let trip: Trip
    @State private var name = ""
    @State private var desc = ""
    @State private var difficulty = 1
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("rt.share")).font(.title3.bold())
            if !app.account.isSignedIn {
                Text(L("chat.needB")).font(.subheadline).foregroundStyle(Theme.fg2)
            } else {
                TextField(L("rt.name"), text: $name)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                TextField(L("rt.desc"), text: $desc, axis: .vertical).lineLimit(2...4)
                    .padding(12).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                Picker(L("rt.diff"), selection: $difficulty) {
                    Text(L("rt.diff1")).tag(1); Text(L("rt.diff2")).tag(2); Text(L("rt.diff3")).tag(3)
                }
                .pickerStyle(.segmented)
                if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
                Button {
                    sending = true
                    Task {
                        error = await app.community.share(trip: trip, name: name.trimmingCharacters(in: .whitespaces), description: desc, difficulty: difficulty)
                        sending = false
                        if error == nil { app.toast(.ok, "map.fill", L("rt.shared")); dismiss() }
                    }
                } label: { if sending { ProgressView() } else { Text(L("rt.publish")) } }
                .buttonStyle(.gyraPrimary)
                .disabled(name.trimmingCharacters(in: .whitespaces).count < 3 || sending)
                Text(L("rt.privacy")).font(.caption).foregroundStyle(Theme.fg3)
            }
            Spacer()
        }
        .padding(20)
        .onAppear { name = trip.name }
    }
}

// MARK: - 10 · Petites annonces

struct AdsSection: View {
    @Environment(AppState.self) private var app
    @State private var kind = "sell"
    @State private var ads: [CommunityService.Ad] = []
    @State private var creating = false
    @State private var selected: CommunityService.Ad?

    var body: some View {
        VStack(spacing: 14) {
            Picker("", selection: $kind) {
                Text(L("ad.sell")).tag("sell")
                Text(L("ad.seek")).tag("seek")
            }
            .pickerStyle(.segmented)
            Button {
                creating = true
            } label: { Label(L("ad.new"), systemImage: "plus.circle.fill") }
            .buttonStyle(.gyraSecondary)
            .disabled(!app.account.isSignedIn)
            if !app.account.isSignedIn { Text(L("chat.needB")).font(.caption).foregroundStyle(Theme.fg3) }
            if ads.isEmpty { infoCard(icon: "tag.fill", tone: .violet, title: L("ad.emptyT"), body: L("ad.emptyB")) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(ads) { a in
                    Button { selected = a } label: { AdTile(ad: a) }.buttonStyle(.plain)
                }
            }
        }
        .task(id: kind) { ads = await app.community.ads(kind: kind) }
        .sheet(isPresented: $creating, onDismiss: { Task { ads = await app.community.ads(kind: kind) } }) { NewAdSheet(kind: kind) }
        .sheet(item: $selected, onDismiss: { Task { ads = await app.community.ads(kind: kind) } }) { a in
            NavigationStack { AdDetailView(ad: a) }.presentationDetents([.large])
        }
    }
}

private struct AdTile: View {
    let ad: CommunityService.Ad
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Theme.pane2
                if let u = ad.photoURL {
                    AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { ProgressView() }
                } else {
                    Image(systemName: "tag").font(.title).foregroundStyle(Theme.fg3)
                }
            }
            .frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topLeading) {
                if ad.closed { Pill(text: ad.kind == "sell" ? L("ad.sold") : L("ad.found"), tone: .neutral).padding(6) }
            }
            Text(ad.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack {
                if let p = ad.price { Text("\(nf(p)) €").font(.subheadline.bold()).foregroundStyle(Theme.cyan) }
                Spacer()
                Text(shortTime(Date(timeIntervalSince1970: ad.created))).font(.caption2).foregroundStyle(Theme.fg3)
            }
        }
        .padding(8).pane()
        .opacity(ad.closed ? 0.55 : 1)
    }
}

struct AdDetailView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let ad: CommunityService.Ad

    var body: some View {
        ScreenScroll {
            if let u = ad.photoURL {
                AsyncImage(url: u) { img in img.resizable().scaledToFit() } placeholder: { ProgressView().frame(height: 200) }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
            }
            LargeTitle(title: ad.title, subtitle: ad.price.map { "\(nf($0)) €" })
            if !ad.body.isEmpty { Text(ad.body).font(.body).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: 10) {
                Avatar(name: ad.author, color: AvatarColors.at(TrackingHub.color(ad.userID)), size: 34, userID: ad.userID, avatarVer: ad.authorAvatarVer)
                VStack(alignment: .leading) {
                    Text(ad.author).font(.subheadline.weight(.semibold))
                    Text(dateString(Date(timeIntervalSince1970: ad.created), "d MMMM yyyy")).font(.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
            }
            .padding(12).pane()
            if ad.userID == app.account.user?.id {
                if !ad.closed {
                    Button { Task { if await app.community.closeAd(ad.id) { dismiss() } } } label: {
                        Label(ad.kind == "sell" ? L("ad.markSold") : L("ad.markFound"), systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.gyraPrimary)
                }
            } else if app.account.isSignedIn {
                NavigationLink { ConversationView(channelID: "dm:\(ad.userID)", title: ad.author) } label: {
                    Label(L("ad.contact"), systemImage: "bubble.left.fill")
                }
                .buttonStyle(.gyraPrimary)
            }
            if ad.userID == app.account.user?.id || app.account.user?.isModerator == true {
                Button(role: .destructive) { Task { if await app.community.deleteAd(ad.id) { dismiss() } } } label: {
                    Label(L("chat.delete"), systemImage: "trash")
                }
                .buttonStyle(.gyraSecondary)
            }
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("close")) { dismiss() } } }
    }
}

struct NewAdSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var kind: String
    @State private var title = ""
    @State private var body_ = ""
    @State private var price = ""
    @State private var pick: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("ad.new")).font(.title3.bold())
                Picker("", selection: $kind) { Text(L("ad.sell")).tag("sell"); Text(L("ad.seek")).tag("seek") }.pickerStyle(.segmented)
                PhotosPicker(selection: $pick, matching: .images) {
                    ZStack {
                        Theme.pane2
                        if let photo { Image(uiImage: photo).resizable().scaledToFill() }
                        else { Label(L("ad.photo"), systemImage: "camera.fill").foregroundStyle(Theme.fg2) }
                    }
                    .frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .onChange(of: pick) { _, item in
                    Task { if let d = try? await item?.loadTransferable(type: Data.self) { photo = UIImage(data: d) } }
                }
                TextField(L("ad.titleF"), text: $title)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                TextField(L("ad.price"), text: $price).keyboardType(.decimalPad)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                TextField(L("ad.body"), text: $body_, axis: .vertical).lineLimit(3...8)
                    .padding(12).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
                Button {
                    sending = true
                    Task {
                        error = await app.community.postAd(kind: kind, title: title.trimmingCharacters(in: .whitespaces), body: body_,
                                                           price: Double(price.replacingOccurrences(of: ",", with: ".")), photo: photo)
                        sending = false
                        if error == nil { app.toast(.ok, "tag.fill", L("ad.posted")); dismiss() }
                    }
                } label: { if sending { ProgressView() } else { Text(L("ad.publish")) } }
                .buttonStyle(.gyraPrimary)
                .disabled(title.trimmingCharacters(in: .whitespaces).count < 3 || sending)
                Text(L("ad.rules")).font(.caption).foregroundStyle(Theme.fg3)
            }
            .padding(20)
        }
    }
}

// MARK: - 11 · Endroits utiles

struct PlaceSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let place: CommunityService.Place

    var body: some View {
        let p = app.community.places.first { $0.id == place.id } ?? place
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile(icon: CommunityService.placeIcon(p.kind), tone: .ok)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.title3.bold())
                    Text("\(L("pl.\(p.kind)")) · \(L("rt.byShort", ["n": p.author]))").font(.caption).foregroundStyle(Theme.fg2)
                }
            }
            if !p.note.isEmpty { Text(p.note).font(.subheadline) }
            HStack(spacing: 10) {
                Button { Task { await app.community.vote(p, up: true) } } label: {
                    Label("\(p.up)", systemImage: p.myVote == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                }
                .buttonStyle(.gyraSecondary).disabled(!app.account.isSignedIn)
                Button { Task { await app.community.vote(p, up: false) } } label: {
                    Label("\(p.down)", systemImage: p.myVote == 0 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                }
                .buttonStyle(.gyraSecondary).disabled(!app.account.isSignedIn)
            }
            Text(L("pl.voteB")).font(.caption).foregroundStyle(Theme.fg3)
            Button {
                let item = MKMapItem(placemark: MKPlacemark(coordinate: p.coordinate))
                item.name = p.name
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
            } label: { Label(L("pl.route"), systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
            .buttonStyle(.gyraPrimary)
            if p.userID == app.account.user?.id || app.account.user?.isModerator == true {   // auteur, ou modérateur / administrateur
                Button(role: .destructive) { Task { if await app.community.deletePlace(p) { dismiss() } } } label: {
                    Label(L("chat.delete"), systemImage: "trash")
                }
                .buttonStyle(.gyraSecondary)
            }
            Spacer()
        }
        .padding(20)
    }
}

struct NewPlaceSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let coordinate: CLLocationCoordinate2D
    @State private var kind = "plug"
    @State private var name = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("pl.new")).font(.title3.bold())
            Text(L("pl.newB")).font(.caption).foregroundStyle(Theme.fg2)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(CommunityService.placeKinds, id: \.self) { k in
                        Button { kind = k } label: {
                            Label(L("pl.\(k)"), systemImage: CommunityService.placeIcon(k)).font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).frame(height: 34)
                                .foregroundStyle(kind == k ? Color(hex: 0x07080C) : Theme.fg2)
                                .background(kind == k ? Theme.fg : Theme.pane2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
            TextField(L("pl.name"), text: $name)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            TextField(L("pl.note"), text: $note, axis: .vertical).lineLimit(2...4)
                .padding(12).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
            Button {
                Task {
                    error = await app.community.addPlace(kind: kind, name: name.trimmingCharacters(in: .whitespaces), note: note, at: coordinate)
                    if error == nil { app.toast(.ok, "mappin.circle.fill", L("pl.added")); dismiss() }
                }
            } label: { Text(L("pl.add")) }
            .buttonStyle(.gyraPrimary)
            .disabled(name.trimmingCharacters(in: .whitespaces).count < 2)
            Spacer()
        }
        .padding(20)
    }
}

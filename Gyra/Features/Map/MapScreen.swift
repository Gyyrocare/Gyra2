import MapKit
import SwiftData
import SwiftUI

enum MapLayer: String, CaseIterable, Identifiable {
    case heat, effort, dangers, road, traffic, friends, territory, plugs, parked, rain
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .heat: "point.topleft.down.to.point.bottomright.curvepath"
        case .effort: "gauge.with.dots.needle.67percent"
        case .dangers: "exclamationmark.triangle"
        case .road: "cone"
        case .traffic: "car.2"
        case .friends: "person.2"
        case .territory: "hexagon"
        case .plugs: "powerplug"
        case .parked: "mappin"
        case .rain: "cloud.rain"
        }
    }
}

struct MapScreen: View {
    @Environment(AppState.self) private var app
    @Query(sort: \Trip.start, order: .reverse) private var allTrips: [Trip]
    private var trips: [Trip] { allTrips.filter { !$0.tags.contains("edited") } }
    @Query private var incidents: [Incident]
    @State private var layers: Set<MapLayer> = [.dangers, .road, .friends, .plugs]
    @State private var roadOpen: RoadEvent?
    @State private var reporting = false
    @Environment(\.modelContext) private var ctx
    /// Événement de ta boîte noire touché sur la carte (choc, coupure…), et prise du club touchée.
    @State private var incidentOpen: Incident?
    @State private var socketOpen: String?
    /// Ta position ; en attendant le premier repère, la dernière position connue (Bruxelles seulement si on n’en a aucune).
    @State private var position: MapCameraPosition = .userLocation(fallback: .region(.init(
        center: LocationService.lastKnown ?? .init(latitude: 50.846, longitude: 4.352), span: .init(latitudeDelta: 0.06, longitudeDelta: 0.06))))
    @State private var centeredOnMe = false
    @State private var selected: UUID?
    @State private var showRoutes = false
    @State private var addingPlace = false
    @State private var placeSheet: CommunityService.Place?
    @State private var center: CLLocationCoordinate2D?
    @State private var following = false
    @State private var photoOpen: ClubService.Photo?
    @State private var planning = false
    @State private var hazardToDelete: String?
    @State private var hazardInfo: String?
    @State private var showGroup = false
    @State private var importBusy = false
    @State private var importMsg: String?
    @State private var proposeRoute: (String, String)?
    /// Membres du groupe en direct (mis à jour à chaque position reçue).
    private var friends: [ClubMember] { app.tracking.live }
    private var selectedMember: ClubMember? { friends.first { $0.id == selected } }
    @State private var query = ""
    @State private var destination: MKMapItem?
    @State private var proposedGuide: LocalGuide?
    @State private var searchID = UUID()
    @State private var searchError = ""
    @State private var destinationKm: Double?
    @State private var showRadar = false
    @State private var offlineTiles = false

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            if layers.contains(.heat) {
                ForEach(trips.prefix(30)) { trip in
                    MapPolyline(coordinates: trip.samples.compactMap(Self.coord))
                        .stroke(Theme.red.opacity(0.75), style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
            }
            if layers.contains(.effort), let trip = trips.first {
                let s = trip.samples
                ForEach(Array(zip(s, s.dropFirst()).enumerated()), id: \.offset) { _, pair in
                    if let a = Self.coord(pair.0), let b = Self.coord(pair.1) {
                        MapPolyline(coordinates: [a, b]).stroke(Self.effortColor(pair.1.pwm), lineWidth: 6)
                    }
                }
            }
            if layers.contains(.dangers) {
                // Signalements de la communauté (serveur) : touchez pour voir qui, quand, « Toujours là » ou supprimer.
                ForEach(Array(app.tracking.hazards.keys), id: \.self) { k in
                    if let h = app.tracking.hazards[k] {
                        let kind = HazardKind(kind: h.kind)
                        Annotation("", coordinate: .init(latitude: h.lat, longitude: h.lon)) {
                            Button { hazardInfo = k } label: { MapBadge(icon: kind.icon, color: kind.color) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(kind.label)
                        }
                    }
                }
                // Ta boîte noire (chocs, coupures… enregistrés par ton téléphone, visibles par toi seul).
                ForEach(incidents.filter { $0.latitude != nil }) { i in
                    Annotation("", coordinate: .init(latitude: i.latitude!, longitude: i.longitude!)) {
                        Button { incidentOpen = i } label: { MapBadge(icon: "waveform.path.ecg", color: Theme.crit) }
                            .buttonStyle(.plain)
                    }
                }
            }
            if layers.contains(.road) {
                // Infos routières officielles (travaux, fermetures, voies réduites…) autour de la carte.
                ForEach(app.roadInfo.near(center ?? app.location.location?.coordinate)) { e in
                    Annotation("", coordinate: e.coordinate) {
                        Button { roadOpen = e } label: { MapBadge(icon: e.icon, color: e.color) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(e.label)
                    }
                }
            }
            if layers.contains(.territory) {
                // Territoire des clubs : hexagone coloré du club qui y roule le plus (hachuré si disputé).
                ForEach(app.territory.cells) { c in
                    MapPolygon(coordinates: c.coords)
                        .foregroundStyle(TerritoryService.color(c.club).opacity(c.contested ? 0.18 : 0.32))
                        .stroke(TerritoryService.color(c.club).opacity(0.85), lineWidth: c.contested ? 1 : 1.5)
                }
            }
            if layers.contains(.friends) {
                // Photos des sorties, à l’endroit où elles ont été prises.
                ForEach(app.clubs.mapPhotos.prefix(150)) { p in
                    Annotation("", coordinate: .init(latitude: p.lat ?? 0, longitude: p.lon ?? 0)) {
                        Button { photoOpen = p } label: { PhotoThumb(photo: p, size: 34) }.buttonStyle(.plain)
                    }
                }
                // Sorties à venir : point de rendez-vous et nombre d’inscrits.
                ForEach(app.tracking.upcomingRides.filter { $0.coordinate != nil && $0.date < Date().addingTimeInterval(86_400) }) { r in
                    Annotation(r.title + " · " + clockString(r.date) + " · \(r.participants.count)", coordinate: r.coordinate!) {
                        MapBadge(icon: "flag.checkered", color: Theme.violet)
                    }
                }
                ForEach(friends) { f in
                    if let c = f.coordinate {
                        Annotation(f.isMe ? L("you") : f.name, coordinate: c) {
                            Button {
                                guard !f.isMe else { return }
                                withAnimation(.snappy) { selected = f.id; following = true }
                                follow(f)
                            } label: {
                                VStack(spacing: 2) {
                                    Avatar(name: f.isMe ? L("you") : f.name, color: AvatarColors.at(f.colorIndex), size: selected == f.id ? 38 : 28,
                                           userID: f.userID, avatarVer: f.avatarVer)
                                        .overlay {
                                            if f.alert != nil {
                                                Circle().strokeBorder(Theme.crit, lineWidth: 4).padding(-6)
                                                    .symbolEffect(.pulse)
                                            } else if f.leader {
                                                // Meneur : anneau doré et couronne, visible de loin.
                                                Circle().strokeBorder(Theme.warn, lineWidth: 4).padding(-6)
                                            }
                                        }
                                        .overlay(alignment: .top) {
                                            if f.leader {
                                                Image(systemName: "crown.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.warn)
                                                    .padding(3).background(Theme.ink.opacity(0.85), in: Circle()).offset(y: -20)
                                            }
                                        }
                                        .scaleEffect(f.leader ? 1.25 : 1)
                                    if !f.isMe, f.speed > 1 {
                                        Text("\(nf(f.speed))").font(.system(size: 10, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1)
                                            .background(Theme.ink.opacity(0.85), in: Capsule()).foregroundStyle(Theme.cyan)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if layers.contains(.plugs) {
                // Prises partagées par le club : touchez pour voir le nom (et supprimer si modérateur).
                ForEach(Array(app.tracking.sockets.keys), id: \.self) { id in
                    if let s = app.tracking.sockets[id] {
                        Annotation(s.name, coordinate: .init(latitude: s.lat, longitude: s.lon)) {
                            Button { socketOpen = id } label: { MapBadge(icon: "powerplug.fill", color: Theme.ok) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                // Endroits utiles ajoutés par la communauté.
                ForEach(app.community.places) { p in
                    Annotation(p.name, coordinate: p.coordinate) {
                        Button { placeSheet = p } label: { MapBadge(icon: CommunityService.placeIcon(p.kind), color: p.kind == "repair" ? Theme.warn : Theme.ok) }
                            .buttonStyle(.plain)
                    }
                }
            }
            if let r = app.activeRoute {
                MapPolyline(coordinates: r.coordinates).stroke(Theme.cyan, style: .init(lineWidth: 6, lineCap: .round, lineJoin: .round))
                if let e = r.coordinates.last { Annotation("", coordinate: e) { MapBadge(icon: "flag.checkered", color: Theme.red) } }
            }
            if layers.contains(.parked), let w = app.settings.knownWheels.first(where: { $0.lastLatitude != nil }) {
                Annotation(w.model, coordinate: .init(latitude: w.lastLatitude!, longitude: w.lastLongitude!)) { MapBadge(icon: "circle.circle.fill", color: Theme.red) }
            }
            if let d = destination {
                Marker(d.name ?? "", coordinate: d.placemark.coordinate).tint(Theme.cyan)
            }
        }
        // Trafic : plan normal (le plan « atténué » cache les couleurs de circulation).
        .mapStyle(.standard(elevation: .realistic, emphasis: layers.contains(.traffic) ? .automatic : .muted,
                            pointsOfInterest: .excludingAll, showsTraffic: layers.contains(.traffic)))
        .sheet(item: $incidentOpen) { i in incidentCard(i).presentationDetents([.height(250)]) }
        .sheet(item: $roadOpen) { e in roadCard(e).presentationDetents([.height(220)]) }
        .confirmationDialog(socketOpen.flatMap { app.tracking.sockets[$0]?.name } ?? L("ly.plugs"),
                            isPresented: Binding(get: { socketOpen != nil }, set: { if !$0 { socketOpen = nil } }), titleVisibility: .visible) {
            if app.account.user?.isModerator == true {
                Button(L("hz.delete"), role: .destructive) {
                    if let id = socketOpen { app.tracking.removeSocket(id) }
                    socketOpen = nil
                }
            }
            Button(L("close"), role: .cancel) { socketOpen = nil }
        }
        .overlay(alignment: .bottomTrailing) {
            // Signaler (contrôle de police, barrage, accident, bouchon…), comme Waze / Coyote.
            Button { reporting = true } label: {
                Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(Theme.warn.opacity(0.9), in: Circle())
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("hzk.report"))
            .padding(.trailing, 16).padding(.bottom, 200)
        }
        .sheet(isPresented: $reporting) { hazardPicker.presentationDetents([.medium]) }
        .mapControls { MapCompass(); MapScaleView() }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) {
            if let m = selectedMember { memberCard(m) } else if let r = app.activeRoute { routeCard(r) } else { reachCard }
        }
        .onMapCameraChange { ctx in center = ctx.region.center }
        .sheet(isPresented: $offlineTiles) { OfflineTiles() }
        .sheet(isPresented: $showRoutes) { NavigationStack { RoutesView() } }
        .sheet(isPresented: $addingPlace) {
            NewPlaceSheet(coordinate: center ?? app.location.location?.coordinate ?? .init(latitude: 50.846, longitude: 4.352))
                .presentationDetents([.medium])
        }
        .sheet(item: $placeSheet) { p in PlaceSheet(place: p).presentationDetents([.medium]) }
        .onChange(of: selectedMember.flatMap { $0.coordinate.map { "\($0.latitude),\($0.longitude)" } }) { _, _ in
            if following, let m = selectedMember { follow(m) }
        }
        .onAppear {
            if let id = app.followMember {
                app.followMember = nil
                layers.insert(.friends)
                selected = id; following = true
                if let m = selectedMember { follow(m) }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $photoOpen) { p in PhotoDetail(photo: p) {} }
        .sheet(isPresented: $showGroup) { groupList.presentationDetents([.medium, .large]) }
        .sheet(isPresented: Binding(get: { hazardInfo != nil }, set: { if !$0 { hazardInfo = nil } })) {
            if let k = hazardInfo, let h = app.tracking.hazards[k] { hazardCard(k, h).presentationDetents([.height(330)]) }
        }
        .sheet(isPresented: Binding(get: { proposeRoute != nil }, set: { if !$0 { proposeRoute = nil } })) {
            ProposeRideSheet(presetRoute: proposeRoute) { t, date, place, here, routeID in
                Task {
                    if let e = await app.tracking.proposeRide(title: t, date: date, meetingPoint: place,
                                                              at: here ? app.location.location?.coordinate : nil, routeID: routeID, password: ProposeRideSheet.takePassword()) {
                        app.toast(.warn, "exclamationmark.triangle", e)
                    } else { app.toast(.ok, "calendar.badge.checkmark", L("grp.created")) }
                }
            }
            .presentationDetents([.large])
        }
        .confirmationDialog(L("hz.deleteT"), isPresented: Binding(get: { hazardToDelete != nil }, set: { if !$0 { hazardToDelete = nil } }), titleVisibility: .visible) {
            Button(L("hz.delete"), role: .destructive) {
                if let id = hazardToDelete { Task { if let e = await app.tracking.deleteHazard(id) { app.toast(.warn, "exclamationmark.triangle", e) } } }
                hazardToDelete = nil
            }
            Button(L("cancel"), role: .cancel) { hazardToDelete = nil }
        }
        .sheet(isPresented: $planning) { RangePlannerSheet(destination: destination?.placemark.coordinate ?? center, proposal: proposedGuide, destinationName: destination?.name).presentationDetents([.medium, .large]) }
        .task { _ = await app.clubs.photos(ride: nil) }
        // Territoire : chargé quand le calque est actif, et rechargé quand la carte se déplace loin.
        .task(id: layers.contains(.territory) ? "\(Int((center?.latitude ?? 0) * 20)),\(Int((center?.longitude ?? 0) * 20))" : "off") {
            guard layers.contains(.territory), let c = center ?? app.location.location?.coordinate ?? LocationService.lastKnown else { return }
            await app.territory.load(near: c, account: app.account)
            if app.territory.ranking.isEmpty { await app.territory.loadRanking(account: app.account) }
        }
        // Premier repère reçu après l’ouverture de la carte : on s’y centre (une seule fois).
        .onChange(of: app.location.location != nil) { _, has in
            if has, !centeredOnMe, !following, let c = app.location.location?.coordinate {
                centeredOnMe = true
                position = .region(.init(center: c, span: .init(latitudeDelta: 0.04, longitudeDelta: 0.04)))
                position = .userLocation(fallback: .region(.init(center: c, span: .init(latitudeDelta: 0.04, longitudeDelta: 0.04))))
            }
        }
        .sheet(isPresented: $showRadar) { RainRadarSheet(center: app.location.location?.coordinate) }
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("tab.map")).font(.title())
                Spacer()
                Button {
                    layers.insert(.parked)
                    if let w = app.settings.knownWheels.first(where: { $0.lastLatitude != nil }) {
                        withAnimation { position = .region(.init(center: .init(latitude: w.lastLatitude!, longitude: w.lastLongitude!), span: .init(latitudeDelta: 0.01, longitudeDelta: 0.01))) }
                    }
                } label: { Image(systemName: "mappin.and.ellipse").frame(width: 44, height: 44).pane(22, interactive: true) }
                .buttonStyle(.plain)
                .accessibilityLabel(L("map.where"))
                Button { showRoutes = true } label: { Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath").frame(width: 44, height: 44).pane(22, interactive: true) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("rt.title"))
                // Autonomie jusqu’au centre de la carte (ou jusqu’au bout du parcours suivi).
                Button { planning = true } label: { Image(systemName: "battery.75percent").frame(width: 44, height: 44).pane(22, interactive: true) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("rg.title"))
                // Retrouver les membres du groupe en direct (distance, vitesse, batterie).
                Button { showGroup = true } label: {
                    Image(systemName: "person.3.fill").frame(width: 44, height: 44).pane(22, interactive: true)
                        .overlay(alignment: .topTrailing) {
                            let n = app.tracking.live.filter { !$0.isMe }.count
                            if n > 0 {
                                Text("\(n)").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 5)
                                    .background(Theme.violet, in: Capsule()).offset(x: 4, y: -4)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("gm.title"))
                Button {
                    if app.account.isSignedIn { layers.insert(.plugs); addingPlace = true }
                    else { app.toast(.warn, "person.crop.circle.badge.plus", L("chat.needT"), L("pl.needAccount")) }
                } label: { Image(systemName: "plus").frame(width: 44, height: 44).pane(22, interactive: true) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("pl.new"))
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Button { offlineTiles = true } label: {
                        Label(L("ridePlus.offline"), systemImage: "map.fill").font(.subheadline).padding(.horizontal, 12).frame(height: 36).pane(18)
                    }.buttonStyle(.plain)
                    ForEach(MapLayer.allCases) { l in
                        let on = layers.contains(l)
                        Button {
                            if l == .rain { showRadar = true; return }
                            if on {
                                layers.remove(l)
                                if l == .heat { layers.remove(.effort) }
                            } else { layers.insert(l) }
                        } label: {
                            Label(L("ly.\(l.rawValue)"), systemImage: l == .heat && on ? "eye.fill" : l.icon)
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 14).frame(height: 36)
                                .foregroundStyle(on ? Color(hex: 0x07080C) : Theme.fg2)
                                .background { if on { Capsule().fill(Theme.fg) } }
                                .pane(18, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            if layers.contains(.effort) {
                HStack(spacing: 12) {
                    legend(Theme.ok, L("map.lgEasy")); legend(Theme.warn, L("map.lgHard")); legend(Theme.crit, L("map.lgMax"))
                }
                .font(.caption).padding(.horizontal, 12).padding(.vertical, 8).pane(14)
            }
            if layers.contains(.territory) {
                // Légende du territoire : clubs qui possèdent le plus d’hexagones (30 derniers jours).
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("tt.title")).font(.caption.weight(.semibold))
                    if app.territory.ranking.isEmpty {
                        Text(L("tt.empty")).font(.caption2).foregroundStyle(Theme.fg2)
                    } else {
                        ForEach(app.territory.ranking.prefix(3)) { c in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3).fill(TerritoryService.color(c.id)).frame(width: 12, height: 12)
                                Text(c.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(L("tt.cells", ["n": "\(c.cells)"])).foregroundStyle(Theme.fg2).monospacedDigit()
                            }
                            .font(.caption2)
                        }
                    }
                    Text(L("tt.how")).font(.caption2).foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: 300, alignment: .leading).pane(14)
            }
        }
        .padding(.horizontal, 16)
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { Capsule().fill(c).frame(width: 14, height: 4); Text(t) }
    }

    /// Membres du groupe en direct, du plus proche au plus loin : toucher pour le centrer et le suivre, ou y aller.
    private var groupList: some View {
        let me = app.location.location
        let others = app.tracking.live.filter { !$0.isMe && $0.coordinate != nil }
            .map { m -> (ClubMember, Double?) in (m, me.map { $0.distance(from: CLLocation(latitude: m.coordinate!.latitude, longitude: m.coordinate!.longitude)) }) }
            .sorted { a, b in a.0.leader != b.0.leader ? a.0.leader : (a.1 ?? .infinity) < (b.1 ?? .infinity) }
        let leader = others.first { $0.0.leader }?.0
        return NavigationStack {
            List {
                if let b = app.balade { Section { Label(b.title, systemImage: "person.3.sequence.fill").foregroundStyle(Theme.violet) } }
                Section {
                    Toggle(isOn: Binding(get: { app.leading }, set: { app.setLeading($0) })) {
                        Label(L("ld.me"), systemImage: "crown.fill").foregroundStyle(Theme.warn)
                    }
                    if let leader {
                        Button {
                            showGroup = false
                            app.startGuide(leader)
                            selected = leader.id; following = true; follow(leader)
                        } label: { Label(L("ld.follow", ["n": leader.name]), systemImage: "speaker.wave.2.fill") }
                    }
                }
                if others.isEmpty {
                    Text(L("gm.empty")).font(.subheadline).foregroundStyle(Theme.fg3)
                }
                // Identifiant du membre (pas sa place dans la liste) : la liste se retrie toutes les secondes.
                ForEach(others.map { GroupEntry(member: $0.0, distance: $0.1) }) { e in
                    let m = e.member, d = e.distance
                    HStack(spacing: 10) {
                        Avatar(name: m.name, color: AvatarColors.at(m.colorIndex), size: 36, userID: m.userID, avatarVer: m.avatarVer)
                        VStack(alignment: .leading, spacing: 2) {
                            Text((m.leader ? "👑 " : "") + m.name + (m.alert != nil ? " ⚠️" : "")).font(.subheadline.weight(.semibold))
                            Text("\(nf(m.speed)) km/h · \(nf(m.battery)) %" + (d.map { " · " + ($0 < 1000 ? "\(Int($0)) m" : String(format: "%.1f km", $0 / 1000)) } ?? ""))
                                .font(.caption).foregroundStyle(Theme.fg2)
                        }
                        Spacer()
                        Button { app.directions(to: m) } label: { Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").font(.title3) }
                            .buttonStyle(.plain).foregroundStyle(Theme.cyan)
                            .accessibilityLabel(L("a11y.directions", ["n": m.name]))
                    }
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(L("a11y.follow", ["n": m.name]))
                    .onTapGesture {
                        showGroup = false
                        layers.insert(.friends)
                        selected = m.id; following = true; follow(m)
                    }
                }
            }
            .navigationTitle(L("gm.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func follow(_ m: ClubMember) {
        guard let c = m.coordinate else { return }
        withAnimation(.easeInOut(duration: 0.8)) {
            position = .camera(MapCamera(centerCoordinate: c, distance: 1200, heading: 0, pitch: 0))
        }
    }

    /// Fiche d’un membre en sortie : vitesse, batterie, autonomie, distance, et suivi de la caméra.
    private func memberCard(_ m: ClubMember) -> some View {
        let dist: Double? = {
            guard let me = app.location.location, let c = m.coordinate else { return nil }
            return me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        }()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Avatar(name: m.name, color: AvatarColors.at(m.colorIndex), size: 44, userID: m.userID, avatarVer: m.avatarVer)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name).font(.headline)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(m.updated.map { L("fol.ago", ["s": nf(max(0, Date().timeIntervalSince($0)))]) } ?? "—")
                            .font(.caption).foregroundStyle(Theme.fg3)
                    }
                }
                Spacer()
                Button { withAnimation(.snappy) { selected = nil; following = false } } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.fg3)
                }
            }
            HStack {
                KV(label: L("fol.speed"), value: nf(m.speed), unit: " km/h")
                KV(label: L("fol.battery"), value: nf(m.battery), unit: " %")
                KV(label: L("fol.range"), value: nf(m.rangeKm), unit: " km")
                KV(label: L("fol.dist"), value: dist.map { $0 < 1000 ? nf($0) : nf($0 / 1000, 1) } ?? "—", unit: dist.map { $0 < 1000 ? " m" : " km" } ?? "")
            }
            if let a = m.alert {
                Label(L("alert.state", ["k": L("alert.\(a)")]), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold()).foregroundStyle(Theme.crit)
                Button { app.directions(to: m) } label: { Label(L("alert.route"), systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                    .buttonStyle(.gyraPrimary)
            }
            if m.battery > 0, m.battery < 20 {
                Label(L("fol.lowBat", ["n": m.name]), systemImage: "battery.25percent").font(.subheadline).foregroundStyle(Theme.warn)
            }
            Button {
                following.toggle()
                if following { follow(m) }
            } label: {
                Label(following ? L("fol.stop") : L("fol.start"), systemImage: following ? "location.slash.fill" : "location.fill")
            }
            .buttonStyle(GyraButtonStyle(kind: following ? .secondary : .primary))
            // Suis-moi : guidage vocal sur le tracé du membre (le guide du groupe).
            if !m.isMe {
                let guiding = app.guide.guideID == m.id && app.guidingName != nil
                Button {
                    if guiding { app.stopGuide() } else { app.startGuide(m) }
                } label: {
                    Label(guiding ? L("guide.stop") : L("guide.start"), systemImage: guiding ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(GyraButtonStyle(kind: .secondary))
            }
        }
        .padding(16).pane().padding(.horizontal, 12).padding(.bottom, 8)
    }

    /// Fiche d’un danger : auteur, date et heure du signalement, distance ; suppression pour l’auteur et les modérateurs.
    private func hazardCard(_ k: String, _ h: HazardMsg) -> some View {
        let who = app.tracking.hazardAuthor[k]
        let owner = app.tracking.hazardOwner[k]
        let canDelete = owner == app.account.user?.id || app.account.user?.isModerator == true
        let dist = app.location.location.map { $0.distance(from: CLLocation(latitude: h.lat, longitude: h.lon)) }
        let kind = HazardKind(kind: h.kind)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: kind.icon).font(.title2).foregroundStyle(kind.color)
                Text(kind.label).font(.title3.bold())
                Spacer()
            }
            HStack(spacing: 10) {
                Avatar(name: who?.name ?? "?", color: AvatarColors.at(TrackingHub.color(owner ?? k)), size: 40,
                       userID: owner, avatarVer: who?.avatarVer ?? 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("hz.by", ["n": who?.name ?? "?"])).font(.subheadline.weight(.semibold))
                    Text(L("hz.when", ["d": dateString(h.date, "EEEE d MMMM yyyy"), "h": clockString(h.date)]))
                        .font(.subheadline).foregroundStyle(Theme.fg2)
                    Text(h.date.formatted(.relative(presentation: .named)) + (dist.map { " · " + ($0 < 1000 ? "\(Int($0)) m" : String(format: "%.1f km", $0 / 1000)) } ?? ""))
                        .font(.caption).foregroundStyle(Theme.fg3)
                }
            }
            if app.account.isSignedIn {
                // « Toujours là » : n’importe quel membre prolonge le signalement (comme Waze).
                Button {
                    hazardInfo = nil
                    Task {
                        if let e = await app.tracking.confirmHazard(k) { app.toast(.warn, "exclamationmark.triangle", e) }
                        else { app.toast(.ok, "hand.thumbsup.fill", L("hzk.thanks")) }
                    }
                } label: { Label(L("hzk.still"), systemImage: "hand.thumbsup.fill") }
                .buttonStyle(.gyraSecondary)
            }
            if canDelete {
                Button(role: .destructive) { hazardInfo = nil; hazardToDelete = k } label: { Label(L("hz.delete"), systemImage: "trash") }
                    .buttonStyle(.gyraSecondary)
            }
        }
        .padding(20)
    }

    /// Événement de ta boîte noire : cause, date et heure ; tu peux l’effacer.
    private func incidentCard(_ i: Incident) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").font(.title2).foregroundStyle(Theme.crit)
                Text(L("cause.\(i.cause.rawValue)")).font(.title3.bold())
                Spacer()
            }
            Text(L("hz.when", ["d": dateString(i.date, "EEEE d MMMM yyyy"), "h": clockString(i.date)]))
                .font(.subheadline).foregroundStyle(Theme.fg2)
            Text(L("bb.mapNote")).font(.caption).foregroundStyle(Theme.fg3)
            Button(role: .destructive) {
                ctx.delete(i); try? ctx.save(); incidentOpen = nil
            } label: { Label(L("hz.delete"), systemImage: "trash") }
            .buttonStyle(.gyraSecondary)
        }
        .padding(20)
    }

    /// Info routière officielle : type, début, fin, source.
    private func roadCard(_ e: RoadEvent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: e.icon).font(.title2).foregroundStyle(e.color)
                Text(e.label).font(.title3.bold())
                Spacer()
            }
            if let s = e.start {
                Text(L("ri.since", ["d": dateString(s, "EEEE d MMMM") + " · " + clockString(s)])).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            if let x = e.end {
                Text(L("ri.until", ["d": dateString(x, "EEEE d MMMM") + " · " + clockString(x)])).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Text(app.roadInfo.source).font(.caption).foregroundStyle(Theme.fg3)
        }
        .padding(20)
    }

    /// Choix du type de signalement.
    private var hazardPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("hzk.report")).font(.title())
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(HazardKind.allCases) { k in
                    Button { reporting = false; app.reportHazard(k) } label: { HazardKindTile(kind: k) }
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(20)
    }

    /// Parcours suivi : progression, écart au tracé, arrêter.
    private func routeCard(_ r: CommunityService.RouteDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "location.north.line.fill").foregroundStyle(Theme.cyan)
                Text(r.name).font(.headline).lineLimit(1)
                Spacer()
                Button(app.balade != nil ? L("bl.leave") : L("rt.stop")) { if app.balade != nil { app.leaveBalade() } else { app.stopRoute() } }.font(.caption.bold())
            }
            if let trace = app.localTrace {
                DisclosureGroup(L("ridePlus.trace")) {
                    trace.image(at: app.offRoute ? nil : app.routeIndex)
                }
            }
            if let cue = app.turnInstruction, !app.offRoute {
                Label(cue, systemImage: "arrow.triangle.turn.up.right.diamond").font(.headline)
            }
            Meter(value: app.routeProgress, color: app.offRoute ? Theme.warn : Theme.cyan)
            Text(app.offRoute ? L("rt.off") : L("rt.left", ["d": nf(r.distanceKm * (1 - app.routeProgress), 1), "p": nf(app.routeProgress * 100)]))
                .font(.caption).foregroundStyle(app.offRoute ? Theme.warn : Theme.fg2)
            // Tracé GPX importé : l’enregistrer pour la communauté ou en faire une sortie de groupe.
            if let imp = app.importedRoute, imp.id == r.id {
                HStack {
                    Button {
                        Task { importBusy = true; let res = await app.community.uploadRoute(name: imp.name, points: imp.coordinates)
                               importMsg = res.error ?? L("rx.saved"); importBusy = false }
                    } label: { Label(L("rx.save"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(.gyraSecondary).disabled(importBusy || !app.account.isSignedIn)
                    Button {
                        Task { importBusy = true; let res = await app.community.uploadRoute(name: imp.name, points: imp.coordinates)
                               importBusy = false
                               if let id = res.id { proposeRoute = (id, "\(imp.name) · \(nf(imp.km, 1)) km") } else { importMsg = res.error } }
                    } label: { Label(L("gin.rideShort"), systemImage: "person.3.fill") }
                    .buttonStyle(.gyraSecondary).disabled(importBusy || !app.account.isSignedIn)
                }
                if !app.account.isSignedIn { Text(L("gin.needAccount")).font(.caption2).foregroundStyle(Theme.fg3) }
                if let importMsg { Text(importMsg).font(.caption).foregroundStyle(Theme.fg2) }
            }
            // Balade : où en est chacun sur le tracé, avec vitesse et batterie.
            if app.balade != nil {
                let st = app.routeStandings()
                if st.isEmpty { Text(L("bl.nobody")).font(.caption).foregroundStyle(Theme.fg3) }
                ForEach(Array(st.prefix(8).enumerated()), id: \.offset) { _, e in
                    HStack(spacing: 8) {
                        Avatar(name: e.member.isMe ? L("you") : e.member.name, color: AvatarColors.at(e.member.colorIndex), size: 24,
                               userID: e.member.userID, avatarVer: e.member.avatarVer)
                        Text(e.member.isMe ? L("you") : e.member.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(e.km >= 0 ? "\(nf(e.km, 1)) km" : L("bl.off")).font(.caption).foregroundStyle(e.km >= 0 ? Theme.fg2 : Theme.warn)
                        Text("\(nf(e.member.speed)) km/h").font(.caption.monospacedDigit()).foregroundStyle(Theme.cyan)
                        Text("\(nf(e.member.battery)) %").font(.caption.monospacedDigit()).foregroundStyle(Theme.battery(e.member.battery))
                    }
                }
            }
        }
        .padding(16).pane().padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var reachCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("map.reach")).font(.headline)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3)
                TextField(L("map.search"), text: $query).submitLabel(.search).onSubmit { search() }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            GuideOptions(proposed: proposedGuide) { place in
                placeSheet = place
                position = .region(.init(center: place.coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000))
            }
            if !searchError.isEmpty { Text(searchError).font(.caption) }
            if let km = destinationKm, !app.liveRangeAvailable {
                Text("\(destination?.name ?? "") · \(nf(km, 1)) km")
                Text("Autonomie indisponible. Vérifie la liaison et le profil batterie.").font(.caption).foregroundStyle(Theme.fg2)
            } else if let km = destinationKm {
                let r = app.battery.reach(distanceKm: km, extraKg: app.settings.carriedWeightKg)
                HStack {
                    Text("\(destination?.name ?? "") · \(nf(km, 1)) km").font(.subheadline).lineLimit(1)
                    Spacer()
                    Pill(text: r.arrivalPercent > 0 ? L("map.yes", ["v": nf(r.arrivalPercent)]) : L("map.no"),
                         tone: r.arrivalPercent > 15 ? .ok : r.arrivalPercent > 0 ? .warn : .crit)
                }
                Text(r.arrivalPercent >= 30 ? L("map.comfort")
                     : r.arrivalPercent > 0 ? L("map.eco", ["v": nf(r.ecoSpeed ?? 20), "p": "30"])
                     : L("map.noB", ["v": nf(-r.arrivalPercent)]))
                    .font(.subheadline).foregroundStyle(Theme.fg2)
            }
        }
        .padding(16)
        .pane()
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func search() {
        let token = UUID()
        searchID = token
        destination = nil; destinationKm = nil; proposedGuide = nil; searchError = ""
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let c = app.location.location?.coordinate { req.region = .init(center: c, latitudinalMeters: 40_000, longitudinalMeters: 40_000) }
        Task {
            let found = try? await MKLocalSearch(request: req).start().mapItems.first
            guard searchID == token else { return }
            guard let item = found else { searchError = "Destination introuvable. Vérifie le réseau et la recherche."; return }
            destination = item
            let dreq = MKDirections.Request()
            dreq.source = .forCurrentLocation()
            dreq.destination = item
            dreq.transportType = .walking          // les EDM suivent souvent pistes et rues calmes
            let route = try? await MKDirections(request: dreq).calculate().routes.first
            guard searchID == token else { return }
            proposedGuide = route.flatMap { LocalGuide(route: $0, name: item.name ?? query) }
            if proposedGuide == nil { searchError = "Guidage indisponible. Distance approximative." }
            if let route { destinationKm = route.distance / 1000 }
            else if let fix = app.location.location {
                destinationKm = fix.distance(from: CLLocation(latitude: item.placemark.coordinate.latitude, longitude: item.placemark.coordinate.longitude)) * 0.0013
            }
            withAnimation { position = .item(item) }
        }
    }

    static func coord(_ s: TripSample) -> CLLocationCoordinate2D? {
        guard let la = s.lat, let lo = s.lon else { return nil }
        return .init(latitude: la, longitude: lo)
    }

    static func effortColor(_ pwm: Double) -> Color { pwm > 75 ? Theme.crit : pwm > 55 ? Theme.warn : pwm > 35 ? Theme.cyan : Theme.ok }
}

/// Case du choix de signalement.
struct HazardKindTile: View {
    let kind: HazardKind
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: kind.icon).font(.system(size: 24, weight: .semibold)).foregroundStyle(kind.color)
            Text(kind.label).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 78)
        .pane(20, tint: kind.color, interactive: true)
    }
}

struct MapBadge: View {
    let icon: String
    let color: Color
    var body: some View {
        Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Color(hex: 0x07090E))
            .frame(width: 24, height: 24).background(color, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(hex: 0x07090E), lineWidth: 2))
    }
}

enum AvatarColors {
    static let all: [Color] = [Theme.cyan, Theme.red2, Theme.violet, Theme.ok, Theme.warn, Color(hex: 0x7AA2FF), Color(hex: 0xFF8A3D), Theme.fg]
    static func at(_ i: Int) -> Color { all[i % all.count] }
}

// MARK: - Radar de pluie (tuiles RainViewer sur MKMapView)

struct RainRadarSheet: View {
    var center: CLLocationCoordinate2D?
    var body: some View {
        NavigationStack {
            RainRadarMap(center: center ?? .init(latitude: 50.846, longitude: 4.352))
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(L("ly.rain"))
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct RainRadarMap: UIViewRepresentable {
    var center: CLLocationCoordinate2D

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.overrideUserInterfaceStyle = .dark
        map.showsUserLocation = true
        map.delegate = context.coordinator
        map.setRegion(.init(center: center, latitudinalMeters: 60_000, longitudinalMeters: 60_000), animated: false)
        Task {
            // Dernière image radar disponible.
            struct Maps: Decodable { struct R: Decodable { struct F: Decodable { let path: String }; let past: [F] }; let host: String; let radar: R }
            guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "https://api.rainviewer.com/public/weather-maps.json")!),
                  let m = try? JSONDecoder().decode(Maps.self, from: d), let last = m.radar.past.last else { return }
            let overlay = MKTileOverlay(urlTemplate: "\(m.host)\(last.path)/256/{z}/{x}/{y}/2/1_1.png")
            overlay.canReplaceMapContent = false
            await MainActor.run { map.addOverlay(overlay, level: .aboveLabels) }
        }
        return map
    }
    func updateUIView(_ map: MKMapView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay { let r = MKTileOverlayRenderer(tileOverlay: t); r.alpha = 0.7; return r }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

/// Ligne de la liste du groupe : repérée par l’identifiant du membre.
private struct GroupEntry: Identifiable {
    let member: ClubMember
    let distance: Double?
    var id: UUID { member.id }
}

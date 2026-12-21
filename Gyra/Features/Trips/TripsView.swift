import Charts
import MapKit
import SwiftData
import SwiftUI

struct TripsView: View {
    @Environment(AppState.self) private var app
    @Query(sort: \Trip.start, order: .reverse) private var allTrips: [Trip]
    private var trips: [Trip] { allTrips.filter { !$0.tags.contains("edited") } }
    @Query(sort: \Incident.date, order: .reverse) private var incidents: [Incident]
    @State private var segment = 0

    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("tab.trips"))
            Picker(L("tab.trips"), selection: $segment) {
                Text(L("trips.segTrips")).tag(0)
                Text(L("trips.segInc")).tag(1)
            }
            .pickerStyle(.segmented)
            if segment == 0 {
                GroupedList {
                    NavRow(icon: "calendar", tone: .cyan, title: L("ridePlus.calendar")) { RideCalendar(trips: trips) }
                    NavRow(icon: "waveform.path.ecg", tone: app.journal.active == nil ? .neutral : .ok,
                           title: app.journal.active == nil ? "Journal de roue CSV" : "Journal actif · \(app.journal.count) mesures") { JournalView() }
                }
                DisclosureGroup(L("menu.trip")) { TripRecordingControls().padding(.top, 10) }
                    .font(.headline).padding(16).pane()
                let copies = allTrips.filter { $0.tags.contains("edited") }
                if !copies.isEmpty {
                    DisclosureGroup(L("ridePlus.copies")) {
                        ForEach(copies) { item in
                            NavigationLink { TripDetailView(trip: item) } label: { TripRow(trip: item) }
                        }
                    }
                }
                tripList
            } else { incidentList }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var week: [(day: Date, km: Double)] {
        let cal = Calendar.current
        return (0..<7).reversed().map { back in
            let day = cal.startOfDay(for: cal.date(byAdding: .day, value: -back, to: .now)!)
            let km = trips.filter { cal.isDate($0.start, inSameDayAs: day) }.reduce(0) { $0 + $1.distanceKm }
            return (day, km)
        }
    }

    @ViewBuilder private var tripList: some View {
        let w = week
        VStack(alignment: .leading, spacing: 10) {
            CapLabel(L("trips.week"))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(nf(w.reduce(0) { $0 + $1.km }, 1)).font(.num(34))
                Text("km").foregroundStyle(Theme.fg3)
            }
            Chart(w, id: \.day) { d in
                BarMark(x: .value(L("ridePlus.day"), d.day, unit: .day), y: .value("km", d.km))
                    .foregroundStyle(Calendar.current.isDateInToday(d.day) ? Theme.cyan.gradient : Theme.fg3.opacity(0.55).gradient)
                    .cornerRadius(6)
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
            .chartYAxis(.hidden)
            .frame(height: 100)
        }
        .padding(16).pane()

        YearReviewCard(trips: trips)

        if app.isRiding {
            // Trajet en cours : il apparaît dans la liste dès l’arrêt (3 min) ou quand la roue s’éteint.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 12) {
                    IconTile(icon: "record.circle", tone: .red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("trips.live", ["d": nf(app.recorder.distanceKm, 1)])).font(.headline)
                        Text(L("trips.liveB", ["h": clockString(app.recorder.startDate ?? .now)])).font(.subheadline).foregroundStyle(Theme.fg2)
                    }
                    Spacer()
                }
                .padding(16).pane()
            }
        }

        SectionHeader(title: L("trips.recent"))
        if trips.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: "point.topleft.down.to.point.bottomright.curvepath.fill", tone: .cyan)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("trips.emptyT")).font(.headline)
                    Text(L("trips.emptyB")).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                Spacer()
            }
            .padding(16).pane()
        }
        VStack(spacing: 0) {
            ForEach(trips) { trip in
                NavigationLink { TripDetailView(trip: trip) } label: { TripRow(trip: trip) }.buttonStyle(.plain)
                if trip.id != trips.last?.id { Divider().overlay(Theme.line) }
            }
        }
        .pane()
    }

    @ViewBuilder private var incidentList: some View {
        HStack(spacing: 12) {
            IconTile(icon: "shippingbox.fill", tone: .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("bb.title")).font(.headline)
                Text(L("bb.body")).font(.subheadline).foregroundStyle(Theme.fg2)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).pane()
        VStack(spacing: 0) {
            ForEach(incidents) { i in
                NavigationLink { IncidentView(incident: i) } label: {
                    ListRow(icon: "exclamationmark.triangle.fill", tone: i.cause == .obstacle ? .warn : .crit,
                            title: L("cause.\(i.cause.rawValue)"), subtitle: dateString(i.date, "d MMM HH:mm")) {
                        Pill(text: "\(nf(i.speed, 1)) km/h", tone: i.cause == .obstacle ? .warn : .crit)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .pane()
    }
}

struct TripRow: View {
    let trip: Trip
    var body: some View {
        HStack(spacing: 12) {
            RouteThumb(samples: trip.samples).frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                Text(trip.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text("\(dateString(trip.start, "EEE d MMM")) · \(nf(trip.distanceKm, 1)) km · \(durationString(minutes: trip.minutes))")
                    .font(.caption).foregroundStyle(Theme.fg3)
                Chart(Array(trip.samples.prefix(240).enumerated()), id: \.offset) { i, s in
                    LineMark(x: .value("t", i), y: .value("v", s.speed)).foregroundStyle(Theme.cyan).interpolationMethod(.catmullRom)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 120, height: 18)
            }
            Spacer(minLength: 4)
            ScoreRing(score: trip.score)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// Miniature du tracé.
struct RouteThumb: View {
    let samples: [TripSample]
    var color: Color = Theme.red
    var body: some View {
        Canvas { ctx, size in
            let pts = samples.compactMap { s -> CGPoint? in guard let la = s.lat, let lo = s.lon else { return nil }; return CGPoint(x: lo, y: -la) }
            guard pts.count > 1, let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
                  let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return }
            let span = max(maxX - minX, maxY - minY, 1e-6), pad = size.width * 0.18
            let k = (size.width - pad * 2) / span
            var p = Path()
            let offX: CGFloat = (span - (maxX - minX)) * k / 2
            let offY: CGFloat = (span - (maxY - minY)) * k / 2
            for range in TripSample.sections(samples) {
                for i in range {
                guard let lat = samples[i].lat, let lon = samples[i].lon else { continue }
                let q = CGPoint(x: lon, y: -lat)
                let x: CGFloat = pad + (q.x - minX) * k + offX
                let y: CGFloat = pad + (q.y - minY) * k + offY
                let pt = CGPoint(x: x, y: y)
                if i == range.lowerBound { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }
            ctx.stroke(p, with: .color(color), style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .background(Color(hex: 0x0A0D13), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
    }
}

// MARK: - Détail d’un trajet

struct TripDetailView: View {
    let trip: Trip
    @State private var cached: [TripSample]?
    @State private var exportFailed = false
    @State private var gpx: URL?
    @State private var csv: URL?
    @State private var privateCSV: URL?
    @State private var replay: Double? = nil
    @State private var camera: MapCameraPosition = .automatic
    @State private var replayTask: Task<Void, Never>?
    @State private var followHeading: Double = 0
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var movieTask: Task<Void, Never>?
    @State private var movieFailed = false
    @State private var sharingRoute = false

    var body: some View {
        let samples = cached ?? trip.samples
        ScreenScroll {
            LargeTitle(title: trip.name, subtitle: dateString(trip.start, "EEEE d MMMM HH:mm"))
            routeMap(samples).frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 28)).overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Theme.line))
            if samples.contains(where: { $0.lat != nil }) {
                NavigationLink { TripReplay3DView(trip: trip) } label: { Label(L("rp.open"), systemImage: "view.3d") }
                    .buttonStyle(.gyraPrimary)
            }
            stats
            TripInsights(trip: trip, samples: samples)
            if let i = replayIndex(samples) {
                let p = samples[i]
                ReplayReadings(point: p)
            }
            charts(samples)
            whatIf
            scoreCard
            Text("Partage du tracé, GPX et CSV — coordonnées masquées à 250 m du départ, de l’arrivée et du domicile enregistré. Les horaires restent visibles.").font(.caption)
            actions(samples)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { cached = samples }
        .onDisappear { movieTask?.cancel(); replayTask?.cancel(); replay = nil; gpx = nil; csv = nil; privateCSV = nil }
    }

    private func routeMap(_ s: [TripSample]) -> some View {
        let geo = s.indices.filter { MapScreen.coord(s[$0]) != nil }
        let coords = geo.compactMap { MapScreen.coord(s[$0]) }
        let idx = replayIndex(s).flatMap { geo.firstIndex(of: $0) }
        // Pendant le rejeu, la caméra suit le point (zoom rapproché) ; le tracé déjà parcouru est mis en évidence.
        return Map(position: $camera, interactionModes: replay == nil ? [.pan, .zoom] : []) {
            ForEach(TripSample.sections(s), id: \.self) { range in
                let line = s[range].compactMap { MapScreen.coord($0) }
                MapPolyline(coordinates: line).stroke(Theme.cyan.opacity(idx == nil ? 1 : 0.35), style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                if let idx, geo[idx] > range.lowerBound {
                    let end = min(geo[idx] + 1, range.upperBound)
                    MapPolyline(coordinates: s[range.lowerBound..<end].compactMap { MapScreen.coord($0) }).stroke(Theme.cyan, style: .init(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
            }
            if let idx, coords.indices.contains(idx) {
                Annotation("", coordinate: coords[idx]) {
                    VStack(spacing: 3) {
                        if let v = replaySpeed(s) {
                            Text("\(nf(v)) km/h").font(.caption2.weight(.bold)).monospacedDigit()
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.ink.opacity(0.85), in: Capsule())
                        }
                        Circle().fill(Theme.fg).frame(width: 16, height: 16).overlay(Circle().strokeBorder(Theme.cyan, lineWidth: 3))
                            .shadow(color: Theme.cyan, radius: 6)
                    }
                }
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .onChange(of: idx) { _, i in
            // Caméra verrouillée sur le point à chaque pas, sans animation MapKit (les animations rapprochées
            // s’annulent et la carte décrochait) ; cap lissé pour éviter les à-coups.
            guard let i, coords.indices.contains(i) else { return }
            let next = coords[min(coords.count - 1, i + 5)]
            let here = coords[i]
            if next.latitude != here.latitude || next.longitude != here.longitude {
                let target = (atan2(next.longitude - here.longitude, next.latitude - here.latitude) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                let d = (target - followHeading + 540).truncatingRemainder(dividingBy: 360) - 180
                followHeading = (followHeading + d * 0.25 + 360).truncatingRemainder(dividingBy: 360)
            }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { camera = .camera(MapCamera(centerCoordinate: here, distance: 700, heading: followHeading, pitch: 0)) }
        }
    }

    private var stats: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow {
                KV(label: L("k.dist"), value: nf(trip.distanceKm, 1), unit: " km")
                KV(label: L("k.time"), value: durationString(minutes: trip.minutes))
                KV(label: L("k.avg"), value: nf(trip.avgSpeed, 1), unit: " km/h")
            }
            GridRow {
                KV(label: L("k.max"), value: nf(trip.maxSpeed, 1), unit: " km/h")
                KV(label: L("k.cons"), value: nf(trip.whPerKm, 1), unit: " Wh/km")
                KV(label: L("k.score"), value: "\(trip.score)", unit: "/100")
            }
        }
        .padding(16).pane()
    }

    private func charts(_ s: [TripSample]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("trip.speedPwm")).font(.headline)
                Spacer()
                Button { startReplay() } label: { Label(L("trip.replay"), systemImage: "play.fill") }
                    .buttonStyle(GyraButtonStyle(kind: .cyan)).frame(width: 130)
            }
            Chart {
                ForEach(Array(s.enumerated()), id: \.offset) { i, x in
                    AreaMark(x: .value("t", i), y: .value(L("k.speed"), x.speed)).foregroundStyle(Theme.cyan.opacity(0.15))
                    LineMark(x: .value("t", i), y: .value(L("k.speed"), x.speed)).foregroundStyle(Theme.cyan)
                }
                if let i = replayIndex(s) { RuleMark(x: .value("t", i)).foregroundStyle(Theme.fg) }
            }
            // Échelle adaptée à la vitesse max du trajet (arrondie à la dizaine) : la courbe ne sort plus du cadre.
            .chartYScale(domain: 0...max(30, ((s.map(\.speed).max() ?? 0) / 10).rounded(.up) * 10))
            .chartXAxis(.hidden)
            .frame(height: 130)
            .clipped()
            if s.contains(where: { $0.measuredPWM == true }) {
            Chart {
                RectangleMark(yStart: .value("a", 80), yEnd: .value("b", 100)).foregroundStyle(Theme.crit.opacity(0.12))
                ForEach(Array(s.enumerated()), id: \.offset) { i, x in
                    if x.measuredPWM == true {
                    AreaMark(x: .value("t", i), y: .value("PWM", x.pwm)).foregroundStyle(Theme.violet.opacity(0.15))
                    LineMark(x: .value("t", i), y: .value("PWM", x.pwm)).foregroundStyle(Theme.violet)
                    }
                }
                if let i = replayIndex(s) { RuleMark(x: .value("t", i)).foregroundStyle(Theme.fg) }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .frame(height: 90)
            .clipped()
            HStack(spacing: 14) {
                Label(L("k.speed") + " (km/h)", systemImage: "circle.fill").foregroundStyle(Theme.cyan)
                Label("PWM (%)", systemImage: "circle.fill").foregroundStyle(Theme.violet)
                Label(L("trip.danger"), systemImage: "square.fill").foregroundStyle(Theme.crit.opacity(0.6))
            }
            .font(.caption2).labelStyle(.titleAndIcon)
            } else { Text("PWM mesuré indisponible sur ce trajet").font(.caption) }
        }
        .padding(16).pane()
    }

    private func replayIndex(_ s: [TripSample]) -> Int? {
        guard let r = replay, let first = s.first, let last = s.last else { return nil }
        let target = first.t + (last.t - first.t) * r
        var low = 0, high = s.count - 1
        while low < high {
            let mid = (low + high) / 2
            if s[mid].t < target { low = mid + 1 } else { high = mid }
        }
        if low > 0 && target - s[low-1].t < s[low].t - target { low -= 1 }
        return abs(s[low].t - target) <= 2 ? low : nil
    }
    private func replaySpeed(_ s: [TripSample]) -> Double? { replayIndex(s).map { s[$0].speed } }

    /// Rejeu : ~15 s, la carte suit le point ; à la fin, retour à la vue d’ensemble. Toucher à nouveau relance.
    private func startReplay() {
        replayTask?.cancel()
        replay = 0
        replayTask = Task {
            let steps = 300
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 50_000_000)
                if Task.isCancelled { return }
                replay = Double(step) / Double(steps)
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            replay = nil
            withAnimation(.easeInOut(duration: 0.8)) { camera = .automatic }
        }
    }

    private var whatIf: some View {
        let w = TripRecorder.whatIf(trip: trip, speed: 22)
        return HStack(alignment: .top, spacing: 12) {
            IconTile(icon: "bolt.fill", tone: .cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("whatif.title")).font(.headline)
                Text(L("whatif.body", ["t": nf(w.extraMinutes), "e": nf(w.energySavedPct), "r": nf(w.extraRangeKm)])).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer(minLength: 0)
        }
        .padding(16).pane()
    }

    private var scoreCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ScoreRing(score: trip.score, size: 56)
                VStack(alignment: .leading) {
                    Text(L("score.title")).font(.headline)
                    Text(L("score.sub")).font(.subheadline).foregroundStyle(Theme.fg2)
                }
            }
            ForEach(trip.tips, id: \.self) { Label(L($0), systemImage: "checkmark").font(.subheadline).foregroundStyle(Theme.fg2) }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).pane()
    }

    private func actions(_ s: [TripSample]) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                NavigationLink { PostcardView(trip: trip) } label: { Label(L("trip.postcard"), systemImage: "camera") }.buttonStyle(.gyraSecondary)
                Button {
                    if exporting { movieTask?.cancel(); return }
                    exporting = true; movieFailed = false; exportURL = nil
                    movieTask = Task {
                        exportURL = await TelemetryVideo.export(trip: trip)
                        movieFailed = exportURL == nil && !Task.isCancelled
                        exporting = false
                    }
                } label: { Label(exporting ? "Annuler" : L("trip.video"), systemImage: "video") }.buttonStyle(.gyraSecondary)
            }
            GridRow {
                Button { sharingRoute = true } label: { Label(L("rt.share"), systemImage: "point.bottomleft.forward.to.point.topright.scurvepath") }
                    .buttonStyle(.gyraPrimary).gridCellColumns(2)
            }
            .sheet(isPresented: $sharingRoute) { ShareRouteSheet(trip: trip).presentationDetents([.medium, .large]) }
            GridRow {
                if let gpx, let csv {
                    ShareLink(item: gpx) { Label("GPX", systemImage: "square.and.arrow.up") }.buttonStyle(.gyraSecondary)
                    ShareLink(item: csv) { Label("CSV", systemImage: "square.and.arrow.up") }.buttonStyle(.gyraSecondary)
                } else {
                    Button("Préparer GPX et CSV") {
                        gpx = Exporters.gpx(trip)
                        csv = Exporters.csv(trip)
                        exportFailed = gpx == nil || csv == nil
                    }.buttonStyle(.gyraSecondary).gridCellColumns(2)
                }
            }
            GridRow {
                if let privateCSV {
                    ShareLink(item: privateCSV) { Label("CSV sans localisation", systemImage: "square.and.arrow.up") }.buttonStyle(.gyraSecondary).gridCellColumns(2)
                } else {
                    Button("Préparer le CSV sans localisation") {
                        privateCSV = Exporters.csv(trip, locationFree: true)
                        exportFailed = privateCSV == nil
                    }.buttonStyle(.gyraSecondary).gridCellColumns(2)
                }
            }
            if movieFailed { Text("Export vidéo impossible. Vérifie le stockage disponible.") }
            if exportFailed { Text("Création des fichiers impossible. Vérifie le stockage disponible.") }
            if let exportURL {
                GridRow { ShareLink(item: exportURL) { Label(L("ex.videoDone"), systemImage: "square.and.arrow.up") }.buttonStyle(.gyraPrimary).gridCellColumns(2) }
            }
        }
    }
}

// MARK: - Carte postale

struct PostcardView: View {
    let trip: Trip
    @State private var image: UIImage?
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("trip.postcard"), subtitle: L("pc.sub"))
            card.frame(width: 340, height: 425)
            if let image {
                ShareLink(item: Image(uiImage: image), preview: SharePreview(trip.name, image: Image(uiImage: image))) {
                    Label(L("pc.save"), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.gyraPrimary)
            }
        }
        .onAppear { image = Documents.image(card.frame(width: 340, height: 425)) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { BrandMark(size: 26); Wordmark(size: 24); Spacer(); CapLabel(dateString(trip.start, "d MMMM yyyy"), color: Theme.fg2) }
            RouteThumb(samples: SharedRoutePrivacy.filtered(trip.samples, home: SettingsStore.load().home), color: Theme.fg).frame(maxWidth: .infinity).frame(height: 190)
            Text(trip.name).font(.title(22))
            HStack {
                KV(label: L("k.dist"), value: nf(trip.distanceKm, 1), unit: " km")
                KV(label: L("k.time"), value: durationString(minutes: trip.minutes))
                KV(label: L("k.score"), value: "\(trip.score)")
            }
        }
        .padding(22)
        .background {
            ZStack {
                Color(hex: 0x0A0B10)
                RadialGradient(colors: [Theme.red.opacity(0.5), .clear], center: .topTrailing, startRadius: 0, endRadius: 300)
                RadialGradient(colors: [Theme.cyan.opacity(0.3), .clear], center: .bottomLeading, startRadius: 0, endRadius: 280)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.line2))
    }
}

// MARK: - Boîte noire

struct IncidentView: View {
    let incident: Incident
    private func report(_ frames: [[Double]]) -> String {
        var lines = ["Gyra · " + L("cause.\(incident.cause.rawValue)"), incident.date.formatted(),
                     "t_s,vitesse_kmh,pwm_pct,accel_g,tension_V,courant_A"]
        for (i, row) in frames.enumerated() {
            let time = row.count > 3 ? row[3] : Double(i - 600) / 10
            let pwm = row.count > 6 && row[6] == 1 ? String(row[1]) : ""
            let amps = row.count > 7 && row[7] == 1 ? String(row[5]) : ""
            let electrical = row.count > 5 ? "\(row[4]),\(amps)" : ","
            lines.append("\(time),\(row[0]),\(pwm),\(row[2]),\(electrical)")
        }
        return lines.joined(separator: "\n")
    }
    @State private var fallen = false
    var body: some View {
        let w = incident.window.filter { $0.count >= 3 }
        ScreenScroll {
            LargeTitle(title: L("cause.\(incident.cause.rawValue)"), subtitle: dateString(incident.date, "d MMMM HH:mm"))
            VStack(alignment: .leading, spacing: 10) {
                Text(L("bb.window")).font(.headline)
                Chart {
                    ForEach(Array(w.enumerated()), id: \.offset) { i, x in
                        LineMark(x: .value("t", x.count > 3 ? x[3] : Double(i - 600) / 10), y: .value(L("k.speed"), x[0]), series: .value("s", "speed")).foregroundStyle(Theme.cyan)
                        if x.count > 6 && x[6] == 1 {
                            LineMark(x: .value("t", x.count > 3 ? x[3] : Double(i - 600) / 10), y: .value("PWM", x[1] * 0.3), series: .value("s", "pwm")).foregroundStyle(Theme.violet)
                        }
                    }
                    RuleMark(x: .value("t", 0)).foregroundStyle(Theme.crit).lineStyle(.init(dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) { Text(L("bb.event")).font(.caption2).foregroundStyle(Theme.crit) }
                }
                .chartXAxisLabel("s")
                .frame(height: 160)
                Text("\(L("k.speed")) (km/h) · PWM (\(L("bb.scaled")))").font(.caption2).foregroundStyle(Theme.fg3)
            }
            .padding(16).pane()
            IncidentElectrical(frames: w)
            HStack {
                KV(label: L("k.speed"), value: nf(incident.speed, 1), unit: " km/h")
                KV(label: "PWM", value: w.contains { $0.count > 6 && $0[6] == 1 } ? nf(incident.pwm) : "—", unit: " %")
                KV(label: L("bb.shock"), value: nf(incident.shockG, 1), unit: " g")
            }
            .padding(16).pane()
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: "cpu", tone: incident.cause == .obstacle ? .warn : .red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(L("bb.probable")) : \(L("cause.\(incident.cause.rawValue)"))").font(.headline)
                    Text("Hypothèse à vérifier à partir des mesures. La cause exacte reste à confirmer.").font(.subheadline).foregroundStyle(Theme.fg2)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).pane()
            if !w.isEmpty {
                ShareLink(item: report(w)) { Label("Partager le rapport sans position", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.gyraSecondary)
            }
            SectionHeader(title: L("bb.3d"))
            ZStack(alignment: .bottomLeading) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24).fill(LinearGradient(colors: [Color(hex: 0xE9ECF2), Color(hex: 0x9AA1AE)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 64, height: 110).offset(y: -36)
                    Circle().strokeBorder(Color(hex: 0x2B2F3A), lineWidth: 14).frame(width: 120, height: 120)
                    Circle().fill(Color(hex: 0x2A2E39)).frame(width: 50, height: 50)
                }
                .rotation3DEffect(.degrees(-25), axis: (0, 1, 0))
                .rotationEffect(.degrees(fallen ? -78 : 0), anchor: .bottom)
                .offset(y: fallen ? 30 : 0)
                .frame(maxWidth: .infinity, minHeight: 220)
                CapLabel(L("bb.3dSub")).padding(14)
            }
            .pane()
            .onAppear { withAnimation(.easeIn(duration: 1.6).delay(0.6).repeatForever(autoreverses: false)) { fallen = true } }
        }
    }
}

private struct IncidentElectrical: View {
    let frames: [[Double]]
    var body: some View {
        ForEach([4, 5], id: \.self) { column in
            let rows = frames.filter { $0.count > 5 && (column == 4 ? $0[4] > 0 : ($0.count > 7 && $0[7] == 1)) }
            if !rows.isEmpty {
                Text(column == 4 ? "Tension (V)" : "Courant (A)").font(.caption)
                Chart {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        LineMark(x: .value("s", row[3]), y: .value("Mesure", row[column]))
                    }
                    RuleMark(x: .value("s", 0.0)).foregroundStyle(Theme.crit)
                }.frame(height: 95)
            }
        }
    }
}

private struct ReplayReadings: View {
    let point: TripSample
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96))], spacing: 10) {
            Text(nf(point.speed, 1) + " km/h")
            Text(nf(point.voltage, 1) + " V")
            if point.measuredPWM == true { Text("PWM \(nf(point.pwm)) %") }
            if point.currentKnown == true { Text(nf(point.current, 1) + " A") }
            if let value = point.battery { Text("🔋 \(nf(value)) %") }
            if let value = point.temperature { Text(nf(value, 1) + " °C") }
            if let value = point.gpsSpeed { Text("GPS \(nf(value, 1)) km/h") }
            if let value = point.measuredPower { Text("\(nf(value)) W") }
            if let value = point.cellGap { Text("Δ \(nf(value)) mV") }
            if let value = point.packTemperature { Text("BMS \(nf(value, 1)) °C") }
            if let value = point.altitude { Text(nf(value) + " m") }
        }.monospacedDigit().padding().pane()
    }
}

private struct TripRecordingControls: View {
    @Environment(AppState.self) private var app
    @AppStorage("trip.manualOnly") private var manualOnly = false
    @AppStorage("trip.stopMinutes") private var minutes = 3
    @State private var ending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if app.recorder.isRecording {
                let paused = app.recorder.paused
                Label(paused ? "Trajet en pause" : "Enregistrement en cours", systemImage: paused ? "pause.circle" : "record.circle")
                    .foregroundStyle(paused ? Theme.warn : Theme.cyan)
                HStack {
                    Button(paused ? "Reprendre" : "Pause") { app.recorder.setPaused(!paused) }
                        .buttonStyle(.gyraSecondary)
                    Button("Terminer") { ending = true }.buttonStyle(.gyraSecondary)
                }
                if paused { Text("Le tracé est suspendu. La surveillance des incidents continue.").font(.caption) }
            } else {
                Button { app.startTripManually() } label: { Label("Démarrer un trajet", systemImage: "record.circle") }
                    .buttonStyle(.gyraSecondary)
                    .disabled(!app.isConnected || (app.wheel.physicalConnection && (app.wheel.stale || !app.wheel.hasSample)))
            }
            DisclosureGroup("Options d’enregistrement") {
                VStack(alignment: .leading) {
                    Toggle("Démarrage manuel uniquement", isOn: $manualOnly)
                    Picker("Fin après arrêt", selection: $minutes) {
                        ForEach([0, 1, 3, 5, 10, 15, 30], id: \.self) { n in
                            Text(n == 0 ? "Désactivée" : "\(n) min").tag(n)
                        }
                    }
                    Text("La perte de connexion pendant 90 secondes termine le trajet, même en pause.").font(.caption).foregroundStyle(Theme.fg2)
                }.padding(.top, 8)
            }
        }.padding(16).pane()
        .confirmationDialog("Terminer ce trajet ?", isPresented: $ending, titleVisibility: .visible) {
            Button("Terminer et enregistrer") { app.endTripManually() }
            Button("Annuler", role: .cancel) {}
        } message: { Text("Un trajet sans distance parcourue sera ignoré.") }
    }
}

import MapKit
import SwiftUI

/// Menu caché Gyrocare : appui long de 2 s sur le logo, puis le code atelier.
struct WorkshopView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var fleet: [FleetWheel] = []
    @State private var newPin = ""

    var body: some View {
        @Bindable var app = app
        let ws = app.settings.workshop
        ScreenScroll {
            LargeTitle(title: L("ws.title"), subtitle: L("ws.lead"), color: Theme.red2)
            Label(L("ws.banner"), systemImage: "key.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.red2)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Tone.red.soft, in: RoundedRectangle(cornerRadius: 16))

            SectionHeader(title: L("ws.clients"))
            GroupedList {
                ForEach(fleet) { f in
                    ListRow(icon: "person.fill", tone: f.status == "alert" ? .warn : f.status == "rdv" ? .cyan : .neutral, title: f.customer,
                            subtitle: "\(f.wheel) · " + (f.appointment.map { L("ws.rdvOn", ["d": dateString($0, "EEE d"), "h": clockString($0)]) } ?? (f.status == "alert" ? L("ws.alert") : L("ws.toInvoice"))),
                            value: "\(nf(f.battery)) %")
                }
            }

            SectionHeader(title: L("ws.limits"))
            GroupedList {
                ToggleRow(icon: "headphones", tone: .red, title: L("ws.x1"), subtitle: app.helmetConnected ? L("ws.x1on") : L("ws.x1off"), isOn: $app.settings.workshop.allowHelmetUnlock)
                NavRow(icon: "map", tone: .red, title: L("br.zonesGps"), subtitle: L("ws.zonesB"), value: "\(ws.zones.count)") { ZoneEditorView() }
                ListRow(icon: "figure.walk", tone: .violet, title: L("br.zones"), subtitle: L("ws.pedB", ["v": nf(ws.pedestrianSpeed)])) {
                    Stepper("", value: $app.settings.workshop.pedestrianSpeed, in: 5...15, step: 1).labelsHidden()
                }
            }

            GpsCalibrationCard(workshop: true)

            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(L("ws.max")).font(.headline); Spacer(); Text("\(nf(ws.maxSpeed)) km/h").font(.num(22)) }
                Picker("", selection: $app.settings.workshop.maxSpeed) { ForEach([15.0, 20, 25], id: \.self) { Text(nf($0)).tag($0) } }.pickerStyle(.segmented)
                Text(L("ws.maxB")).font(.caption).foregroundStyle(Theme.fg3)
            }
            .padding(16).pane()

            HStack {
                VStack(alignment: .leading) { Text(L("ws.cells")).font(.headline); Text(L("ws.cellsB")).font(.subheadline).foregroundStyle(Theme.fg2) }
                Spacer()
                if app.currentWheel.brand == .gotway {
                    Picker("Série", selection: Binding(get: { app.currentWheel.workshopSeries ?? 0 },
                                                       set: { app.setWorkshopCells($0 == 0 ? nil : $0) })) {
                        Text("Auto").tag(0)
                        ForEach(WheelCatalog.begodePacks, id: \.self) { Text("\($0)S").tag($0) }
                    }.labelsHidden()
                } else {
                    Stepper("\(app.wheel.cells)S", value: Binding(get: { app.wheel.cells },
                                                               set: { app.setWorkshopCells($0) }),
                            in: 10...60, step: 1).fixedSize()
                    if app.currentWheel.workshopSeries != nil { Button("Auto") { app.setWorkshopCells(nil) } }
                }
            }
            .padding(16).pane()

            SectionHeader(title: L("ws.fleet"))
            if FleetKeys.workshopKey == nil || app.tracking.fleetKeyPublished == nil {
                Button {
                    app.tracking.enableWorkshopFleet()
                    app.toast(.ok, "wrench.and.screwdriver.fill", L("fl.enabledT"), L("fl.enabledB"))
                } label: { Label(L("fl.enable"), systemImage: "antenna.radiowaves.left.and.right") }
                .buttonStyle(.gyraSecondary)
            }
            Button {
                if let c = app.location.location?.coordinate {
                    app.tracking.addSocket(name: L("ly.plugs"), at: c)
                    app.toast(.ok, "powerplug.fill", L("fl.socketAdded"))
                }
            } label: { Label(L("fl.addSocket"), systemImage: "powerplug.fill") }
            .buttonStyle(.gyraSecondary)
            GroupedList {
                ListRow(icon: "circle.circle", tone: .cyan, title: L("ws.loan"), subtitle: L("ws.loanB"))
                ListRow(icon: "chart.xyaxis.line", title: L("ws.fleetT"), subtitle: L("ws.fleetB"), value: "\(fleet.count)")
                NavRow(icon: "lock.open.fill", tone: .red, title: L("br.log"), subtitle: L("br.lead")) { BridageView() }
                NavRow(icon: "waveform.path.ecg", tone: .cyan, title: L("ws.diag"), subtitle: L("ws.diagB")) { DiagnosticView() }
                NavRow(icon: "headphones", tone: .violet, title: L("accy.title"), subtitle: L("accy.sub")) { AccessoriesView() }
            }

            SectionHeader(title: L("g.secWear"))
            GroupedList {
                NavRow(icon: "circle.dashed", tone: .ok, title: L("wear.title"), subtitle: L("wear.sub")) { WearView() }
                NavRow(icon: "wrench.and.screwdriver.fill", title: L("maint.title"), subtitle: L("maint.sub")) { MaintenanceView() }
                NavRow(icon: "cpu", title: L("err.title"), subtitle: L("err.lead")) { ErrorLogView() }
                NavRow(icon: "doc.text.fill", tone: .violet, title: L("hb.title"), subtitle: L("hb.sub")) { HealthBookView() }
            }

            WorkshopAssistSection()

            LockAdminSection()

            MQTTServerSection()

            SectionHeader(title: L("ws.pinChange"))
            HStack {
                SecureField(L("ws.pinNew"), text: $newPin).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                Button(L("save")) {
                    WorkshopLock.change(to: newPin); newPin = ""
                    app.toast(.ok, "key.fill", L("ws.pinDone"))
                }
                .buttonStyle(.gyraSecondary).frame(width: 120).disabled(newPin.count != 4)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.workshopUnlocked = false; dismiss(); app.toast(.neutral, "lock.fill", L("ws.locked")) } label: { Label(L("ws.lock"), systemImage: "lock.fill") }
            }
        }
        .task {
            while !Task.isCancelled {
                fleet = await app.cloud.fleet()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

}

/// Zones de bridage GPS tracées à la main : touche la carte pour poser les sommets.
struct ZoneEditorView: View {
    @Environment(AppState.self) private var app
    @State private var points: [CLLocationCoordinate2D] = []
    @State private var name = ""
    @State private var limit = 15.0
    var body: some View {
        VStack(spacing: 12) {
            MapReader { proxy in
                Map(initialPosition: .userLocation(fallback: .automatic)) {
                    UserAnnotation()
                    ForEach(app.settings.workshop.zones) { z in
                        MapPolygon(coordinates: z.polygon.map { .init(latitude: $0.lat, longitude: $0.lon) })
                            .foregroundStyle(Theme.red.opacity(0.15)).stroke(Theme.red, style: .init(lineWidth: 1.5, dash: [5, 4]))
                    }
                    if points.count > 1 { MapPolyline(coordinates: points + [points[0]]).stroke(Theme.cyan, lineWidth: 2) }
                    ForEach(Array(points.enumerated()), id: \.offset) { _, p in Annotation("", coordinate: p) { Circle().fill(Theme.cyan).frame(width: 10, height: 10) } }
                }
                .onTapGesture { pt in if let c = proxy.convert(pt, from: .local) { points.append(c) } }
            }
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            VStack(spacing: 10) {
                TextField(L("ws.zName"), text: $name).padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                HStack { Text(L("ws.zLim", ["v": nf(limit)])); Spacer(); Stepper("", value: $limit, in: 5...25, step: 5).labelsHidden() }
                HStack {
                    Button(L("ws.zClear")) { points = [] }.buttonStyle(.gyraSecondary)
                    Button(L("ws.zAdd")) {
                        app.settings.workshop.zones.append(LimitZone(name: name.isEmpty ? L("br.zonesGps") : name, limit: limit,
                                                                     polygon: points.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }))
                        points = []; name = ""
                        app.toast(.ok, "map", L("ws.zDone"))
                    }
                    .buttonStyle(.gyraPrimary).disabled(points.count < 3)
                }
            }
            .padding(16).pane()
            List {
                ForEach(app.settings.workshop.zones) { z in ListRow(icon: "map", tone: .red, title: z.name, subtitle: L("ws.zLim", ["v": nf(z.limit)])) }
                    .onDelete { app.settings.workshop.zones.remove(atOffsets: $0) }
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
        }
        .padding(16)
        .background(ScreenBackground(strength: 0.04))
        .navigationTitle(L("br.zonesGps"))
    }
}

/// Trames Bluetooth brutes et banc d’essai (mode démo) pour valider les protocoles.
struct DiagnosticView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        List {
            Section(L("ws.diagState")) {
                BLEStatus()
            }
            BLEFiles()
            if app.wheel.state == .demo {
                Section(L("ws.bench")) {
                    Button(L("b.unlockT", ["v": "35"])) { app.wheel.sim.tamperLimit(35) }
                    Button(L("b.climbT")) { app.wheel.sim.startClimb() }
                    Button(L("chg.detectedT")) { app.wheel.sim.plugCharger() }
                    Button(L("b.rideOn")) { app.wheel.sim.ride() }
                    Button(L("lb.t")) { app.wheel.sim.setBattery(14) }
                    Button(L("fall.title")) { app.overlay = .fall(.now) }
                }
            }
            Section(L("ws.diagRaw")) {
                ForEach(Array(app.wheel.rawLog.prefix(120).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ink)
        .navigationTitle(L("ws.diag"))
    }
}

/// Serveur MQTT de l’intercom par internet. Par défaut un serveur public (la voix y passe chiffrée de bout en bout) ;
/// Gyrocare peut mettre le sien (Mosquitto, HiveMQ Cloud, EMQX…).
struct MQTTServerSection: View {
    @Environment(AppState.self) private var app
    @State private var cfg = MQTTConfig.current
    @State private var port = String(MQTTConfig.current.port)

    var body: some View {
        SectionHeader(title: L("mq.title"))
        VStack(alignment: .leading, spacing: 10) {
            field(L("mq.host"), text: $cfg.host)
            HStack(spacing: 10) {
                field(L("mq.port"), text: $port).keyboardType(.numberPad).frame(width: 110)
                Toggle("TLS", isOn: $cfg.tls).tint(Theme.ok)
            }
            field(L("mq.user"), text: $cfg.username)
            SecureField(L("mq.pass"), text: $cfg.password)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            Text(L("mq.lead")).font(.caption).foregroundStyle(Theme.fg3)
            HStack {
                Button(L("mq.reset")) { cfg = MQTTConfig(); port = String(cfg.port) }.buttonStyle(.gyraSecondary)
                Button(L("save")) { save() }.buttonStyle(.gyraPrimary)
            }
        }
        .padding(16).pane()
    }

    private func save() {
        cfg.host = cfg.host.trimmingCharacters(in: .whitespaces)
        cfg.port = UInt16(port) ?? (cfg.tls ? 8883 : 1883)
        port = String(cfg.port)
        MQTTConfig.current = cfg
        app.intercom.reconnectInternet()
        app.toast(.ok, "antenna.radiowaves.left.and.right", L("mq.saved"), cfg.host)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Bridages définitifs posés sur cet iPhone : seul le menu caché peut les retirer.
struct LockAdminSection: View {
    @Environment(AppState.self) private var app
    @State private var removing: (id: UUID, name: String)?
    @State private var confirm = false

    var body: some View {
        let _ = app.locksVersion
        let locks = WheelLocks.all.filter { $0.value.isOfficial }.sorted { $0.value.date > $1.value.date }
        SectionHeader(title: L("lock.admin"))
        Label("Bridage indisponible sans confirmation du contrôleur.", systemImage: "exclamationmark.triangle")
            .font(.footnote).foregroundStyle(Theme.warn)
        GroupedList {
            if locks.isEmpty { ListRow(icon: "lock.open", title: L("lock.adminEmpty")) }
            ForEach(locks, id: \.key) { key, l in
                ListRow(icon: "lock.fill", tone: .red, title: l.model,
                        subtitle: "\(nf(l.limit)) km/h · \(dateString(l.date, "d MMM yyyy")) · \(l.owner.isEmpty ? L("cert.ownerAnon") : l.owner)") {
                    Button(L("lock.remove")) { if let id = UUID(uuidString: key) { removing = (id, l.model) } }
                        .font(.caption.bold()).tint(Theme.red)
                }
            }
        }
        .confirmationDialog(L("lock.removeT", ["m": removing?.name ?? ""]),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(L("lock.remove"), role: .destructive) { if let r = removing { app.unlockWheel(r.id) }; removing = nil }
            Button(L("cancel"), role: .cancel) { removing = nil }
        }
    }
}

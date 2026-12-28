import Charts
import SwiftData
import SwiftUI
import AVFoundation
import Combine

// MARK: - Certificat de bridage

struct CertificateView: View {
    @Environment(AppState.self) private var app
    @State private var pdf: URL?
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("cert.title"), subtitle: L("cert.lead"))
            if let lock = app.currentLock {
                Text("Archive atelier du " + lock.date.formatted() + " · état actuel non vérifié").foregroundStyle(Theme.warn)
                CertificateDocument(wheel: app.currentWheel, lock: lock, gpsMax: app.location.gpsSpeedKmh)
                if let pdf { ShareLink(item: pdf) { Label(L("cert.export"), systemImage: "square.and.arrow.up") }.buttonStyle(.gyraPrimary) }
                Button { app.overlay = .police } label: { Label(L("pol.title"), systemImage: "eye") }.buttonStyle(.gyraSecondary)
            } else {
                infoCard(icon: "lock.shield", tone: .warn, title: L("cert.noneT"), body: L("cert.noneB"))
                NavigationLink { AssistView() } label: { Label(L("lock.proGo"), systemImage: "person.wave.2.fill") }
                    .buttonStyle(.gyraPrimary)
            }
        }
        .onAppear {
            if let lock = app.currentLock {
                pdf = Documents.pdf(CertificateDocument(wheel: app.currentWheel, lock: lock, gpsMax: nil).padding(40), name: "Gyra_certificat_\(app.currentWheel.serial)")
            }
        }
    }
}

/// Document papier (fond clair), aussi rendu en PDF.
struct CertificateDocument: View {
    let wheel: KnownWheel
    let lock: WheelLock
    let gpsMax: Double?
    private var limit: Double { lock.limit }
    var body: some View {
        let ink = Color(hex: 0x15161A), soft = Color(hex: 0x6A6A70)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) { CountryFlag(country: lock.countryCode); CapLabel(L("cert.doc.\(lock.countryCode)"), color: soft) }
            Text("Archive atelier · \(nf(limit)) km/h").font(.title(24)).foregroundStyle(ink).padding(.trailing, 92)
            Text("Document historique. Le bridage actuel de la roue n’est pas vérifié.").font(.system(size: 12)).foregroundStyle(soft).padding(.trailing, 92)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach([(L("cert.wheel"), wheel.displayName), (L("cert.sn"), wheel.serial),
                         (L("cert.date"), dateString(lock.date, "d MMMM yyyy")),
                         (L("cert.gps"), gpsMax.map { "\(nf($0, 1)) km/h" } ?? "Non mesuré"),
                         (L("cert.by"), lock.owner.isEmpty ? L("cert.ownerAnon") : lock.owner)], id: \.0) { k, v in
                    GridRow { Text(k).foregroundStyle(soft); Text(v).fontWeight(.semibold).foregroundStyle(ink) }
                }
            }
            .font(.system(size: 13))
            HStack(spacing: 14) {
                Image(uiImage: Documents.qrImage(AccountService.verifyURL(serial: wheel.serial))).interpolation(.none).resizable()
                    .frame(width: 104, height: 104).padding(8).background(.white, in: RoundedRectangle(cornerRadius: 14))
                Text(L("cert.qr")).font(.footnote).foregroundStyle(Color(hex: 0x4A4B52))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0xF4F2EC), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Text(L("cert.stamp.\(lock.countryCode)")).font(.system(size: 8.5, design: .monospaced)).multilineTextAlignment(.center).foregroundStyle(Theme.red)
                .frame(width: 84, height: 84).overlay(Circle().strokeBorder(Theme.red, lineWidth: 2)).rotationEffect(.degrees(-12)).padding(16)
        }
    }
}

// MARK: - Carnet de santé (revente)

struct HealthBookView: View {
    @Environment(AppState.self) private var app
    @Query private var incidents: [Incident]
    @Query private var maintenance: [MaintenanceRecord]
    @State private var pdf: URL?
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("hb.title"), subtitle: L("hb.lead"))
            document
            if let pdf { ShareLink(item: pdf) { Label(L("hb.export"), systemImage: "square.and.arrow.up") }.buttonStyle(.gyraPrimary) }
        }
        .onAppear { pdf = Documents.pdf(document.padding(40), name: "Gyra_carnet_\(app.currentWheel.serial)") }
    }

    private var document: some View {
        let w = app.currentWheel, ink = Color(hex: 0x15161A), soft = Color(hex: 0x6A6A70)
        let rows: [(String, String)] = [
            (L("cert.sn"), w.serial), (L("hb.odo"), "\(nf(w.odometerKm)) km"),
            (L("bat.health"), "\(nf(app.battery.capacityWh / max(1, w.capacityWh) * 100)) % · \(nf(app.battery.internalResistance)) mΩ"),
            (L("cells.gap"), "\(nf(app.battery.cellGapMV)) mV"), (L("hb.inc"), "\(incidents.count)"),
 (L("maint.title"), "\(maintenance.filter { $0.doneDate != nil }.count) \(L("hb.ops"))"),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            CapLabel(L("hb.doc"), color: soft)
            Text(w.displayName).font(.title(24)).foregroundStyle(ink)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { k, v in GridRow { Text(k).foregroundStyle(soft); Text(v).fontWeight(.semibold).foregroundStyle(ink) } }
            }
            .font(.system(size: 13))
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0xF4F2EC), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: - Bridage belge

struct BridageView: View {
    @Environment(AppState.self) private var app
    @Query(sort: \UnlockEvent.date, order: .reverse) private var log: [UnlockEvent]
    var body: some View {
        let ws = app.settings.workshop
        ScreenScroll {
            LargeTitle(title: L("br.title"), subtitle: L("br.lead"))
            if app.wheel.state != .demo {
                Text("Bridage expérimental désactivé. Aucune limite n’est envoyée par Gyra.").foregroundStyle(Theme.warn)
            }
            LockCard()
            GroupedList {
                ListRow(icon: "arrow.counterclockwise", tone: .red, title: L("br.re"), subtitle: L("br.reB"))
                ListRow(icon: "circle.circle", title: "InMotion P6", subtitle: L("br.p6"))
                ListRow(icon: "location.fill", tone: .cyan, title: L("br.gps"), subtitle: L("br.gpsB", ["f": nf(ws.gpsCalibration * 100, 1)]))
                ListRow(icon: "figure.walk", tone: .violet, title: L("br.zones"), subtitle: L("br.zonesB", ["v": nf(ws.pedestrianSpeed)]))
                ListRow(icon: "headphones", tone: .red, title: L("br.x1"), subtitle: L("br.x1B"))
                ListRow(icon: "gauge.with.dots.needle.33percent", title: L("br.edm"), subtitle: L("br.edmB"))
            }
            SectionHeader(title: L("br.log"))
            GroupedList {
                if log.isEmpty { ListRow(icon: "checkmark", tone: .ok, title: L("br.logEmpty")) }
                ForEach(log) { e in
                    ListRow(icon: "lock.open.fill", tone: .red, title: L("br.logRow", ["w": L("br.src.\(e.source)"), "v": nf(e.attemptedLimit)]),
                            subtitle: dateString(e.date, "d MMM HH:mm")) { Pill(text: L("br.restored"), tone: .ok) }
                }
            }
        }
    }
}

// MARK: - Sécurité

struct SafetyView: View {
    @Environment(AppState.self) private var app
    @State private var adding = false
    var body: some View {
        @Bindable var app = app
        ScreenScroll {
            SafetyCheck()

            LargeTitle(title: L("saf.title"), subtitle: L("saf.lead"))
            GroupedList {
                ToggleRow(icon: "figure.fall", tone: .red, title: L("saf.fall"), subtitle: L("saf.fallB"), isOn: $app.settings.fallDetection)
                ToggleRow(icon: "light.beacon.max", tone: .red, title: L("saf.sosLight"), subtitle: L("saf.sosLightB"), isOn: $app.settings.sosLight)
                ListRow(icon: "light.beacon.max.fill", tone: .red, title: L("sos.title"), subtitle: L("saf.panicB"))
                ToggleRow(icon: "cloud.rain", tone: .cyan, title: L("saf.rain"), subtitle: L("saf.rainB"), isOn: $app.settings.rainAuto)
                ToggleRow(icon: "square.grid.3x3", tone: .warn, title: L("saf.paved"), subtitle: L("saf.pavedB"), isOn: $app.settings.softOnCobbles)
                Button { app.selectedTab = 1 } label: { ListRow(icon: "map", tone: .warn, title: L("saf.hazmap"), subtitle: L("saf.hazmapB")) }.buttonStyle(.plain)
            }
            SectionHeader(title: L("saf.contacts"))
            GroupedList {
                ForEach(app.settings.contacts) { c in
                    ListRow(icon: "person.fill", tone: c.primary ? .ok : .neutral, title: c.name, subtitle: [c.phone, c.ntfyTopic.map { "ntfy: \($0)" }].compactMap { $0 }.joined(separator: " · "),
                            value: c.primary ? L("saf.primary") : nil)
                }
                Button { adding = true } label: { ListRow(icon: "plus", tone: .cyan, title: L("saf.add")) }.buttonStyle(.plain)
            }
            Button(L("saf.test")) { app.overlay = .fall(.now) }.buttonStyle(.gyraPrimary)
        }
        .sheet(isPresented: $adding) { ContactEditor().presentationDetents([.medium]) }
    }
}

struct ContactEditor: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var phone = ""
    @State private var topic = "gyra-\(UUID().uuidString.prefix(8).lowercased())"
    var body: some View {
        NavigationStack {
            Form {
                TextField(L("saf.name"), text: $name)
                TextField(L("saf.phone"), text: $phone).keyboardType(.phonePad)
                Section { TextField("ntfy", text: $topic).textInputAutocapitalization(.never) } footer: { Text(L("saf.ntfyB")) }
            }
            .navigationTitle(L("saf.add"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("save")) {
                        app.settings.contacts.append(EmergencyContact(name: name, phone: phone, ntfyTopic: topic, primary: app.settings.contacts.isEmpty))
                        app.toast(.ok, "person.badge.plus", L("saf.addDone"))
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
    }
}

// MARK: - Accessoires

struct HelmetAlertOptions: View {
    @Environment(AppState.self) private var app
    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Alerte à 25 km/h sans X1 Plus", isOn: $app.settings.workshop.allowHelmetUnlock)
            Text(app.helmetStatus).font(.subheadline)
            if app.wheel.physicalConnection {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let wheel = app.wheel
                    if wheel.profile == .ninebotLegacy || wheel.profile == .vesc {
                        Text("Ce protocole ne fournit pas de seuil de relevage à Gyra.")
                    } else if !wheel.hasSample || wheel.stale ||
                        !(-1...1).contains(context.date.timeIntervalSince(wheel.telemetry.timestamp)) {
                        Text("Mesures de la roue en attente.")
                    } else if wheel.telemetry.speed != 0 {
                        Text("Lecture du seuil à l’arrêt.")
                    } else if let reading = wheel.tiltbackMonitor.confirmed,
                              (-1...15).contains(context.date.timeIntervalSince(reading.received)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Relevage lu deux fois · " + nf(reading.speed, 2) + " km/h")
                            if let reference = app.helmetReference, app.settings.workshop.allowHelmetUnlock {
                                Text("Première valeur avec casque · " + nf(reference, 2) + " km/h")
                            }
                            if !app.helmetConnected && app.settings.workshop.allowHelmetUnlock && reading.speed > 25 {
                                Text("Le seuil de la roue dépasse 25 km/h. Vérifie le réglage constructeur.")
                                    .foregroundStyle(Theme.warn)
                            }
                        }
                    } else {
                        Text("Seuil non confirmé. Deux lectures identiques sont nécessaires après 3 s à l’arrêt.")
                    }
                }
                .font(.footnote)
            }
            Button("Associer le X1 Plus et activer l’alerte") { app.refreshHelmet(pair: true) }
            if app.wheel.profile == .veteran {
                Toggle("Relevage automatique LeaperKim · expérimental", isOn: $app.helmetAutomation)
                    .disabled(!app.settings.workshop.allowHelmetUnlock || app.wheel.telemetry.speed != 0)
                Text("Sur modèles compatibles, Gyra demande 25 km/h sans casque puis rétablit le seuil précédent dans la même connexion. Après coupure ou désactivation, vérifie le seuil sur la roue.").font(.footnote)
                switch app.wheel.helmetTilt.phase {
                case .waiting(let target, _): Text("Demande envoyée · " + String(target) + " km/h. En attente de relecture.")
                case .reduced: Text("Relevage à 25 km/h relu sur la roue.")
                case .failed: Text("Pas de confirmation. Vérifie le seuil sur la roue.").foregroundStyle(Theme.warn)
                case .idle: Text("Aucune modification automatique en cours.")
                }
            } else {
                Text("Alerte uniquement sur ce profil. Gyra ne modifie pas le seuil de la roue.").font(.footnote)
            }
            Text("Changement après 3 secondes à l’arrêt. Une autre sortie audio compte comme une absence.").font(.footnote)
        }
        .padding()
        .onAppear { app.refreshHelmet() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in app.refreshHelmet() }
    }
}

struct AccessoriesView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("accy.title"), subtitle: L("accy.lead"))
            GroupedList {
                ListRow(icon: "applewatch", tone: .ok, title: "Apple Watch", subtitle: L("acc.watchB"))
                ListRow(icon: "dot.radiowaves.right", tone: .warn, title: "Garmin Varia", subtitle: L("acc.variaB"))
                ListRow(icon: "headphones", tone: .violet, title: "X1 Plus", subtitle: L("acc.x1B"), value: app.helmetConnected ? L("acc.on") : L("acc.off"))
                ListRow(icon: "airtag", title: "AirTag", subtitle: L("acc.tagB"))
            }
        }
    }
}

// MARK: - Réglages

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var showQR = false
    private var alarmOptions: some View {
        @Bindable var app = app
        return ScreenScroll {
            LargeTitle(title: L("set.alarms"))
            TripPreferences()
            HelmetAlertOptions()
            VStack(spacing: 0) {
                AlarmSlider(title: L("al.speed"), value: $app.settings.alarms.speed, range: 15...70, unit: "km/h")
                AlarmSlider(title: L("al.pwm"), value: $app.settings.alarms.pwm, range: 60...90, unit: "%")
                AlarmSlider(title: L("al.temp"), value: $app.settings.alarms.temperature, range: 50...80, unit: "°C")
                AlarmSlider(title: L("al.current"), value: $app.settings.alarms.current, range: 30...90, unit: "A")
            }
            .pane()
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var voiceOptions: some View {
        @Bindable var app = app
        return ScreenScroll {
            LargeTitle(title: L("set.voice"))
            GroupedList {
                ToggleRow(icon: "speaker.wave.2.fill", tone: .cyan, title: L("set.voiceOn"), subtitle: L("set.voiceB"), isOn: $app.settings.voiceOn)
                ToggleRow(icon: "gauge.with.dots.needle.67percent", title: L("vo.speed"), isOn: $app.settings.voiceSpeed)
                ToggleRow(icon: "battery.75percent", title: L("vo.battery"), isOn: $app.settings.voiceBattery)
                ToggleRow(icon: "exclamationmark.triangle", title: L("vo.pwm"), isOn: $app.settings.voicePWM)
                ToggleRow(icon: "bell.fill", tone: .warn, title: L("set.beeps"), subtitle: L("set.beepsB"), isOn: $app.settings.marginBeeps)
            }

            RideVoiceOptions()
            SectionHeader(title: L("set.engine"))
            Picker(L("set.engine"), selection: Binding(get: { app.settings.engineStyle }, set: { app.settings.engineStyle = $0; app.sound.setEngine(on: app.settings.engineSound, style: $0) })) {
                ForEach(EngineStyle.allCases, id: \.self) { Text(L("en.\($0.rawValue)")).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var lightOptions: some View {
        @Bindable var app = app
        return ScreenScroll {
            LargeTitle(title: L("set.lights"))
            GroupedList {
                ToggleRow(icon: "sunset.fill", tone: .warn, title: L("set.sunset"), subtitle: L("set.sunsetB"), isOn: $app.settings.sunsetLight)
                ToggleRow(icon: "road.lanes.curved.right", title: L("set.tunnel"), subtitle: L("set.tunnelB"), isOn: $app.settings.tunnelLight)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var weightOptions: some View {
        @Bindable var app = app
        return ScreenScroll {
            LargeTitle(title: L("wt.title"))
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(L("wt.body")).font(.subheadline).foregroundStyle(Theme.fg2); Spacer(); Text("\(nf(app.settings.carriedWeightKg)) kg").font(.num(22)) }
                Slider(value: $app.settings.carriedWeightKg, in: 0...20, step: 1).tint(Theme.cyan)
                Button(L("wt.calib")) {
                    app.settings.emptyCalibrationWhKm = app.battery.whPerKm
                    app.toast(.ok, "scalemass", L("wt.calibDone"))
                }
                .buttonStyle(.gyraSecondary)
            }
            .padding(16).pane()
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    var body: some View {
        @Bindable var app = app
        ScreenScroll {
            LargeTitle(title: L("set.title"))
            GroupedList {
                NavRow(icon: "person.crop.circle.fill", tone: .violet, title: L("acc.title"),
                       subtitle: app.account.user.map { "\($0.display) · @\($0.username)" } ?? L("acc.loginShort")) { AccountView() }
                NavRow(icon: app.updates.isAvailable ? "arrow.down.app.fill" : "arrow.triangle.2.circlepath", tone: app.updates.isAvailable ? .cyan : .neutral,
                       title: L("up.title"),
                       subtitle: app.updates.isAvailable ? L("up.available", ["b": app.updates.latest?.build ?? 0])
                                                        : L("up.installed", ["v": app.updates.installedVersion, "b": app.updates.installedBuild])) { UpdateView() }
            }
            SectionHeader(title: L("set.lang"))
            Picker(L("set.lang"), selection: $app.language) {
                ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            GroupedList {
                NavRow(icon: "bell.fill", tone: .warn, title: L("set.alarms"), subtitle: L("al.speed")) { alarmOptions }
                NavRow(icon: "speaker.wave.2.fill", tone: .cyan, title: L("set.voice"), subtitle: L("set.engine")) { voiceOptions }
                NavRow(icon: "lightbulb.fill", tone: .ok, title: L("set.lights"), subtitle: L("set.sunset")) { lightOptions }
                NavRow(icon: "scalemass.fill", tone: .violet, title: L("wt.title"), subtitle: L("wt.calib")) { weightOptions }
            }
            SectionHeader(title: L("set.more"))
            GroupedList {
                Button {
                    if let c = app.location.location?.coordinate { app.settings.home = Coordinate(lat: c.latitude, lon: c.longitude); app.toast(.ok, "house.fill", L("set.homeDone")) }
                } label: { ListRow(icon: "house.fill", tone: .ok, title: L("set.home"), subtitle: app.settings.home == nil ? L("set.homeNone") : L("set.homeSet")) }
                .buttonStyle(.plain)
                ListRow(icon: "circle.dashed", tone: .cyan, title: L("set.tyre"), subtitle: L("set.tyreB"))
                Button { showQR = true } label: { ListRow(icon: "qrcode", tone: .violet, title: L("set.shareQr"), subtitle: L("set.shareQrB")) }.buttonStyle(.plain)
                ShareLink(item: BackupFile.make(app.settings)) { ListRow(icon: "externaldrive.fill", title: L("set.backup"), subtitle: L("set.backupB")) }.buttonStyle(.plain)
                ListRow(icon: "dot.radiowaves.left.and.right", tone: .cyan, title: L("set.reconnect"), subtitle: L("set.reconnectB"))
            }
        }
        .sheet(isPresented: $showQR) {
            VStack(spacing: 16) {
                Text(L("set.shareQr")).font(.title3.bold())
                Text(L("qr.body")).font(.subheadline).foregroundStyle(Theme.fg2)
                let json = (try? JSONEncoder().encode(SettingsStore.shareable(app.settings))).map { String(decoding: $0, as: UTF8.self) } ?? ""
                Image(uiImage: Documents.qrImage("gyra://settings?d=\(Data(json.utf8).base64EncodedString())")).interpolation(.none).resizable()
                    .frame(width: 200, height: 200).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16))
                FlowRow(items: [L("set.alarms"), L("set.voice"), L("qr.profiles")], tone: .ok)
                Pill(text: L("qr.noLimit"), tone: .crit, icon: "xmark")
            }
            .padding(24)
            .presentationDetents([.medium])
        }
    }
}

struct AlarmSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var body: some View {
        VStack(spacing: 4) {
            HStack { Text(title).font(.system(size: 15, weight: .medium)); Spacer(); Text("\(nf(value)) \(unit)").font(.num(15)) }
            Slider(value: $value, in: range, step: 1).tint(Theme.cyan)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

enum BackupFile {
    static func make(_ s: GyraSettings) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Gyra_sauvegarde.json")
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(s).write(to: url)
        return url
    }
}

// MARK: - Widgets, Siri

struct WidgetsInfoView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("wid.title"), subtitle: L("wid.lead"))
            infoCard(icon: "square.grid.2x2.fill", tone: .cyan, title: L("wid.home"), body: L("wid.howHome"))
            infoCard(icon: "lock.fill", tone: .neutral, title: L("wid.lock"), body: L("wid.howLock"))
            infoCard(icon: "capsule.fill", tone: .violet, title: L("wid.island"), body: L("wid.islandB"))
            infoCard(icon: "switch.2", tone: .red, title: L("cc.title"), body: L("wid.howCC"))
        }
    }
}

struct SiriView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("siri.title"), subtitle: L("siri.lead"))
            GroupedList {
                ForEach(["light", "bat", "danger", "panic", "limit"], id: \.self) { k in
                    ListRow(icon: "sparkles", tone: .violet, title: "« \(L("sq.\(k)")) »", subtitle: L("sa.\(k)"))
                }
            }
            SectionHeader(title: L("cc.title"))
            HStack(spacing: 8) {
                ControlButton(icon: "headlight.high.beam.fill", title: L("ctl.light"), value: "", active: app.lightOn) { app.setLight(!app.lightOn) }
                ControlButton(icon: "location.fill", title: L("cc.share"), value: "", active: app.settings.shareLocationWhenConnected) { app.settings.shareLocationWhenConnected.toggle() }
            }
        }
    }
}

// MARK: - Anti-vol

struct AntiTheftView: View {
    @Environment(AppState.self) private var app
    @State private var confirm = false
    var body: some View {
        @Bindable var app = app
        ScreenScroll {
            let wheel = app.wheel
            let armed = app.monitor.armed != nil
            VStack(alignment: .leading, spacing: 10) {
                Label(L("ridePlus.watch"), systemImage: "bell.badge")
                Text("Alerte locale si la roue indique plus de 2 km/h pendant 3 secondes. Une roue portée sans rotation reste indétectable. Une déconnexion arrête la surveillance.").font(.caption)
                Button(armed ? L("ridePlus.disarm") : L("ridePlus.arm")) {
                    if armed { app.monitor.arm(nil) }
                    else if wheel.physicalConnection, wheel.hasSample, !wheel.stale, wheel.telemetry.speed == 0 {
                        app.monitor.arm(wheel.deviceID)
                    }
                }.buttonStyle(.gyraPrimary).disabled(!armed && (!wheel.physicalConnection || !wheel.hasSample || wheel.stale || wheel.telemetry.speed != 0))
            }.padding().pane()

            LargeTitle(title: L("at.title"), subtitle: L("at.lead"))
            Pill(text: app.stolen ? L("at.searching") : L("at.safe"), tone: app.stolen ? .warn : .ok).frame(maxWidth: .infinity, alignment: .leading)
            infoCard(icon: "shield.lefthalf.filled", tone: .cyan, title: L("at.net"), body: L("at.netB"))
            GroupedList {
                ToggleRow(icon: "lock.fill", tone: .cyan, title: L("g.prox"), subtitle: L("at.proxB"), isOn: $app.settings.proximityLock)
                ToggleRow(icon: "bell.badge.fill", tone: .warn, title: L("at.instant"), subtitle: L("at.instantB"), isOn: $app.settings.instantTheftAlert)
                ListRow(icon: "airtag", title: "AirTag", subtitle: L("acc.tagB"))
            }
            if app.stolen {
                Button(L("at.found")) {
                    app.stolen = false
                    Task { await app.cloud.reportStolen(wheelName: app.currentWheel.name, stolen: false) }
                    app.toast(.ok, "checkmark", L("at.recovered"))
                }
                .buttonStyle(.gyraSecondary)
            } else {
                Button(L("at.declare")) { confirm = true }.buttonStyle(.gyraPrimary)
            }
        }
        .confirmationDialog(L("at.confirmT"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L("at.confirm"), role: .destructive) {
                app.stolen = true
                Task { await app.cloud.reportStolen(wheelName: app.currentWheel.name, stolen: true) }
                app.toast(.warn, "shield.fill", L("at.declaredT"), L("at.declaredB"))
            }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text(L("at.confirmB")) }
    }
}

// MARK: - Météo

struct WeatherView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("wx.title"), subtitle: L("wx.lead"))
            WeatherCard()
            if let w = app.weatherReport {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L("wx.rainH")).font(.headline); Spacer()
                        if let d = w.dryWindow { Pill(text: L("wx.slot", ["a": "\(d.0):00", "b": "\(d.1):00"]), tone: .ok) }
                    }
                    Chart(w.hourlyRain, id: \.hour) { h in
                        BarMark(x: .value("h", "\(h.hour)"), y: .value("%", h.probability))
                            .foregroundStyle(h.probability > 50 ? Color(hex: 0x3A7BFF) : Theme.cyan)
                            .cornerRadius(4)
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 110)
                }
                .padding(16).pane()
                GroupedList {
                    Button { app.selectedTab = 1 } label: { ListRow(icon: "cloud.rain.fill", tone: .cyan, title: L("wx.radar"), subtitle: L("wx.radarB")) }.buttonStyle(.plain)
                    ListRow(icon: "wind", title: L("wx.wind"), value: "\(nf(w.windKmh)) km/h \(w.windDirection)")
                    ListRow(icon: "circle.dashed", tone: .warn, title: L("wx.tyre"), subtitle: L("wx.tyreB"))
                    ListRow(icon: "thermometer.snowflake", tone: .cyan, title: L("bat.winter"), subtitle: L("bat.winterB"))
                }
            }
        }
    }
}

// MARK: - Bridage personnel définitif

/// Bridage définitif (atelier) : la preuve. Sinon : limite personnelle sans protection, et comment obtenir le bridage définitif.
struct LockCard: View {
    @Environment(AppState.self) private var app
    @State private var speed = 25.0

    var body: some View {
        if let lock = app.currentLock {
            VStack(alignment: .leading, spacing: 8) {
                HStack { CountryFlag(country: lock.countryCode); Text(L("lock.badge", ["v": nf(lock.limit)])).font(.headline) }
                Text(L("lock.since", ["d": dateString(lock.date, "d MMMM yyyy"),
                                      "o": lock.owner.isEmpty ? L("cert.ownerAnon") : lock.owner]))
                    .font(.subheadline).foregroundStyle(Theme.fg2)
                Label("Enregistrement atelier · bridage actuel non vérifié", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).pane()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    IconTile(icon: app.personalLimit == nil ? "lock.open.fill" : "gauge.with.dots.needle.33percent",
                             tone: app.personalLimit == nil ? .warn : .cyan)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.personalLimit.map { L("plim.state", ["v": nf($0)]) } ?? L("lock.offT")).font(.headline)
                        Text("Seuil personnel pour cette roue. Gyra alerte au plus bas des deux seuils de vitesse. Le moteur reste inchangé.").font(.subheadline).foregroundStyle(Theme.fg2)
                    }
                }
                HStack {
                    Text(L("plim.speed")).font(.subheadline)
                    Spacer()
                    Stepper("\(nf(speed)) km/h", value: $speed, in: 10...80, step: 1).fixedSize()
                }
                HStack {
                    Button { app.setPersonalLimit(speed) } label: { Label("Alerter à \(nf(speed)) km/h", systemImage: "gauge.with.dots.needle.33percent") }
                        .buttonStyle(.gyraPrimary)
                        .disabled(!app.hasWheel)
                    if app.personalLimit != nil {
                        Button(L("plim.remove")) { app.setPersonalLimit(nil) }.buttonStyle(.gyraSecondary)
                    }
                }
                if !app.hasWheel {
                    Label(L("lock.needWheel"), systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.fg2)
                }
                Label(L("plim.noProtect"), systemImage: "exclamationmark.shield").font(.footnote).foregroundStyle(Theme.fg3)
            }
            .padding(16).pane()
            .onAppear { speed = app.personalLimit ?? 25 }

            // Bridage définitif = atelier : certificat + protection anti-débridage.
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    IconTile(icon: "checkmark.shield.fill", tone: .red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("lock.proT")).font(.headline)
                        Text(L("lock.proB")).font(.subheadline).foregroundStyle(Theme.fg2)
                    }
                }
                NavigationLink { AssistView() } label: { Label(L("lock.proGo"), systemImage: "person.wave.2.fill") }
                    .buttonStyle(.gyraSecondary)
            }
            .padding(16).pane()
        }
    }
}

private struct SafetyCheck: View {
    @Environment(AppState.self) private var app
    @State private var countdown = 0
    @State private var done = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("ridePlus.sos"), systemImage: "checkmark.shield")
            LabeledContent("Contacts", value: String(app.settings.contacts.count))
            LabeledContent(L("ridePlus.fall"), value: app.settings.fallDetection ? "Activée" : "Désactivée")
            LabeledContent(L("ridePlus.gps"), value: app.location.location.map { abs($0.timestamp.timeIntervalSinceNow) < 15 && $0.horizontalAccuracy >= 0 } == true ? "Oui" : "Non")
            Text("Simulation de 10 secondes. Aucun message envoyé. La réception par les contacts reste à vérifier.").font(.caption)
            if countdown > 0 {
                Button("Annuler · \(countdown) s") { countdown = 0 }
            } else {
                Button(L("ridePlus.simulation")) { done = false; countdown = 10 }
                if done { Text("Simulation terminée sans envoi.") }
            }
            Button(L("ridePlus.sound")) {
                app.pulse()
                app.sound.beep(frequency: 990, duration: 0.3)
            }
        }.padding().pane()
        .task(id: countdown) {
            guard countdown > 0 else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, countdown > 0 else { return }
            countdown -= 1
            if countdown == 0 { done = true }
        }
    }
}

private struct RideVoiceOptions: View {
    @AppStorage("ride.voiceTimed") private var timed = false
    @AppStorage("ride.voiceMinutes") private var minutes = 1
    @AppStorage("ride.voiceTime") private var time = false
    @AppStorage("ride.voiceVolts") private var volts = false
    @AppStorage("ride.voicePower") private var power = false
    @AppStorage("ride.voiceMargin") private var margin = false
    @AppStorage("ride.voiceBMS") private var bms = false
    @AppStorage("ride.voiceRecording") private var recording = false
    @AppStorage("ride.voiceInterval") private var interval = 1
    @AppStorage("ride.voiceDistance") private var distance = false
    @AppStorage("ride.voiceAverage") private var average = false
    @AppStorage("ride.voiceEnergy") private var energy = false
    @AppStorage("ride.voiceRange") private var remaining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Bilan vocal", selection: $timed) {
                Text("Distance").tag(false)
                Text("Temps en mouvement").tag(true)
            }.pickerStyle(.segmented)
            if timed {
                Stepper("Intervalle · \(minutes) min", value: $minutes, in: 1...60)
            } else {
                Stepper("Intervalle · \(interval) km", value: $interval, in: 1...20)
            }
            DisclosureGroup("Données supplémentaires") {
                Toggle("Temps en mouvement", isOn: $time)
                Toggle("Tension", isOn: $volts)
                Toggle("Puissance mesurée", isOn: $power)
                Toggle("Marge PWM mesurée", isOn: $margin)
                Toggle("Température maximale des packs", isOn: $bms)
                Toggle("État de l’enregistrement", isOn: $recording)
            }
            ExtraRideSpeech()
            Toggle("Distance parcourue", isOn: $distance)
            Toggle("Vitesse moyenne en mouvement", isOn: $average)
            Toggle("Consommation moyenne", isOn: $energy)
            Toggle("Autonomie avec réserve", isOn: $remaining)
            Text("Avec les annonces vocales activées. Les alarmes restent indépendantes de cet intervalle.")
                .font(.footnote).foregroundStyle(Theme.fg2)
        }.padding(16).pane()
    }
}

private struct ExtraRideSpeech: View {
    @AppStorage("ride.gpsNotices") private var gpsNotices = false
    @AppStorage("ride.voicePhone") private var phone = false
    @AppStorage("ride.voiceClock") private var clock = false
    @AppStorage("ride.voiceTop") private var top = false
    @AppStorage("ride.voiceController") private var controller = false
    @AppStorage("ride.voiceCurrent") private var amps = false
    @AppStorage("ride.voiceNet") private var net = false
    @AppStorage("ride.voiceWeather") private var weather = false
    @AppStorage("ride.voiceArrival") private var arrival = false
    @AppStorage("ride.phoneThreshold") private var threshold = 0

    var body: some View {
        DisclosureGroup("Téléphone et navigation") {
            Toggle("Perte et reprise du GPS", isOn: $gpsNotices)
            Toggle("Heure", isOn: $clock)
            Toggle("Batterie de l’iPhone", isOn: $phone)
            Toggle("Température extérieure", isOn: $weather)
            Toggle("Batterie prévue à destination", isOn: $arrival)
            Toggle("Vitesse de pointe", isOn: $top)
            Toggle("Température du contrôleur", isOn: $controller)
            Toggle("Courant mesuré", isOn: $amps)
            Toggle("Bilan net en Wh", isOn: $net)
            Stepper(threshold == 0 ? "Alerte iPhone désactivée" : "Alerte iPhone · \(threshold) %",
                    value: $threshold, in: 0...50, step: 5)
            Text("Le seuil iPhone active aussi une notification pendant la connexion, même si les annonces vocales sont coupées.").font(.caption)
        }
    }
}

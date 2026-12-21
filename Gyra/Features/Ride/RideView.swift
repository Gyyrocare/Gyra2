import SwiftUI

struct RideView: View {
    @Environment(AppState.self) private var app
    @AppStorage("gyra.dashboardTheme") private var theme = "standard"
    @AppStorage("gyra.dashboardFields") private var fields = "0,1,2,3,4,5"
    @AppStorage("gyra.autoCockpit") private var autoCockpit = false
    @AppStorage("gyra.autoNight") private var autoNight = true
    @AppStorage("gyra.quickHorn") private var quickHorn = true
    @AppStorage("gyra.quickCockpit") private var quickCockpit = true
    @AppStorage("gyra.quickWheel") private var quickWheel = true
    @AppStorage("gyra.quickWeather") private var quickWeather = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var customizing = false
    @State private var logoHold: Double = 0
    @State private var sosHold: Double = 0

    var body: some View {
        @Bindable var app = app
        let t = app.telemetry
        let night = autoNight && app.location.isNight()
        ScrollView {
            VStack(spacing: 14) {
                header
                if app.wheel.physicalConnection && (!app.wheel.hasSample || app.wheel.stale) {
                    Text(app.wheel.stale ? "Télémétrie périmée" : "En attente de télémétrie").foregroundStyle(Theme.warn)
                } else {
                    if theme == "minimal" {
                        Text(app.isConnected ? nf(app.displaySpeed) : "—").font(.num(116)).minimumScaleFactor(0.5).monospacedDigit()
                        Text("km/h").foregroundStyle(Theme.fg2)
                    } else {
                    SpeedGauge(speed: app.isConnected ? app.displaySpeed : 0, gpsSpeed: app.location.gpsSpeedKmh, limit: app.wheel.state == .demo ? app.limit : 0, margin: t.margin, isRiding: app.isRiding, marginAvailable: app.isConnected && t.hasPWM(app.wheel.profile), marginEstimated: app.wheel.profile == .inMotionV1)
                    .padding(.bottom, -6)
                    }
                    if app.isConnected {
                        RideMarginStrip()
                    }
                }
                if let p = app.rangeWatch {
                    // Autonomie suivie : pourcentage prévu à l’arrivée.
                    let v = app.liveRangeAvailable ? app.rangeArrival : nil
                    HStack(spacing: 10) {
                        Image(systemName: "flag.checkered").foregroundStyle((v ?? -1) >= p.warningPercent ? Theme.ok : Theme.warn)
                        VStack(alignment: .leading, spacing: 1) {
                            if let v {
                                Text(L("rg.banner", ["n": p.name, "p": nf(max(0, v))])).font(.subheadline.weight(.semibold))
                                if let left = app.rangeRemaining { Text("≈ \(nf(left, 1)) km restants").font(.caption) }
                                if let rate = app.rangeRate, rate > p.whPerKm {
                                    Text("Prévision ajustée · \(nf(rate, 1)) Wh/km").font(.caption)
                                }
                                if v < p.warningPercent, let c = p.charger, (p.chargerAlong ?? -1) >= app.rangeAlong {
                                    Text(L("rg.charge", ["n": c.name])).font(.caption).foregroundStyle(Theme.warn)
                                }
                            } else { Text("En attente du GPS et de la batterie").font(.caption) }
                        }
                        Spacer()
                        Button { app.stopRangeWatch() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fg3) }
                            .accessibilityLabel(L("a11y.close"))
                    }
                    .padding(14).pane()
                }
                if app.isConnected {
                    if !app.wheel.physicalConnection || (app.wheel.hasSample && !app.wheel.stale) {
                        if t.isCharging && app.rangeConfigured { ChargeCard() }
                        statsGrid(t)
                        RideEnergyPanel()
                    }
                } else {
                    connectCard
                }
                if app.wheel.state == .demo { controls }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 10)], spacing: 10) {
                    Button { customizing = true } label: { Label(L("ridePlus.dash"), systemImage: "slider.horizontal.3") }
                    if app.isConnected && quickHorn {
                        Button { app.sound.horn() } label: { Label(L("ridePlus.horn"), systemImage: "speaker.wave.3.fill") }
                    }
                }.buttonStyle(.gyraSecondary)
                if app.wheel.physicalConnection, let id = app.wheel.deviceID {
                    NavigationLink { WheelSetup(id: id).id(id) } label: {
                        Label(L("ridePlus.setupPrefix") + app.currentWheel.displayName, systemImage: "slider.horizontal.3")
                    }.buttonStyle(.gyraPrimary)
                    if quickWheel && (app.wheel.showsLegacyControls || app.wheel.showsV2Controls || app.wheel.showsKSControls || app.wheel.showsVeteranControls || app.wheel.showsBegodeControls) {
                        WheelSettingsPanel(id: id).id(id)
                    }
                }
                NavigationLink { BridageView() } label: { beBadge }.buttonStyle(.plain)
                if !app.isRiding {
                    RidePresetPicker()
                }
                sosCard
                if quickWeather { NavigationLink { WeatherView() } label: { WeatherCard() }.buttonStyle(.plain) }
                if app.isConnected { tripCard }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { RideHeadlight() }
        .background {
            if night || theme == "oled" { Color.black.ignoresSafeArea() }
            else { ScreenBackground(glow: theme == "sport" || (t.margin < 20 && app.isRiding) ? Theme.red : Theme.cyan, strength: theme == "sport" ? 0.24 : 0.10) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: theme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: night)
        .overlay { if night { Color.orange.opacity(0.055).allowsHitTesting(false).accessibilityHidden(true) } }
        .sheet(isPresented: $customizing) { DashboardEditor() }
        .onChange(of: app.isRiding) { _, riding in
            if !riding, autoCockpit, case .handlebar? = app.overlay { app.overlay = nil }
            if riding, autoCockpit, app.overlay == nil, !customizing { app.overlay = .handlebar }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $app.openWorkshop) { WorkshopView() }

    }

    private var header: some View {
        HStack {
            HStack(spacing: 9) {
                ZStack {
                    BrandMark(size: 30)
                    Circle().trim(from: 0, to: logoHold).stroke(Theme.red, lineWidth: 2.5).rotationEffect(.degrees(-90)).frame(width: 38, height: 38)
                }
                ViewThatFits(in: .horizontal) { Wordmark().fixedSize(); Color.clear.frame(width: 0, height: 1) }
            }
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 2, maximumDistance: 30) {
                logoHold = 0
                if app.workshopUnlocked { app.openWorkshop = true } else { app.overlay = .pin }
            } onPressingChanged: { pressing in
                withAnimation(pressing ? .linear(duration: 2) : .snappy) { logoHold = pressing ? 1 : 0 }
            }
            .accessibilityLabel("Gyra")
            Spacer()
            Button { app.showWheelPicker = true } label: {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 8, height: 8).shadow(color: statusColor.opacity(0.5), radius: 3)
                    if app.hasWheel {
                        if app.isConnected {
                            WheelPhoto(wheel: app.currentWheel).frame(width: 40, height: 40)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.currentWheel.model).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
                            Text(app.currentWheel.brand.displayName).font(.caption).foregroundStyle(Theme.fg3).lineLimit(1)
                        }
                    } else {
                        Text(L("ride.connect")).font(.system(size: 13, weight: .semibold))
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 48)
                .pane(19, interactive: true)
            }
            .buttonStyle(.plain)
            // Couper / remettre les annonces vocales en un geste.
            Button { app.settings.voiceOn.toggle() } label: {
                Image(systemName: app.settings.voiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .foregroundStyle(app.settings.voiceOn ? Theme.fg : Theme.fg3)
                    .frame(width: 44, height: 44).pane(22, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("set.voiceOn"))
            if quickCockpit {
            Button { app.overlay = .handlebar } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44).pane(22, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("ride.handlebar"))
            }
        }
    }

    /// Aucune donnée tant que la roue n’est pas connectée.
    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: "antenna.radiowaves.left.and.right", tone: app.wheel.state == .scanning || app.wheel.state == .connecting ? .warn : .neutral)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.hasWheel ? L("ride.offT", ["m": app.currentWheel.model]) : L("ride.noWheelT")).font(.headline)
                    Text(app.hasWheel ? L("ride.offB") : L("ride.noWheelB")).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                Spacer(minLength: 0)
            }
            if app.wheel.state == .off || app.wheel.state == .unauthorized {
                Label(L("ride.btOff"), systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.warn)
            }
            Button { app.showWheelPicker = true } label: { Label(L("ride.connect"), systemImage: "dot.radiowaves.left.and.right") }
                .buttonStyle(.gyraPrimary)
        }
        .padding(16)
        .pane()
    }

    private var statusColor: Color {
        if app.telemetry.isCharging { return Theme.warn }
        switch app.wheel.state {
        case .connected, .demo: return Theme.ok
        case .connecting, .scanning: return Theme.warn
        default: return Theme.fg3
        }
    }

    private var beBadge: some View {
        HStack(spacing: 10) {
            CountryFlag(country: app.lockCountry)
            Text(app.controllerLimitText)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.fg2)
        }
        .padding(.leading, 8).padding(.trailing, 14).frame(height: 34)
        .pane(17)
    }

    private func statsGrid(_ t: Telemetry) -> some View {
        let voltageKnown = t.voltage > 0 && (app.currentWheel.brand != .gotway || app.seriesConfirmed)
        let currentKnown = t.hasCurrent(app.wheel.profile) && voltageKnown
        let prefix = t.currentEstimated ? "≈ " : ""
        let order = DashboardLayout.parse(app.currentWheel.dashboardFields ?? fields)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 3), spacing: 2) {
            ForEach(order, id: \.self) { field in
                switch field {
                case 0: StatCell(label: L("st.battery"), value: app.livePercent.map { (t.reportedBatteryPercent == nil ? "≈ " : "") + nf($0) } ?? "—", unit: "%", sub: app.seriesConfirmed ? "\(nf(t.voltage, 1)) V" : "Série à vérifier", meter: app.livePercent.map { $0 / 100 }, meterColor: Theme.battery(app.truePercent))
                case 1: StatCell(label: L("st.range"), value: app.liveRangeAvailable ? "≈ " + nf(app.rangeKm) : "—", unit: "km", sub: app.liveRangeAvailable ? app.homeEstimate : "Garage · vérifier S et Wh")
                case 2: StatCell(label: L("st.temp"), value: nf(t.temperature), unit: "°C", sub: L("st.ctrl"))
                case 3: StatCell(label: L("st.power"), value: currentKnown ? prefix + nf(t.power / 1000, 1) : "—", unit: "kW", sub: currentKnown ? prefix + "\(nf(t.current)) A" : "—")
                case 4: StatCell(label: L("st.volt"), value: voltageKnown ? nf(t.voltage, 1) : "—", unit: "V", sub: !app.seriesConfirmed ? "Série à vérifier" : "\(app.wheel.cells)S · \(nf(Double(app.wheel.cells) * 4.2, 1)) V")
                case 5: StatCell(label: L("st.trip"), value: app.recorder.isRecording ? nf(app.recorder.distanceKm, 1) : (t.tripReceived ? nf(t.tripDistance, 1) : "—"), unit: "km", sub: app.recorder.isRecording ? app.recorder.startDate.map { durationString(minutes: Date().timeIntervalSince($0) / 60) } ?? "—" : "—")
                case 6: StatCell(label: "PWM", value: t.hasPWM(app.wheel.profile) ? (app.wheel.profile == .inMotionV1 ? "≈ " : "") + nf(t.pwm) : "—", unit: "%", sub: app.wheel.profile == .inMotionV1 ? "Estimation sans alerte" : "Seuil · \(nf(app.effectivePWMWarning)) %")
                case 7: StatCell(label: "Énergie", value: currentKnown && t.speed > 3 ? nf(t.power / t.speed, 1) : "—", unit: "Wh/km", sub: "Instantanée")
                default: ExtendedStat(field: field, t: t)
                }
            }
        }.pane()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("ride.telemetry"))
    }

    private var controls: some View {
        let s = app.settings
        return HStack(spacing: 8) {
            ControlButton(icon: "headlight.high.beam.fill", title: L("ctl.light"),
                          value: s.light == .auto ? L("ctl.auto") : app.lightOn ? L("ctl.on") : L("ctl.off"), active: app.lightOn) { app.toggleLight() }
            ControlButton(icon: "figure.stand", title: L("ctl.pedals"), value: L("ped.\(s.pedals.rawValue)"), active: false) {
                let all = PedalMode.allCases
                app.setPedals(all[(all.firstIndex(of: s.pedals)! + 1) % all.count])
            }
        }
        // Son moteur retiré : on le coupe s’il était resté allumé.
        .onAppear { if s.engineSound { app.setEngine(false) } }
    }

    private var sosCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.red.opacity(0.15))
                Circle().trim(from: 0, to: sosHold).stroke(Theme.red, lineWidth: 4).rotationEffect(.degrees(-90)).padding(-4)
                Text("SOS").font(.system(size: 15, weight: .heavy).width(.expanded)).foregroundStyle(Theme.red2)
            }
            .frame(width: 58, height: 58)
            .onLongPressGesture(minimumDuration: 2) {
                sosHold = 0
                app.startPanic()
            } onPressingChanged: { p in
                withAnimation(p ? .linear(duration: 2) : .snappy) { sosHold = p ? 1 : 0 }
            }
            .accessibilityLabel(L("sos.aria"))
            .accessibilityAction(named: L("sos.title")) { app.startPanic() }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("sos.title")).font(.headline)
                Text(L("sos.body")).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .pane()
    }

    private var tripCard: some View {
        HStack(spacing: 12) {
            ScoreRing(score: app.recorder.liveScore)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("ride.autoRec")).font(.headline)
                Text(L("ride.scoreLive")).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer(minLength: 0)
            Button(L("ride.seeTrips")) { app.selectedTab = 2 }.buttonStyle(.gyraSecondary).frame(width: 96)
        }
        .padding(16)
        .pane()
    }
}

struct StatCell: View {
    let label: String
    let value: String
    let unit: String
    var sub: String = ""
    var meter: Double? = nil
    var meterColor: Color = Theme.ok
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CapLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.num(26)).lineLimit(1).minimumScaleFactor(0.55).contentTransition(.numericText())
                Text(unit).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.fg3)
            }
            if let meter { Meter(value: meter, color: meterColor) }
            Text(sub).font(.system(size: 11.5)).foregroundStyle(Theme.fg3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .accessibilityElement(children: .combine)
    }
}

struct ControlButton: View {
    let icon: String
    let title: String
    let value: String
    var active: Bool
    var hot = false
    let action: () -> Void
    @State private var flash = false
    var body: some View {
        Button {
            action()
            if hot { flash = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { flash = false } }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 21))
                Text(title).font(.system(size: 12, weight: .medium))
                Text(value.uppercased()).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(active ? Theme.cyan.opacity(0.8) : Theme.fg3).lineLimit(1)
            }
            .foregroundStyle(flash ? Theme.red2 : active ? Theme.cyan : Theme.fg2)
            .frame(maxWidth: .infinity, minHeight: 86)
            .pane(22, tint: flash ? Theme.red : active ? Theme.cyan : nil, interactive: true)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact, trigger: flash)
    }
}

struct ChargeCard: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let target = app.settings.chargeTarget
        let leftWh = max(0, (target - app.truePercent) / 100 * app.currentWheel.capacityWh)
        let watts = abs(app.telemetry.power)
        VStack(spacing: 12) {
            HStack {
                IconTile(icon: "powerplug.fill", tone: .warn)
                VStack(alignment: .leading) {
                    Text(L("chg.title")).font(.headline)
                    Text(L("chg.detected")).font(.caption).foregroundStyle(Theme.fg3)
                }
                Spacer()
                Pill(text: L("chg.target", ["v": nf(target)]), tone: .warn)
            }
            HStack {
                KV(label: L("chg.end"), value: app.chargeETA.map { "≈ " + clockString(Date().addingTimeInterval($0)) } ?? "—")
                KV(label: L("chg.cost"), value: nf(leftWh / 1000 * app.settings.electricityPrice, 2), unit: " €")
                KV(label: L("chg.power"), value: nf(watts), unit: " W")
            }
        }
        .padding(16)
        .pane(tint: Theme.warn)
    }
}

struct KV: View {
    let label: String
    let value: String
    var unit: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            CapLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value).font(.num(22))
                if !unit.isEmpty { Text(unit).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.fg3) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WeatherCard: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let w = app.weatherReport
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(w.map { "\(nf($0.temperature))°" } ?? "—").font(.num(44, .medium))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("wx.outfit")).font(.headline)
                    if let w {
                        Label("\(L("wx.feels", ["v": nf(w.feelsLike)])) · \(nf(w.windKmh)) km/h", systemImage: "wind")
                            .font(.caption).foregroundStyle(Theme.fg3)
                    }
                }
            }
            if let w {
                FlowRow(items: w.outfit.map { L($0) })
            }
            Group {
                if app.rainSoon { Label(L("wx.rainSoon"), systemImage: "cloud.rain.fill").foregroundStyle(Theme.cyan) }
                else if let d = w?.dryWindow { Text(L("wx.dry", ["a": "\(d.0):00", "b": "\(d.1):00"])) }
            }
            .font(.subheadline).foregroundStyle(Theme.fg2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .pane()
    }
}

/// Pastilles qui passent à la ligne.
struct FlowRow: View {
    let items: [String]
    var tone: Tone = .neutral
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { Pill(text: $0, tone: tone) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
        return CGSize(width: width, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

private struct WheelWarningEditor: View {
    @Environment(AppState.self) private var app
    let id: UUID
    let model: String
    @State private var draft: WheelWarnings?

    var body: some View {
        let saved = app.connectedWarnings
        let active = saved ?? app.defaultWarnings
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(model, systemImage: "bell.badge").font(.headline)
                Spacer()
                Text(saved == nil ? "Par défaut" : "Personnalisé")
                    .font(.caption).foregroundStyle(Theme.cyan)
            }
            Text("Profil \(app.settings.profile.title) · Alertes de Gyra pour cette roue. La puissance et la vitesse du moteur restent inchangées.")
                .font(.caption).foregroundStyle(Theme.fg2)
            if let editing = Binding($draft) {
                AlarmSlider(title: "Vitesse", value: editing.speed, range: 15...70, unit: "km/h")
                AlarmSlider(title: "PWM", value: editing.pwm, range: 60...90, unit: "%")
                HStack {
                    Button("Annuler") { draft = nil }
                    Spacer()
                    Button("Enregistrer") {
                        app.saveWarnings(editing.wrappedValue, for: id)
                        draft = nil
                    }.buttonStyle(.borderedProminent).foregroundStyle(Theme.ink)
                }
            } else {
                LabeledContent("Vitesse", value: "\(nf(active.speed)) km/h")
                LabeledContent("PWM", value: "\(nf(active.pwm)) %")
                HStack {
                    Button("Personnaliser") { draft = active }.buttonStyle(.bordered)
                    if saved != nil {
                        Button("Par défaut") { app.saveWarnings(nil, for: id) }
                            .accessibilityLabel("Revenir aux alertes générales")
                    }
                }
            }
            if app.effectiveSpeedWarning < active.speed {
                Text("Seuil personnel prioritaire · \(nf(app.effectiveSpeedWarning)) km/h").font(.caption)
            }
        }
    }
}

private struct ControllerComparison: View {
    @Environment(AppState.self) private var app
    let wheel: KnownWheel
    let rows: [(String, String)]
    @State private var replacing = false
    @State private var deleting = false

    private func report(_ current: ControllerReference?) -> String {
        var lines = ["Gyra · Lecture du contrôleur"] + rows.map { $0.0 + " — " + $0.1 }
        if let current, let previous = wheel.controllerReference, let result = previous.compare(with: current) {
            lines.append("")
            lines.append("Référence du " + previous.captured.formatted(date: .abbreviated, time: .shortened))
            lines.append("Valeurs comparées · " + String(result.common))
            lines.append("Valeurs manquantes · " + String(result.missing))
            lines.append(contentsOf: result.changes)
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let current = ControllerReference(rows: rows)
        let previous = wheel.controllerReference
        let result = current.flatMap { previous?.compare(with: $0) }
        VStack(alignment: .leading, spacing: 8) {
            if let previous {
                Text("Référence du \(previous.captured.formatted(date: .abbreviated, time: .shortened))")
                    .font(.subheadline.bold())
                if let result {
                    Text("Comparés · \(result.common)   Modifiés · \(result.changes.count)   Absents · \(result.missing)")
                        .font(.caption).foregroundStyle(Theme.fg2)
                    ForEach(result.changes, id: \.self) { change in
                        Text(change).foregroundStyle(Theme.cyan)
                    }
                } else if !previous.knownFirmware || current?.knownFirmware == false {
                    Text("Firmware inconnu. Comparaison automatique indisponible.").font(.caption).foregroundStyle(Theme.warn)
                    DisclosureGroup("Valeurs mémorisées") {
                        ForEach(previous.values.keys.sorted(), id: \.self) { key in
                            LabeledContent(key, value: previous.values[key] ?? "—")
                        }
                    }
                } else {
                    Text(current == nil ? "En attente des données du contrôleur." : "Modèle, firmware ou protocole différent de la référence.")
                        .font(.caption).foregroundStyle(Theme.warn)
                }
            } else {
                Text("À l’arrêt, mémorise les valeurs avant de modifier un réglage dans l’application constructeur. Reconnecte ensuite la même roue pour comparer.")
                    .font(.caption).foregroundStyle(Theme.fg2)
            }
            if let current {
                Button(previous == nil ? "Mémoriser les valeurs" : "Remplacer la référence") {
                    if previous == nil { app.saveControllerReference(current, for: wheel.id) }
                    else { replacing = true }
                }.disabled(app.wheel.telemetry.speed != 0)
                .confirmationDialog("Remplacer la référence de cette roue ?", isPresented: $replacing, titleVisibility: .visible) {
                    Button("Remplacer", role: .destructive) { app.saveControllerReference(current, for: wheel.id) }
                    Button("Annuler", role: .cancel) {}
                }
            }
            ShareLink(item: report(current)) {
                Label("Partager le relevé", systemImage: "square.and.arrow.up")
            }
            if previous != nil {
                Button("Effacer la référence", role: .destructive) { deleting = true }
                    .font(.caption)
                    .confirmationDialog("Effacer le relevé enregistré pour cette roue ?", isPresented: $deleting, titleVisibility: .visible) {
                        Button("Effacer", role: .destructive) { app.saveControllerReference(nil, for: wheel.id) }
                        Button("Annuler", role: .cancel) {}
                    }
            }
        }.buttonStyle(.bordered)
    }
}

private struct RideThresholds: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let w = app.wheel
        let t = w.telemetry
        let recent = w.hasSample && !w.stale
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if let id = w.deviceID, let wheel = app.settings.knownWheels.first(where: { $0.id == id }) {
                    WheelWarningEditor(id: id, model: t.controllerModel ?? wheel.displayName).id(id.uuidString + app.settings.profile.rawValue)
                } else {
                    Text("Identification de la roue en cours…").font(.caption)
                }
                if !recent || !t.hasPWM(w.profile) {
                    Text("Alerte PWM en attente de mesures.").foregroundStyle(Theme.warn)
                } else if w.profile == .inMotionV1 {
                    LabeledContent("PWM estimé", value: "\(nf(t.pwm)) %")
                    Text("Estimation indicative. L’alerte PWM nécessite une mesure transmise par la roue.").font(.caption)
                } else {
                    LabeledContent("PWM actuel", value: "\(nf(t.pwm)) %")
                    LabeledContent("Seuil effectif", value: "\(nf(app.effectivePWMWarning)) %")
                    if app.effectivePWMWarning != (app.connectedWarnings ?? app.defaultWarnings).pwm {
                        Text("Seuil réduit par le mode hiver ou pluie.").font(.caption)
                    }
                }
                Divider()
                Text("Contrôleur · lecture seule").font(.headline)
                if recent {
                    let rows = ControllerReadings(telemetry: t, profile: w.profile, legacySettings: w.legacySettings,
                                                  p6Settings: w.p6Settings, vSettings: w.vSettings).rows()
                    ForEach(rows.indices, id: \.self) { i in
                        LabeledContent(rows[i].0, value: rows[i].1)
                    }
                    if let id = w.deviceID, let wheel = app.settings.knownWheels.first(where: { $0.id == id }) {
                        ControllerComparison(wheel: wheel, rows: rows).id(id)
                    }
                    Text("Seuls les paramètres reçus sont affichés. Utilise l’application constructeur pour modifier la vitesse maximale, les pédales ou l’angle de coupure.")
                        .font(.caption).foregroundStyle(Theme.fg2)
                } else { Text("En attente de mesures récentes.") }
            }.font(.subheadline).padding(.top, 12)
        } label: {
            Label("Vitesse, PWM et pédales", systemImage: "gauge.with.dots.needle.50percent").font(.headline)
        }.padding(16).pane().tint(Theme.cyan)
    }
}

/// Remains in place while the rest of the settings are restricted to a stop.
struct RideHeadlight: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let w = app.wheel
        if w.physicalConnection, let id = w.deviceID,
           w.profile == .nosfet || w.profile == .veteran || w.showsV2Controls ||
           w.profile == .inMotionV1 || w.showsBegodeControls || (w.showsKSControls && w.telemetry.ksHeadlight != nil) {
            if w.showsKSControls, let lamp = w.telemetry.ksHeadlight, lamp.mode == .automatic {
                VStack(spacing: 4) {
                    Text(w.lightingBusy ? "Envoi en cours…" : "Phare automatique · passer en manuel")
                        .font(.caption)
                    HStack {
                        ForEach([KSHeadlight.on, .off], id: \.self) { mode in
                            let request = WheelManualAction.ksHeadlight(mode, lamp.voiceByte)
                            Button {
                                guard w.deviceID == id, w.telemetry.ksHeadlight?.mode == .automatic,
                                      w.canSwitch(request) else { return }
                                w.applyManual(request, for: id)
                            } label: {
                                Text(mode == .on ? "Allumer" : "Éteindre")
                                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!w.canSwitch(request))
                        }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 4)
            } else {
                let action = w.headlightSwitch
                let ready = action.map { w.canSwitch($0) } ?? false
                let on = action?.switchesOff == true
                let title = w.lightingBusy ? "Envoi en cours…" : (ready ? (on ? "Éteindre le phare" : "Allumer le phare") : "Phare indisponible")
                Button {
                    guard let action, w.deviceID == id, w.headlightSwitch == action, w.canSwitch(action) else { return }
                    w.applyManual(action, for: id)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: on && ready ? "headlight.high.beam.fill" : "headlight.high.beam")
                        Text(title).font(.headline)
                        if w.lightingBusy { ProgressView().controlSize(.small) }
                    }
                    .foregroundStyle(ready ? (on ? Theme.ink : Theme.cyan) : Theme.fg2)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(ready && on ? Theme.cyan : Theme.ink3, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .padding(.horizontal, 16).padding(.vertical, 4)
            }
        }
    }
}

private struct BegodeReadings: View {
    let page: BegodeSettings?
    let canSwitch: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Begode · Lecture seule", systemImage: "gauge").font(.headline)
            if let page {
                LabeledContent("Type de contrôleur", value: String(page.deviceType))
                LabeledContent("Unité de l’écran", value: page.displayMiles ? "mph" : "km/h")
                if let alarms = page.alarmDescription { LabeledContent("Alarmes de la roue", value: alarms) }
                if let level = page.tiltLevel { LabeledContent("Seuil d’inclinaison", value: ["Bas", "Moyen", "Haut"][level]) }
                if let mode = page.ambientMode { LabeledContent("Mode LED", value: String(mode)) }
                if let speed = page.tiltbackSpeed { LabeledContent("Relèvement des pédales", value: speed == 100 ? "Désactivé" : "\(speed) km/h") }
                if !canSwitch {
                    Text(reason(page)).font(.caption).foregroundStyle(Theme.warn)
                }
            } else {
                Text("En attente des réglages transmis par la roue.").font(.caption)
            }
        }.padding(16).pane()
    }

    private func reason(_ page: BegodeSettings) -> String {
        if page.deviceType == 205 { return "Commande du phare non validée pour ce contrôleur." }
        guard let mode = page.lightMode, mode <= 2 else { return "État du phare non reconnu." }
        if Date().timeIntervalSince(page.received) > 3 { return "Derniers réglages reçus. En attente d’un état récent du phare." }
        return "Commande du phare indisponible sur cette connexion."
    }
}

private struct WheelSettingsPanel: View {
    @Environment(AppState.self) private var app
    let id: UUID
    @State private var kingSongExpanded = true
    private func propose(_ request: WheelManualAction) {
        app.wheel.applyManual(request, for: id)
    }

    var body: some View {
        let w = app.wheel
        let name = w.legacySettings?.model ?? w.telemetry.controllerModel ?? w.v2ModelName ?? (w.profile == .gotway ? "Begode" : "Roue")
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(name, systemImage: "slider.horizontal.3").font(.headline)
                Spacer()
                if w.lightingBusy { ProgressView().controlSize(.small) }
                Text(w.stale ? "Signal perdu" : (w.lightingReady ? L("ridePlus.stopped") : (w.telemetry.speed > 0 ? "En mouvement" : "Lecture seule")))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(w.lightingReady ? Theme.ok : Theme.fg2)
            }
            if !w.stale {
                if w.profile == .gotway {
                    if let action = w.headlightSwitch {
                        WheelLightButton(title: "Phare", icon: "headlight.high.beam.fill", on: action.switchesOff) {
                            propose(action)
                        }.disabled(!w.canSwitch(action))
                    }
                } else if w.showsKSControls {
                    DisclosureGroup("Phare, LED et réglages", isExpanded: $kingSongExpanded) {
                        KingSongSettings(id: id, propose: propose).padding(.top, 8)
                    }
                } else if let settings = w.telemetry.veteranSettings {
                    VeteranPanel(settings: settings, propose: propose)
                } else {
                    InMotionPanel(propose: propose)
                }
            }
            if let error = w.telemetry.errorCode { Text("Erreur contrôleur " + error).foregroundStyle(Theme.warn) }
            if !w.lightingReady { Text("En roulant, seul le phare est disponible si la roue en transmet l’état.").font(.caption) }
            if !w.lightingResult.isEmpty { Text(w.lightingResult).font(.footnote.weight(.medium)) }
            Text("Expérimental · Bridage non appliqué par Gyra").font(.caption2).foregroundStyle(Theme.warn)
        }
        .tint(Theme.cyan)
        .padding(16).pane()

    }
}

private struct WheelLightButton: View {
    let title: String
    let icon: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.bold())
                    Text(on ? "Activé" : "Désactivé").font(.caption2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(on ? Theme.ink : Theme.fg)
            .background(on ? Theme.cyan : Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line2))
        }.buttonStyle(.plain)
        .accessibilityHint(on ? "Désactiver" : "Activer")
    }
}

private struct WheelLevelRow: View {
    let title: String
    let value: Int
    var minimum: Int = 1
    let change: (Int) -> Void
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.medium))
                ProgressView(value: Double(value), total: 100).tint(Theme.cyan)
            }
            Button { change(max(minimum, value - 5)) } label: {
                Image(systemName: "minus").frame(width: 44, height: 44).background(Theme.pane2, in: Circle())
            }.disabled(value <= minimum).accessibilityLabel("Diminuer " + title)
            Text("\(value) %").monospacedDigit().font(.subheadline.bold()).fixedSize()
            Button { change(min(100, value + 5)) } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).background(Theme.pane2, in: Circle())
            }.disabled(value >= 100).accessibilityLabel("Augmenter " + title)
        }.buttonStyle(.plain)
    }
}

private struct InMotionPanel: View {
    @Environment(AppState.self) private var app
    let propose: (WheelManualAction) -> Void
    var body: some View {
        let w = app.wheel
        let legacy = w.legacySettings
        let p6 = w.p6Settings
        let lastRead = legacy?.received ?? p6?.received ?? w.vSettings?.received
        let fresh = lastRead.map { (0...15).contains(Date().timeIntervalSince($0)) } ?? false
        let enabled = w.lightingReady && !w.lightingBusy
        HStack(spacing: 10) {
            if let on = legacy?.headlight ?? w.telemetry.lightOn {
                WheelLightButton(title: "Phare", icon: "headlight.high.beam.fill", on: on) {
                    propose(.headlight(!on))
                }.disabled(!w.canSwitch(.headlight(!on)))
            }
            if let leds = legacy?.leds {
                WheelLightButton(title: "LED", icon: "lightbulb.fill", on: leds) {
                    propose(.legacyLEDs(!leds))
                }.disabled(!enabled)
            }
            if let day = p6?.daytime ?? w.vSettings?.daytime {
                WheelLightButton(title: "Feux de jour", icon: "sun.max.fill", on: day) {
                    propose(.daytime(!day))
                }.disabled(!enabled || !fresh)
            }
        }
        if let level = legacy?.volume ?? p6?.volume ?? w.vSettings?.volume {
            WheelLevelRow(title: "Volume", value: level) { propose(.volume($0)) }
                .disabled(!enabled || !fresh)
            Text("Le volume peut aussi modifier les alertes sonores.").font(.caption2).foregroundStyle(Theme.fg2)
        }
        if let p6 {
            DisclosureGroup("Éclairage extérieur") {
                P6ExteriorPanel(settings: p6, propose: propose)
                    .disabled(!enabled || !(0...15).contains(Date().timeIntervalSince(p6.received)))
            }.font(.subheadline)
        }
        if legacy != nil && legacy?.volume == nil {
            Text("Volume indisponible dans le dernier statut.").font(.caption)
        }
        if legacy != nil && legacy?.leds == nil {
            Text("Cette réponse ne contient pas l’état des LED.").font(.caption)
        }
        if legacy != nil {
            Button("Relire les réglages", systemImage: "arrow.clockwise") { w.refreshLegacyStatus() }
                .font(.footnote).disabled(w.lightingBusy)
        }
        if w.showsV2Controls {
            if lastRead == nil {
                Text("En attente des réglages de la roue.").font(.caption)
            } else if !fresh {
                Text("Données anciennes. Relis les réglages pour les modifier.").font(.caption).foregroundStyle(Theme.warn)
            }
            Button("Relire les réglages", systemImage: "arrow.clockwise") { w.refreshV2Settings() }
                .font(.footnote).disabled(w.lightingBusy)
        }
        DisclosureGroup("Données de la roue") {
            VStack(alignment: .leading, spacing: 8) {
                if let s = legacy {
                    LabeledContent("Firmware", value: s.firmware)
                    if let level = s.pedalSensitivity { LabeledContent("Sensibilité des pédales", value: "\(level) %") }
                    if let mode = s.ridingMode { LabeledContent("Mode de conduite reçu", value: String(mode)) }
                    LabeledContent("Inclinaison", value: nf(s.pedalAngle, 2) + "°")
                    LabeledContent("Tilt-back", value: nf(s.tiltback, 2) + " km/h")
                    if let handle = s.handleButton { LabeledContent("Poignée", value: handle ? "Active" : "Inactive") }
                } else if let s = p6, !fresh {
                    LabeledContent("Dernière lecture") { Text(s.received, style: .time) }
                    Text("Actualise les réglages pour afficher les valeurs de la P6.")
                } else if let s = p6 {
                    LabeledContent("Inclinaison", value: nf(s.pedalAngle, 2) + "°")
                    LabeledContent("Alarme", value: nf(s.alarm, 2) + " km/h")
                    LabeledContent("Tilt-back", value: s.tiltback.map { nf($0, 2) + " km/h" } ?? "Désactivé")
                    LabeledContent("Poignée", value: s.handleButton ? "Active" : "Inactive")
                    LabeledContent("Son moteur", value: s.motorSound ? "Actif" : "Inactif")
                    LabeledContent("Transport", value: s.transport ? "Actif" : "Inactif")
                    if let pwm = s.dynamicPWM { LabeledContent("PWM du tilt-back dynamique", value: nf(pwm, 1) + " %") }
                    if let pwm = s.pwmAlarm1 { LabeledContent("Alarme PWM 1", value: nf(pwm, 1) + " %") }
                    if let pwm = s.pwmAlarm2 { LabeledContent("Alarme PWM 2", value: nf(pwm, 1) + " %") }
                    if s.split && (s.acceleration > 100 || s.braking > 100) {
                        Text("Accélération et freinage indisponibles")
                    } else if s.split {
                        LabeledContent("Accélération", value: "\(s.acceleration) %")
                        LabeledContent("Freinage", value: "\(s.braking) %")
                    } else { Text("Réglage séparé désactivé") }
                } else if let settings = w.vSettings {
                    LabeledContent("Dernière lecture") { Text(settings.received, style: .time) }
                    if (0...15).contains(Date().timeIntervalSince(settings.received)) {
                        if let angle = settings.pedalAngle { LabeledContent("Inclinaison", value: nf(angle, 2) + "°") }
                        if let sensitivity = settings.pedals.sensitivity { LabeledContent("Sensibilité", value: String(sensitivity) + " %") }
                        if let speed = settings.speedAlarm { LabeledContent("Alarme de vitesse", value: nf(speed, 1) + " km/h") }
                        if let tiltback = settings.tiltback { LabeledContent("Tilt-back", value: nf(tiltback, 1) + " km/h") }
                        if settings.daytime == nil { Text("État des feux de jour indisponible") }
                    } else { Text("En attente d’une nouvelle lecture…") }
                } else { Text("Lecture en cours…") }
            }.font(.footnote).padding(.top, 8)
        }.font(.subheadline)
    }
}

private struct P6ExteriorPanel: View {
    let settings: P6Settings
    let propose: (WheelManualAction) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let value = settings.logo {
                WheelLevelRow(title: "Logo", value: value, minimum: 0) { propose(.p6Light(.logo($0))) }
            }
            Menu {
                Button("Intense") { propose(.p6Light(.tail(true))) }.disabled(settings.tail)
                Button("Détresse") { propose(.p6Light(.tail(false))) }.disabled(!settings.tail)
            } label: {
                LabeledContent("Feu arrière", value: settings.tail ? "Intense" : "Détresse")
            }
            if let mode = settings.indicators {
                Menu {
                    ForEach(P6LightChange.indicatorNames.indices, id: \.self) { index in
                        Button(P6LightChange.indicatorNames[index]) { propose(.p6Light(.indicators(index))) }
                            .disabled(mode == index)
                    }
                } label: {
                    LabeledContent("Indicateurs", value: P6LightChange.indicatorNames[mode])
                }
            }
            Text("Vérifie les feux sur la roue avant de repartir.").font(.caption).foregroundStyle(Theme.fg2)
        }.padding(.top, 8)
    }
}

private struct VeteranAngleGuide: View {
    let reading: VeteranAngleReading
    @AppStorage private var saved: String

    init(reading: VeteranAngleReading) {
        self.reading = reading
        _saved = AppStorage(wrappedValue: "", reading.storageKey)
    }

    var body: some View {
        DisclosureGroup("Inclinaison · " + reading.model) {
            VStack(alignment: .leading, spacing: 10) {
                if reading.isNosfet {
                    Text("À l’arrêt, mémorise la valeur avant de modifier l’inclinaison. Dans NOSFET, cherche « Angle Adjustment ». Reconnecte ensuite la même roue à Gyra pour comparer.")
                    Text("« Side Tilt Angle Protection » règle la coupure latérale. « Gyroscope Calibration » lance un calibrage distinct.").foregroundStyle(Theme.fg2)
                    if reading.canRecord, let url = URL(string: "https://apps.apple.com/app/id6754307336") {
                        Link("NOSFET sur l’App Store", destination: url)
                    }
                    if reading.model == "Xeno" {
                        Text("Sur l’écran de la Xeno, maintiens ◀ jusqu’au bip. Sélectionne ANG avec ▲ et ▼, puis maintiens ◀ jusqu’au bip. Ajuste avec ▲ et ▼ et valide par un appui court sur ◀ dans le menu.")
                        Text("CAL sert au calibrage du gyroscope.").foregroundStyle(Theme.warn)
                        if let url = URL(string: "https://device.report/m/e45ff714a1d194428d22dc32435b4135b95da9d4cc6bbb2ce96016b67403c556_optim.pdf#page=11") {
                            Link("Manuel Xeno · pages 11 et 12", destination: url)
                        }
                    }
                } else {
                    Text("À l’arrêt, mémorise l’angle. Après ton réglage dans LeaperKim, reconnecte la même roue pour comparer les deux mesures.")
                    if reading.canRecord, let url = URL(string: "https://apps.apple.com/app/id6466134098") {
                        Link("LeaperKim sur l’App Store", destination: url)
                    }
                }
                let parts = saved.split(separator: "|")
                if parts.count == 2, let original = Double(parts[0]), (-8...8).contains(original),
                   let marked = Double(parts[1]), marked.isFinite, (0...Date().timeIntervalSince1970).contains(marked) {
                    LabeledContent("Référence", value: nf(original, 2) + "°")
                    LabeledContent("Mémorisée le", value: Date(timeIntervalSince1970: marked).formatted(date: .abbreviated, time: .shortened))
                    if reading.canRecord, let first = reading.earlierReading, first.timeIntervalSince1970 > marked, let angle = reading.angle {
                        LabeledContent("Variation mesurée", value: nf(angle - original, 2) + "°")
                    } else { Text("En attente d’une nouvelle lecture…") }
                }
                if !reading.canRecord {
                    Text("En attente de deux lectures identiques à l’arrêt.").foregroundStyle(Theme.fg2)
                }
                Button(saved.isEmpty ? "Mémoriser l’angle" : "Actualiser la référence") {
                    if reading.canRecord, let value = reading.angle, let stamp = reading.stamp,
                       (0...15).contains(Date().timeIntervalSince(stamp)) {
                        saved = String(value) + "|" + String(Date().timeIntervalSince1970)
                    }
                }.buttonStyle(.bordered).disabled(!reading.canRecord)
                Text("La référence est propre à cette roue et à cette version du firmware.").foregroundStyle(Theme.fg2)
            }.padding(.top, 6).font(.footnote)
        }
    }
}

private struct VeteranUnavailableControls: View {
    let t: Telemetry
    let writes: VeteranWriteOptions

    private func reason(_ block: VeteranControl.Block) -> String {
        switch block {
        case .identity: return "Identification en cours"
        case .stale: return "En attente des réglages"
        case .unavailable: return "Valeur non transmise"
        case .channel(let required):
            return writes.maximum == 0 ? "Écriture Bluetooth indisponible" : "\(required) octets requis · \(writes.maximum) disponibles"
        }
    }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 8) {
            ForEach(VeteranControl.allCases, id: \.self) { control in
                if let block = control.blocked(t, writes: writes, now: now) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(control.rawValue, systemImage: "lock.fill").font(.subheadline)
                        Text(reason(block)).font(.caption).foregroundStyle(Theme.fg2)
                    }
                }
            }
        }
    }
}

private struct VeteranReadings: View {
    @Environment(AppState.self) private var app
    let t: Telemetry
    var body: some View {
        let angle = t.tiltReceived.flatMap { stamp -> Double? in
            guard (0...15).contains(Date().timeIntervalSince(stamp)) else { return nil }
            return t.pedalTiltDegrees
        }
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if (app.wheel.profile == .nosfet || app.wheel.profile == .veteran) && t.speed == 0 {
                VeteranUnavailableControls(t: t, writes: app.wheel.veteranWrites)
            }
            if app.wheel.profile == .veteran, !app.wheel.stale {
                if let hot = t.leaperKimBatteryHot {
                    LabeledContent("État thermique de la batterie", value: hot ? "Élevé" : "Normal")
                        .foregroundStyle(hot ? Theme.warn : Theme.fg2)
                }
                if let level = t.leaperKimRideLevel {
                    LabeledContent("Mode de conduite", value: "\(level) / 100")
                }
                if let pose = t.leaperKimPose {
                    LabeledContent("Inclinaison actuelle de la roue", value: nf(pose, 2) + "°")
                }
            }
            Label("Mesures · lecture seule", systemImage: "lock.fill").font(.subheadline.bold())
            LabeledContent("Inclinaison des pédales", value: angle.map { nf($0, 2) + "°" } ?? "En attente")
            if let device = app.wheel.deviceID,
               let reading = VeteranAngleReading(t, device: device, now: .now),
               app.wheel.profile == (reading.isNosfet ? .nosfet : .veteran) {
                if let code = t.firmwareCode {
                    Text("Écriture de l’inclinaison non validée pour le firmware " + String(code) + ".").font(.caption).foregroundStyle(Theme.fg2)
                }
                VeteranAngleGuide(reading: reading).id(reading.storageKey)
            }
            if let mode = t.pedals { LabeledContent("Dureté", value: L("ped.\(mode.rawValue)")) }
            if let s = t.veteranSettings, (0...15).contains(Date().timeIntervalSince(s.received)) {
                if s.continuousHardness == nil, let level = s.sensitivity { LabeledContent("Sensibilité", value: "\(level) %") }
                if app.wheel.profile == .veteran {
                    if let low = s.veteranLowBattery { LabeledContent("Mode batterie faible", value: low ? "Actif" : "Inactif") }
                    if let high = s.highSpeedMode { LabeledContent("Haute vitesse", value: high ? "Activée" : "Désactivée") }
                    if let mode = s.transport { LabeledContent("Transport", value: mode ? "Activé" : "Désactivé") }
                    if let correction = s.voltageCorrectionPercent {
                        LabeledContent("Correction de tension", value: nf(correction, 1) + " %")
                    }
                }
                if let speed = s.stopSpeedKmh { LabeledContent("Seuil de vitesse", value: "\(speed) km/h") }
                if app.wheel.profile != .nosfet, let volts = s.chargeLimitV { LabeledContent("Limite de charge", value: nf(volts, 1) + " V") }
                if let alarm = s.brakeAlarmPercent { LabeledContent("Alarme de surtension au freinage", value: "\(alarm) %") }
                if let level = s.dip { LabeledContent(app.wheel.profile == .veteran ? "Réduction à l’accélération" : "Compensation", value: "\(level) %") }
                if let level = s.assist { LabeledContent("Assistance dynamique", value: "\(level) %") }
                if let pwm = s.pwmThreshold { LabeledContent("Seuil PWM", value: "\(pwm) %") }
            }
            if let stamp = t.lateralReceived, (0...15).contains(Date().timeIntervalSince(stamp)),
               let cutoff = t.lateralCutoff { LabeledContent("Coupure latérale", value: "\(cutoff)°") }
            if app.wheel.profile == .nosfet {
                NosfetDetails(t: t)
            }
            Text("Gyra ne sait pas encore envoyer ces réglages pour ce contrôleur. Utilise l’application constructeur pour les modifier.")
                .font(.caption).foregroundStyle(Theme.fg2)
        }.font(.subheadline)
    }
}

private struct NosfetDetails: View {
    let t: Telemetry
    private var settings: VeteranSettings? {
        guard let value = t.veteranSettings, value.firmware == t.firmwareCode,
              (0...15).contains(Date().timeIntervalSince(value.received)) else { return nil }
        return value
    }
    var body: some View {
        DisclosureGroup("Conduite et protections") {
            VStack(spacing: 8) {
                if let speed = t.controllerSpeedAlarm { LabeledContent("Alarme de vitesse", value: nf(speed, 1) + " km/h") }
                if let speed = t.reportedLimit { LabeledContent("Limite signalée", value: nf(speed, 1) + " km/h") }
                if let low = settings?.nosfetLowSpeed { LabeledContent("Mode basse vitesse", value: low ? "Activé" : "Désactivé") }
                if let high = settings?.highSpeedMode { LabeledContent("Haute vitesse", value: high ? "Activée" : "Désactivée") }
                if let transport = settings?.transport { LabeledContent("Transport", value: transport ? "Activé" : "Désactivé") }
                if let pwm = settings?.pwmThreshold { LabeledContent("Marge au seuil PWM", value: "\(100 - pwm) %") }
                Text("Seules les valeurs reçues de la roue sont affichées.").foregroundStyle(Theme.fg2)
            }.font(.footnote).padding(.top, 8)
        }
        DisclosureGroup("Batterie et alimentation") {
            VStack(spacing: 8) {
                LabeledContent("Tension mesurée", value: nf(t.voltage, 2) + " V")
                if let correction = settings?.voltageCorrectionPercent {
                    LabeledContent("Correction du contrôleur", value: nf(correction, 1) + " %")
                }
                if let volts = settings?.chargeLimitV {
                    LabeledContent("Limite de charge indiquée", value: nf(volts, 1) + " V")
                    Text("Cette valeur ne modifie pas le calcul d’autonomie de Gyra.").font(.caption).foregroundStyle(Theme.fg2)
                }
                LabeledContent("Courant de phase", value: nf(t.phaseCurrent, 1) + " A")
                PackComparison(t: t)
                NavigationLink { CellsView() } label: { Label("Détail des cellules", systemImage: "battery.75percent") }
            }.font(.footnote).padding(.top, 8)
        }
        if t.speed == 0 {
            DisclosureGroup("Réglages constructeur") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Les réglages avancés de conduite, les limites de charge, la correction de tension et le calibrage restent dans l’application NOSFET, selon le modèle.")
                    if let url = URL(string: "https://apps.apple.com/app/id6754307336") {
                        Link("NOSFET sur l’App Store", destination: url)
                    }
                    if let url = URL(string: "https://www.nosfet.com/support") {
                        Link("Manuels et assistance NOSFET", destination: url)
                    }
                }.font(.footnote).padding(.top, 8)
            }
        }
    }
}

private struct VeteranPanel: View {
    @Environment(AppState.self) private var app
    let settings: VeteranSettings
    let propose: (WheelManualAction) -> Void
    var body: some View {
        let w = app.wheel
        let s = settings
        let enabled = w.lightingReady && !w.lightingBusy
        HStack(spacing: 10) {
            if let on = s.light {
                WheelLightButton(title: "Phare", icon: "headlight.high.beam.fill", on: on) {
                    propose(.veteran(s.firmware, .lamp(!on)))
                }.disabled(!w.canSwitch(.veteran(s.firmware, .lamp(!on))))
            }
            if let mode = s.display, w.veteranWriteLimit >= 23 {
                Button(mode == 0 ? "Écran · km/h" : "Écran · mph") {
                    propose(.veteran(s.firmware, .display(1 - mode)))
                }.buttonStyle(.bordered).disabled(!enabled)
            }
        }
        if let level = s.beeper, w.veteranWriteLimit >= 28 {
            WheelLevelRow(title: "Volume des bips", value: level) {
                propose(.veteran(s.firmware, .beeper($0)))
            }.disabled(!enabled)
            Text("Ce réglage peut modifier le volume des alertes de la roue.").font(.caption2).foregroundStyle(Theme.fg2)
        }
        if let value = s.brightness, w.veteranWriteLimit >= 20 {
            WheelLevelRow(title: "Rétroéclairage", value: value) {
                propose(.veteran(s.firmware, .brightness($0)))
            }.disabled(!enabled)
        }
        if let level = s.continuousHardness, w.profile == .veteran,
           w.brand == .leaperkim, w.veteranWriteLimit >= 15 {
            WheelLevelRow(title: "Dureté des pédales", value: level, minimum: 0) {
                propose(.veteran(s.firmware, .hardness(from: level, to: $0)))
            }.disabled(!enabled)
        }
        VeteranReadings(t: w.telemetry)
        DisclosureGroup("Données de la roue") {
            VStack(spacing: 8) {
                LabeledContent("Code firmware", value: String(s.firmware))
                let channels = w.veteranWrites
                LabeledContent("Sans réponse", value: channels.direct > 0 ? "\(channels.direct) octets" : "Indisponible")
                LabeledContent("Avec réponse", value: channels.acknowledged > 0 ? "\(channels.acknowledged) octets" : "Indisponible")
                if channels.acknowledged > channels.direct {
                    Text("Les tailles indiquées sont celles annoncées par iOS. Seule la relecture du réglage confirme son application.").font(.caption)
                }
                if let mode = s.display { LabeledContent("Unité de l’écran", value: mode == 0 ? "km/h" : "mph") }
                if let level = s.beeper, w.veteranWriteLimit < 28 { LabeledContent("Volume des bips", value: "\(level) %") }
                if let level = s.brightness, w.veteranWriteLimit < 20 { LabeledContent("Rétroéclairage", value: String(level) + " %") }
            }.font(.footnote).padding(.top, 8)
        }.font(.subheadline)
    }
}

private struct KingSongSettings: View {
    @Environment(AppState.self) private var app
    let id: UUID
    let propose: (WheelManualAction) -> Void

    var body: some View {
        let w = app.wheel
        let sample = w.telemetry
        VStack(alignment: .leading, spacing: 8) {
            if let version = sample.firmwareVersion { Text("Firmware " + version).font(.caption) }
            if !sample.speedAlarms.isEmpty {
                Text("Alarmes · " + sample.speedAlarms.map { String($0) }.joined(separator: " / ") + " km/h")
            }
            if let limit = sample.reportedLimit { Text("Tilt-back · \(nf(limit)) km/h") }
            if let level = sample.headlightBrightness, let date = sample.brightnessReceived {
                WheelLevelRow(title: "Luminosité du phare", value: level) {
                    propose(.ksBrightness(level, $0))
                }.disabled(!w.lightingReady || w.lightingBusy || !(0...30).contains(Date().timeIntervalSince(date)))
                if Date().timeIntervalSince(date) > 30 {
                    Text("Actualise les réglages pour modifier la luminosité.").font(.caption)
                }
            }
            if let state = sample.ksHeadlight {
                WheelLightButton(title: "Annonces vocales", icon: "speaker.wave.2", on: state.voiceByte == 0) {
                    propose(.ksVoice(state.voiceByte == 1, state.mode))
                }
                .disabled(!w.lightingReady || w.lightingBusy ||
                          !(0...3).contains(Date().timeIntervalSince(state.received)))
                Text("La désactivation peut couper des avertissements vocaux de la roue.").font(.caption).foregroundStyle(Theme.fg2)
                Menu("Phare · " + state.mode.title) {
                    ForEach(KSHeadlight.allCases, id: \.self) { mode in
                        Button(mode.title) { propose(.ksHeadlight(mode, state.voiceByte)) }
                            .disabled(mode == state.mode)
                    }
                }
                .disabled(!w.lightingReady || w.lightingBusy ||
                          !(0...3).contains(Date().timeIntervalSince(state.received)))
            }
            ForEach(KSDecoration.allCases, id: \.self) { kind in
                if let state = sample.decorations[kind] {
                    let fresh = (0...30).contains(Date().timeIntervalSince(state.received))
                    WheelLightButton(title: kind.rawValue, icon: "lightbulb.fill", on: state.enabled) {
                        propose(.decoration(kind, !state.enabled))
                    }
                    .disabled(!w.lightingReady || w.lightingBusy || !fresh)
                    if !fresh { Text("Actualise la lecture pour modifier ce réglage.").font(.caption) }
                }
                if let state = sample.decorationModes[kind] {
                    Menu(kind.rawValue + " · " + kind.label(state.mode)) {
                        ForEach(KSMode.allCases, id: \.self) { mode in
                            Button(kind.label(mode)) { propose(.mode(kind, mode)) }
                                .disabled(mode == state.mode)
                        }
                    }
                    .disabled(!w.lightingReady || w.lightingBusy ||
                              !(0...30).contains(Date().timeIntervalSince(state.received)))
                }
            }
            if let palette = sample.ledPalette {
                KSPaletteEditor(palette: palette, propose: propose)
                    .disabled(!w.lightingReady || w.lightingBusy ||
                              !(0...30).contains(Date().timeIntervalSince(palette.received)))
            }
            Button("Relire les réglages") { w.refreshKSDetails(for: id) }
                .disabled(w.lightingBusy)
        }.buttonStyle(.bordered)
    }
}

private struct KSPaletteEditor: View {
    let palette: KSPalette
    let propose: (WheelManualAction) -> Void
    private let choices = [0xFF0000, 0xFF8000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0xA000FF, 0xFF00A0, 0xFFFFFF]

    private func swatch(_ value: Int) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255, opacity: 1)
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("Palette LED").font(.subheadline.bold())
            HStack {
                ForEach(palette.colors.indices, id: \.self) { i in
                    Menu {
                        ForEach(choices, id: \.self) { rgb in
                            Button {
                                propose(.palette(palette, i, rgb))
                            } label: {
                                Label(String(format: "#%06X", rgb), systemImage: "circle.fill")
                                    .foregroundStyle(swatch(rgb))
                            }.disabled(rgb == palette.colors[i])
                        }
                    } label: {
                        VStack {
                            Circle().fill(swatch(palette.colors[i])).frame(width: 24, height: 24)
                            Text(String(format: "#%06X", palette.colors[i])).font(.caption2.monospaced())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Couleur \(i + 1)")
                }
            }
        }
    }
}

private struct SessionSettingsReport: View {
    @Environment(AppState.self) private var app
    @State private var summary = ""
    @State private var busy = false
    @State private var captured: Date?

    var body: some View {
        DisclosureGroup("Vérifier les commandes de cette session") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Analyse locale des 1 000 derniers échanges Bluetooth de Gyra. Les actions effectuées dans une autre application ne figurent pas dans cette session.")
                    .foregroundStyle(Theme.fg2)
                Button {
                    let wheel = app.wheel
                    guard wheel.physicalConnection, !wheel.stale, wheel.telemetry.speed == 0 else { return }
                    let recording = wheel.snapshot()
                    let connection = wheel.connectionID
                    let instant = Date()
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let reading = try await Task.detached(priority: .userInitiated) {
                                try recording.inspect()
                            }.value
                            guard wheel.connectionID == connection, wheel.physicalConnection else { return }
                            captured = instant
                            summary = "\(reading.stats.decoded) trames décodées · \(reading.stats.rejected) rejetées\n"
                                + (reading.settingsReport ?? "")
                        } catch {
                            captured = nil
                            summary = "Capture inexploitable. Attends de nouvelles données avant de réessayer."
                        }
                    }
                } label: {
                    if busy { ProgressView() }
                    else { Label(captured == nil ? "Analyser la session" : "Actualiser le bilan", systemImage: "checklist") }
                }.disabled(busy || app.wheel.lightingBusy)
                if let captured {
                    LabeledContent("Bilan à") { Text(captured, style: .time) }
                }
                if !summary.isEmpty { Text(summary).textSelection(.enabled) }
            }.font(.footnote).padding(.top, 8)
        }.padding(16).pane()
    }
}

struct WheelSetup: View {
    @Environment(AppState.self) private var app
    let id: UUID
    var body: some View {
        let w = app.wheel
        let title = app.settings.knownWheels.first { $0.id == id }?.displayName ?? "Roue"
        ScreenScroll {
            LargeTitle(title: title, subtitle: L("ridePlus.setup"))
            if w.physicalConnection && w.deviceID == id && w.hasSample && !w.stale {
                if w.telemetry.speed == 0 { RidePresetPicker() }
                    if app.wheel.showsV2Controls || app.wheel.showsLegacyControls || app.wheel.showsKSControls || app.wheel.showsVeteranControls || app.wheel.showsBegodeControls, let id = app.wheel.deviceID {
                        WheelSettingsPanel(id: id).id(id)
                    } else if app.wheel.profile == .nosfet || app.wheel.profile == .veteran {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(app.wheel.telemetry.controllerModel ?? "Réglages de la roue", systemImage: "slider.horizontal.3")
                                .font(.headline)
                            VeteranReadings(t: w.telemetry)
                            Text("Commandes indisponibles. Gyra attend les réglages du contrôleur et un canal Bluetooth compatible.").font(.caption)
                            Text("Bridage non appliqué par Gyra").font(.caption).foregroundStyle(Theme.warn)
                        }.padding(16).pane()
                    } else if app.wheel.profile == .inMotionV1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("InMotion · lecture seule", systemImage: "lock.fill").font(.headline)
                            if let model = WheelCatalog.inMotionModel(w.connectedName ?? "") {
                                LabeledContent("Modèle Bluetooth", value: model)
                            }
                            if let status = w.legacySettings, (0...15).contains(Date().timeIntervalSince(status.received)) {
                                LabeledContent("Firmware", value: status.firmware)
                                LabeledContent("Phare", value: status.headlight ? "Allumé" : "Éteint")
                                if status.model != nil {
                                    LabeledContent("Inclinaison des pédales", value: nf(status.pedalAngle, 2) + "°")
                                    LabeledContent("Relèvement des pédales", value: nf(status.tiltback, 2) + " km/h")
                                }
                            }
                            Text(app.wheel.legacyBlockReason ?? "Lecture en cours").font(.caption)
                            Button("Relire l’état du phare") { app.wheel.refreshLegacyStatus() }
                                .buttonStyle(.bordered).disabled(!app.wheel.hasSample)
                            Text("Lecture seule • Bridage non appliqué par Gyra").font(.caption).foregroundStyle(Theme.warn)
                        }.padding(16).pane()
                    } else if w.profile == .inMotionV2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("InMotion · lecture seule", systemImage: "lock.fill").font(.headline)
                            if let model = WheelCatalog.inMotionModel(w.connectedName ?? "") {
                                LabeledContent("Modèle Bluetooth", value: model)
                            }
                            LabeledContent("Tension", value: nf(w.telemetry.voltage, 2) + " V")
                            LabeledContent("Courant", value: nf(w.telemetry.current, 2) + " A")
                            LabeledContent("PWM", value: nf(w.telemetry.pwm, 1) + " %")
                            LabeledContent("Température", value: nf(w.telemetry.temperature, 1) + " °C")
                            Text(w.v2BlockReason ?? "Lecture en cours").font(.caption)
                        }.padding(16).pane()
                    } else if w.profile == .ninebotLegacy || w.profile == .vesc {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(w.profile == .vesc ? "VESC · lecture seule" : "Ninebot · lecture seule", systemImage: "gauge").font(.headline)
                            LabeledContent("Tension", value: nf(w.telemetry.voltage, 2) + " V")
                            LabeledContent("Courant batterie", value: nf(w.telemetry.current, 2) + " A")
                            if let geometry = w.vescGeometry {
                                LabeledContent("Courant moteur", value: nf(w.telemetry.phaseCurrent, 2) + " A")
                                LabeledContent("PWM", value: nf(w.telemetry.pwm, 1) + " %")
                                Text("Vitesse et distance estimées avec \(geometry.poles) pôles et un diamètre de \(nf(geometry.diameter * 1000)) mm.").font(.caption)
                            } else if let percent = w.telemetry.reportedBatteryPercent {
                                LabeledContent("Charge indiquée par la roue", value: "\(percent) %")
                                Text("Le protocole Ninebot ancien ne fournit pas le PWM.").font(.caption)
                            }
                        }.padding(16).pane()
                    } else if w.profile != .gotway {
                        Text("Lecture seule • Bridage non appliqué par Gyra").font(.caption.bold()).foregroundStyle(Theme.warn)
                    }
                if w.profile == .gotway {
                    BegodeReadings(page: w.telemetry.begodeSettings, canSwitch: w.showsBegodeControls)
                }
                if w.telemetry.speed == 0 {
                    SessionSettingsReport().id(w.connectionID)
                    RideThresholds()
                }
                if w.profile != .nosfet, !w.telemetry.batteryPackIDs.isEmpty || !w.telemetry.packReception.isEmpty {
                    PackComparison(t: w.telemetry)
                    NavigationLink { CellsView() } label: { Label("Détail des cellules", systemImage: "battery.75percent") }
                }
            } else {
                if w.deviceID == id, w.canReadNinebot {
                    Button("Lire les mesures Ninebot (55 AA)") { w.readNinebot(for: id) }
                        .buttonStyle(.gyraSecondary)
                } else {
                    Text("Connecte cette roue et attends des données récentes.").padding().pane()
                }
            }
            NavigationLink { CaptureComparison() } label: { Label("Comparer deux captures Bluetooth", systemImage: "doc.on.doc") }.buttonStyle(.gyraSecondary)
            NavigationLink { ControlChecksView(device: id) } label: { Label(L("ridePlus.journal"), systemImage: "checklist") }.buttonStyle(.gyraSecondary)
            NavigationLink { ChargeLog(id: id) } label: { Label(L("ridePlus.charge"), systemImage: "bolt.batteryblock") }.buttonStyle(.gyraSecondary)
        }.navigationBarTitleDisplayMode(.inline)
    }
}

private struct RideEnergyPanel: View {
    @Environment(AppState.self) private var app
    @AppStorage("ride.energyExpanded") private var expanded = false
    var body: some View {
        let e = app.rideEnergy
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    KV(label: "En route", value: clock(e.rolling))
                    KV(label: "À l’arrêt", value: clock(e.seconds - e.rolling))
                    KV(label: "Moyenne", value: nf(e.average, 1), unit: " km/h")
                }
                HStack {
                    KV(label: "Distance", value: nf(e.km, 2), unit: " km")
                    KV(label: "Pointe", value: nf(e.maxSpeed, 1), unit: " km/h")
                    KV(label: "Marge min.", value: e.minMargin.map { nf($0) } ?? "—", unit: " %")
                }
                if e.coveredKm > 0 {
                    HStack {
                        KV(label: "Consommés", value: nf(e.drawn, 1), unit: " Wh")
                        KV(label: "Récupérés", value: nf(e.recovered, 1), unit: " Wh")
                        KV(label: "Bilan net", value: nf(e.net, 1), unit: " Wh")
                    }
                    HStack {
                        KV(label: "Pic électrique", value: nf(e.peak / 1000, 2), unit: " kW")
                        KV(label: "Récupération", value: e.drawn > 0 ? nf(e.recovered / e.drawn * 100, 1) : "—", unit: " %")
                    }
                    Text("Coût net estimé · \(nf(max(0, e.net) * app.settings.electricityPrice / 1000, 3)) € hors pertes de charge").font(.caption)
                    Text("\(e.estimated ? "Courant estimé" : "Courant mesuré") · \(nf(e.coverage)) % de la distance couverte")
                        .font(.caption).foregroundStyle(Theme.fg2)
                } else { Text("Énergie en attente de mesures en mouvement.").font(.caption) }
                if app.telemetry.speed < 1 {
                    Button("Remettre le bilan à zéro") { app.resetRideEnergy() }
                }
            }.padding(.top, 12)
        } label: {
            HStack {
                Label("Session", systemImage: "bolt.circle")
                Spacer()
                if let rate = e.consumption, e.coverage >= 90 {
                    let prefix = rate < 0 ? "Récup. " : ""
                    Text(prefix + (e.estimated ? "≈ " : "") + nf(abs(rate), 1) + " Wh/km").monospacedDigit()
                } else {
                    Text("\(nf(e.km, 2)) km").monospacedDigit()
                }
            }
        }.padding(16).pane()
    }

    private func clock(_ seconds: Double) -> String {
        let n = Int(seconds)
        return String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }
}

private struct ExtendedStat: View {
    @Environment(AppState.self) private var app
    let field: Int
    let t: Telemetry

    var body: some View {
        let ride = app.rideEnergy
        let approx = ride.estimated ? "≈ " : ""
        switch field {
        case 8:
            StatCell(label: "Courant", value: t.hasCurrent(app.wheel.profile) ? (t.currentEstimated ? "≈ " : "") + nf(t.current, 1) : "—", unit: "A", sub: "Batterie")
        case 9:
            StatCell(label: ride.net < 0 ? "Récup." : "Conso.", value: ride.coverage >= 90 ? (ride.consumption.map { approx + nf(abs($0), 1) } ?? "—") : "—", unit: "Wh/km", sub: "Moyenne nette")
        case 10:
            StatCell(label: "Récup.", value: ride.coveredKm > 0 ? approx + nf(ride.recovered, 1) : "—", unit: "Wh", sub: "Freinage")
        case 11:
            StatCell(label: "Bilan net", value: ride.coveredKm > 0 ? approx + nf(ride.net, 1) : "—", unit: "Wh", sub: "En mouvement")
        case 12:
            StatCell(label: "GPS", value: app.location.gpsSpeedKmh.map { nf($0, 1) } ?? "—", unit: "km/h", sub: "Vitesse GPS")
        case 13:
            StatCell(label: "Cellules", value: t.maximumCellGap.map { nf($0) } ?? "—", unit: "mV", sub: "Écart maximal")
        case 14:
            StatCell(label: "BMS", value: t.packTemperatures.values.flatMap { $0 }.max().map { nf($0, 1) } ?? "—", unit: "°C", sub: "Pack le plus chaud")
        case 15:
            StatCell(label: "Bluetooth", value: app.wheel.recentSignal(at: .now).map { String($0) } ?? "—", unit: "dBm", sub: "Signal")
        case 16:
            StatCell(label: "Arrivée", value: app.liveRangeAvailable ? (app.rangeArrival.map { nf(max(0, $0)) } ?? "—") : "—", unit: "%", sub: "Prévision")
        case 17:
            let available = t.hasPWM(app.wheel.profile) && app.wheel.profile != .inMotionV1
            StatCell(label: "Marge", value: available ? nf(t.margin) : "—", unit: "%", sub: "PWM mesuré")
        case 18:
            StatCell(label: "Cadence", value: app.wheel.physicalConnection ? nf(app.wheel.hz, 1) : "—", unit: "Hz", sub: "Télémétrie")
        case 19:
            StatCell(label: "Moyenne", value: ride.rolling > 0 ? nf(ride.average, 1) : "—", unit: "km/h", sub: "En mouvement")
        default: EmptyView()
        }
    }
}

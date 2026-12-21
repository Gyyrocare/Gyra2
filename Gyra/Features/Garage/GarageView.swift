import Charts
import SwiftData
import SwiftUI
import UserNotifications

struct GarageView: View {
    @Environment(AppState.self) private var app
    @State private var editingPhoto = false
    @State private var renaming = false
    @State private var renameText = ""

    private var batteryPage: some View {
        let w = app.currentWheel
        return ScreenScroll {
            LargeTitle(title: L("g.secBattery"))
            if app.hasWheel {
                NavigationLink { ChargeLog(id: w.id) } label: { Label(L("ridePlus.details"), systemImage: "bolt.batteryblock") }.buttonStyle(.gyraSecondary)
            }
            GroupedList {
                NavRow(icon: "battery.75percent", tone: .ok, title: L("bat.health"), subtitle: L("bat.healthSub"), value: app.battery.internalResistance > 0 ? "\(nf(app.battery.internalResistance)) mΩ" : nil) { BatteryHealthView() }
                NavRow(icon: "square.grid.3x3.fill", tone: app.telemetry.maximumCellGap == nil || app.wheel.stale ? .neutral : (app.telemetry.maximumCellGap ?? 0) > 40 ? .warn : .ok, title: L("cells.title"), subtitle: app.wheel.stale ? "Signal perdu" : app.telemetry.maximumCellGap.map { L("cells.sub", ["v": nf($0)]) } ?? "Aucune cellule reçue") { CellsView() }
                NavRow(icon: "powerplug.fill", tone: .cyan, title: L("chg.assistant"), subtitle: L("chg.assistSub")) { ChargeView() }
            }
            if app.isConnected && !app.wheel.stale { PackComparison(t: app.telemetry) }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var diagnosticsPage: some View {
        let w = app.currentWheel
        return ScreenScroll {
            LargeTitle(title: L("menu.tools"))
            if app.hasWheel {
                NavigationLink { ErrorLogView() } label: {
                    Label("Diagnostic Bluetooth et événements", systemImage: "waveform.path.ecg")
                }
            }

            if !app.settings.knownWheels.isEmpty {
                AutomaticConnectionOptions()
            }
            SectionHeader(title: L("cal.sec"))
            GpsCalibrationCard()
            if app.hasWheel && app.wheel.state != .demo {
                NavigationLink { ControlChecksView(device: w.id) } label: {
                    Label(L("ridePlus.checks"), systemImage: "checklist")
                }.buttonStyle(.gyraSecondary)
            }
            DiagCaptureCard()
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var documentsPage: some View {
        let w = app.currentWheel
        return ScreenScroll {
            LargeTitle(title: L("menu.docs"))
            if app.hasWheel {
                NavigationLink { WheelPassport(wheel: w).id(w.id) } label: {
                    Label("Carnet, factures et entretien", systemImage: "book.closed")
                }.buttonStyle(.gyraSecondary)
            }
            GroupedList {
                NavRow(icon: "checkmark.shield.fill", tone: .red, title: L("cert.title"), subtitle: L("cert.sub")) { CertificateView() }
                Button { app.overlay = .police } label: {
                    ListRow(icon: "eye.fill", tone: .red, title: L("pol.title"), subtitle: L("pol.sub")) {
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3)
                    }
                }
                .buttonStyle(.plain)
                NavRow(icon: "gauge.with.dots.needle.33percent", title: L("br.title"), subtitle: L("br.sub")) { BridageView() }
                NavRow(icon: "person.wave.2.fill", tone: .cyan, title: L("as.title"), subtitle: app.assist.isOn ? L("as.on") : L("as.sub")) { AssistView() }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    var body: some View {
        let w = app.currentWheel
        ScreenScroll {
            HStack {
                LargeTitle(title: L("tab.garage"))
                if app.hasWheel {
                    Button { app.showWheelPicker = true } label: {
                        Image(systemName: "plus").font(.headline).frame(width: 46, height: 46).pane(16, tint: Theme.cyan)
                    }.accessibilityLabel(L("ride.connect"))
                }
            }
            if !app.hasWheel {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        WheelArt(accent: Theme.fg3).frame(width: 90, height: 115).opacity(0.6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("ride.noWheelT")).font(.title(24))
                            Text(L("g.noWheelB")).font(.subheadline).foregroundStyle(Theme.fg2)
                        }
                    }
                    Button { app.showWheelPicker = true } label: { Label(L("ride.connect"), systemImage: "dot.radiowaves.left.and.right") }
                        .buttonStyle(.gyraPrimary)
                }
                .padding(20).pane()
            } else {
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    Button { editingPhoto = true } label: {
                        WheelPhoto(wheel: w).frame(width: 94, height: 100)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "camera.fill").font(.caption)
                                    .padding(7).background(Theme.ink2, in: Circle()).offset(x: 4, y: 4)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("photo.title"))
                    .sheet(isPresented: $editingPhoto) { WheelPhotoPicker(id: w.id) }
                    VStack(alignment: .leading, spacing: 6) {
                        CapLabel("\(w.brand.displayName) · \(w.brand.protocolName)")
                        Button { renameText = w.model; renaming = true } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(w.model).font(.title(28)).multilineTextAlignment(.leading)
                                Image(systemName: "pencil").font(.subheadline).foregroundStyle(Theme.fg3)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("wn.title"))
                        Text("\(nf(app.telemetry.totalDistance > 0 ? app.telemetry.totalDistance : w.odometerKm)) km · " + (app.seriesConfirmed ? WheelPacks.label(app.wheel.cells) : "Série à vérifier"))
                            .font(.caption).foregroundStyle(Theme.fg3)
                        FlowLayout(spacing: 6) {
                            Pill(text: app.isConnected ? L("g.connected") : L("g.parked"), tone: app.isConnected ? .ok : .neutral, icon: "dot.radiowaves.left.and.right")
                            if let pct = app.livePercent { Pill(text: "\(nf(pct)) %") }
                            if let p = app.personalLimit {
                                Pill(text: "Alerte " + nf(p) + " km/h", tone: .cyan, icon: "bell")
                            }

                        }
                    }
                    Spacer(minLength: 0)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(app.settings.knownWheels) { k in
                            Button(k.model) { app.switchWheel(k.id) }
                                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 14).frame(minHeight: 44)
                                .foregroundStyle(k.id == w.id ? Color(hex: 0x07080C) : Theme.fg2)
                                .background(k.id == w.id ? AnyShapeStyle(Theme.cyan) : AnyShapeStyle(Theme.pane2), in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .padding(20).pane()
            }

            if app.hasWheel {
                NavigationLink { WheelSetup(id: w.id).id(w.id) } label: {
                    Label(L("ridePlus.setupPrefix") + w.displayName, systemImage: "slider.horizontal.3")
                }.buttonStyle(.gyraPrimary)
            }
            HStack(spacing: 8) {
                ControlButton(icon: "mappin.and.ellipse", title: L("g.where"), value: app.hasWheel ? w.lastSeen.formatted(.relative(presentation: .named)) : "—", active: false) {
                    app.selectedTab = 1
                }
                NavigationLink { AntiTheftView() } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "shield.lefthalf.filled").font(.system(size: 21))
                        Text(L("g.theft")).font(.system(size: 12, weight: .medium))
                        Text(app.stolen ? L("at.searching").uppercased() : "›").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Theme.fg3)
                    }
                    .foregroundStyle(app.stolen ? Theme.red2 : Theme.fg2)
                    .frame(maxWidth: .infinity, minHeight: 86).pane(22, tint: app.stolen ? Theme.red : nil, interactive: true)
                }
                .buttonStyle(.plain)
                ControlButton(icon: "lock.fill", title: L("g.prox"), value: app.settings.proximityLock ? L("ctl.on") : L("ctl.off"), active: app.settings.proximityLock) {
                    app.settings.proximityLock.toggle()
                }
            }

            GroupedList {
                NavRow(icon: "bolt.batteryblock.fill", tone: .ok, title: L("g.secBattery"), subtitle: L("bat.health") + " · " + L("cells.title")) { batteryPage }
                if app.hasWheel && app.wheel.state != .demo {
                    NavRow(icon: "arrow.down.circle", tone: .cyan, title: "Mise à jour de la roue", subtitle: "Firmware · " + w.brand.displayName) {
                        WheelFirmwarePage(device: w.id, brand: w.brand)
                    }
                }
                NavRow(icon: "waveform.path.ecg", tone: .cyan, title: L("menu.tools"), subtitle: "Bluetooth · GPS · " + L("ridePlus.checks")) { diagnosticsPage }
                NavRow(icon: "book.closed.fill", tone: .violet, title: L("menu.docs"), subtitle: L("menu.service") + " · " + L("cert.title")) { documentsPage }
                NavRow(icon: "exclamationmark.triangle.fill", tone: .red, title: L("saf.title"), subtitle: L("saf.sub")) { SafetyView() }
            }
            SectionHeader(title: L("g.secApp"))
            GroupedList {
                NavRow(icon: "slider.horizontal.3", title: L("set.title"), subtitle: L("set.sub")) { SettingsView() }
                NavRow(icon: "square.grid.2x2.fill", tone: .cyan, title: L("wid.title"), subtitle: L("wid.sub")) { WidgetsInfoView() }
                NavRow(icon: "sparkles", tone: .violet, title: L("siri.title"), subtitle: L("siri.sub")) { SiriView() }
                Button { app.overlay = .onboarding } label: { ListRow(icon: "play.fill", title: L("onb.again")) }.buttonStyle(.plain)
            }
            Text("Gyra \(app.updates.installedVersion) · \(app.updates.installedBuild)").font(.caption).foregroundStyle(Theme.fg3).padding(.top, 4)
        }
        .toolbar(.hidden, for: .navigationBar)
        .alert(L("wn.title"), isPresented: $renaming) {
            TextField(L("wn.field"), text: $renameText)
            Button(L("save")) { app.renameWheel(app.currentWheel.id, to: renameText) }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text(L("wn.lead")) }
    }
}

/// Silhouette de gyroroue (profil).
struct WheelArt: View {
    var accent: Color = Theme.red
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 118
            func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x * s, y: y * s, width: w * s, height: h * s) }
            ctx.fill(Path(ellipseIn: r(19, 140, 80, 8)), with: .color(.black.opacity(0.6)))
            ctx.fill(Path(ellipseIn: r(13, 50, 92, 92)), with: .color(Color(hex: 0x0D0F14)))
            ctx.stroke(Path(ellipseIn: r(13, 50, 92, 92)), with: .color(Color(hex: 0x252A34)), lineWidth: 2)
            ctx.stroke(Path(ellipseIn: r(21, 58, 76, 76)), with: .color(Color(hex: 0x1A1E27)), style: .init(lineWidth: 10 * s, dash: [3 * s, 5 * s]))
            let shell = Path(roundedRect: r(30, 8, 58, 122), cornerRadius: 26 * s)
            ctx.fill(shell, with: .linearGradient(Gradient(colors: [Color(hex: 0x2C313D), Color(hex: 0x11141B)]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            ctx.stroke(shell, with: .color(Color(hex: 0x3A404D)), lineWidth: 1.5)
            ctx.fill(Path(roundedRect: r(44, 20, 30, 5), cornerRadius: 2.5 * s), with: .color(accent))
            ctx.fill(Path(roundedRect: r(50, 31, 18, 6), cornerRadius: 3 * s), with: .color(Theme.cyan.opacity(0.85)))
            ctx.fill(Path(ellipseIn: r(49, 86, 20, 20)), with: .color(Color(hex: 0x0B0D12)))
            ctx.fill(Path(roundedRect: r(6, 110, 28, 7), cornerRadius: 3 * s), with: .color(Color(hex: 0x2A2F3A)))
            ctx.fill(Path(roundedRect: r(84, 110, 28, 7), cornerRadius: 3 * s), with: .color(Color(hex: 0x2A2F3A)))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Santé de la batterie

struct BatteryHealthView: View {
    @Environment(AppState.self) private var app
    private var points: [PackSnapshot] { (app.currentWheel.batteryHistory ?? []).filter { $0.date >= (app.currentWheel.packChangedAt ?? .distantPast) } }
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("bat.health"), subtitle: L("bat.lead"))
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading) {
                        CapLabel(L("bat.ir"))
                        HStack(alignment: .firstTextBaseline) { Text(points.last.map { nf($0.internalResistance) } ?? (app.battery.internalResistance > 0 ? nf(app.battery.internalResistance) : "—")).font(.num(34)); Text("mΩ").foregroundStyle(Theme.fg3) }
                    }
                    Spacer()
                    if app.rangeConfigured { Pill(text: "\(nf(app.battery.capacityWh / max(1, app.currentWheel.capacityWh) * 100)) % · estimation", tone: .neutral) }
                }
                Chart(points) { p in
                    AreaMark(x: .value("date", p.date), y: .value("mΩ", p.internalResistance)).foregroundStyle(Theme.warn.opacity(0.15))
                    LineMark(x: .value("date", p.date), y: .value("mΩ", p.internalResistance)).foregroundStyle(Theme.warn).symbol(.circle)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 140)
            }
            .padding(16).pane()
            // Capacité au fil des mois : l’usure réelle du pack.
            VStack(alignment: .leading, spacing: 10) {
                CapLabel(L("bat.hist"))
                if points.count < 2 {
                    Text(L("bat.histEmpty")).font(.subheadline).foregroundStyle(Theme.fg3)
                } else {
                    let nominal = max(1, app.currentWheel.capacityWh)
                    Chart(points) { p in
                        LineMark(x: .value("date", p.date), y: .value("%", p.capacityWh / nominal * 100)).foregroundStyle(Theme.ok).symbol(.circle)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 140)
                    if let f = points.first, let l = points.last {
                        Text(L("bat.histLoss", ["v": nf((f.capacityWh - l.capacityWh) / nominal * 100, 1), "d": dateString(f.date, "MMM yyyy")]))
                            .font(.caption).foregroundStyle(Theme.fg2)
                    }
                }
            }
            .padding(16).pane()
            HStack {
                KV(label: L("bat.cap"), value: app.rangeConfigured ? nf(app.battery.capacityWh) : "—", unit: " Wh")
                KV(label: L("bat.declared"), value: app.currentWheel.energyKnown ? nf(app.currentWheel.capacityWh) : "—", unit: " Wh")
                KV(label: "Wh/km", value: nf(app.battery.whPerKm, 1))
            }
            .padding(16).pane()
            VoltageRow()
            RideLimitEditor()
            CapacityEditor()
            infoCard(icon: "battery.100percent.bolt", tone: .cyan, title: L("bat.true"), body: L("bat.trueB"))
            GroupedList {
                ToggleRow(icon: "snowflake", title: L("bat.storage"), subtitle: L("bat.storageB"), isOn: Binding(get: { app.settings.storageReminder }, set: { app.settings.storageReminder = $0 }))
                ToggleRow(icon: "thermometer.snowflake", title: L("bat.winter"), subtitle: L("bat.winterB"), isOn: Binding(get: { app.settings.winterMode }, set: { app.settings.winterMode = $0 }))
                ListRow(icon: "exclamationmark.triangle", title: L("bat.lowV"), subtitle: L("bat.lowVB"))
            }
        }
    }
}

// MARK: - Cellules

private struct CellVoltageBars: View {
    let values: [Double]
    let scale: ClosedRange<Double>

    var body: some View {
        let minimum = values.min()
        let maximum = values.max()
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(values.indices, id: \.self) { i in
                    let lowest = minimum != maximum && values[i] == minimum
                    RoundedRectangle(cornerRadius: 2)
                        .fill(lowest ? Theme.warn : Theme.cyan)
                        .frame(height: CellsView.barHeight(values[i], scale.lowerBound, scale.upperBound))
                }
            }.frame(height: 46, alignment: .bottom).accessibilityHidden(true)
            HStack {
                Text("n° 1")
                Spacer()
                Text("n° \(values.count)")
            }.font(.caption2).foregroundStyle(Theme.fg2)
            if let minimum, let maximum, minimum != maximum {
                let indices = values.indices.filter { values[$0] == minimum }.map { String($0 + 1) }
                Text("Minimum · n° " + indices.joined(separator: ", ")).font(.caption).foregroundStyle(Theme.warn)
            }
        }
    }
}

struct CellsView: View {
    @Environment(AppState.self) private var app

    /// Hauteur de la barre d’une cellule (46 pt max), la plus basse en bas de l’échelle.
    static func barHeight(_ v: Double, _ mn: Double, _ mx: Double) -> CGFloat {
        let range: Double = max(0.02, mx - mn + 0.01)
        let rel: Double = 0.2 + (v - mn + 0.01) / range * 0.8
        return CGFloat(46 * max(0.15, min(1, rel)))
    }
    var body: some View {
        let cells = app.telemetry.cellVoltages
        ScreenScroll {
            LargeTitle(title: L("cells.title"), subtitle: L("cells.lead"))
            CellJournal(wheelID: app.currentWheel.id).id(app.currentWheel.id)
            if app.isConnected && !app.wheel.stale {
                if let hot = app.telemetry.leaperKimBatteryHot {
                    LabeledContent("État thermique signalé par LeaperKim", value: hot ? "Élevé" : "Normal")
                        .foregroundStyle(hot ? Theme.warn : Theme.fg2)
                }
                NosfetPackOverview(t: app.telemetry)
                PackReceptionView(t: app.telemetry)
            }
            if app.wheel.stale || !app.isConnected {
                Text("Télémétrie périmée").foregroundStyle(Theme.warn)
            } else if !app.telemetry.bms.isEmpty {
                let scale = app.telemetry.sharedCellRange
                if app.telemetry.bms.count > 1 {
                    Text(scale == nil ? "Échelles séparées · relevés décalés ou tailles différentes" : "Même échelle de tension pour tous les packs")
                        .font(.caption).foregroundStyle(Theme.fg2)
                }
                ForEach(app.telemetry.bms.keys.sorted(), id: \.self) { id in
                    let values = app.telemetry.bms[id] ?? []
                    if let low = values.min(), let high = values.max() {
                        VStack(alignment: .leading, spacing: 8) {
                            let side = app.telemetry.nosfetSeries == nil ? "Pack \(id + 1)" : (id == 0 ? "Pack gauche" : "Pack droit")
                            Text("\(side) • \(values.count)S • Σ \(nf(values.reduce(0, +), 2)) V").font(.headline)
                            Text("\(nf(low, 3)) – \(nf(high, 3)) V • Δ \(nf((high - low) * 1000)) mV")
                            if let stamp = app.telemetry.cellDates[id] {
                                Text("Relevé complet · " + stamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.fg2)
                            }
                            CellVoltageBars(values: values, scale: scale ?? (low...high))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) {
                                ForEach(values.indices, id: \.self) { i in
                                    Text("\(i + 1) · \(nf(values[i], 3)) V").font(.caption.monospacedDigit())
                                        .foregroundStyle(low != high && values[i] == low ? Theme.warn : Theme.fg2)
                                }
                            }
                        }.padding(16).pane()
                    }
                }
            } else if cells.isEmpty {
                if app.telemetry.packReception.isEmpty && app.telemetry.nosfetSeries == nil {
                    infoCard(icon: "info.circle", tone: .neutral, title: L("cells.none"), body: L("cells.noneB"))
                }
            } else {
                let mn = cells.min() ?? 0, mx = cells.max() ?? 0
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        KV(label: L("cells.min"), value: nf(mn, 3), unit: " V")
                        KV(label: L("cells.max"), value: nf(mx, 3), unit: " V")
                        KV(label: L("cells.gap"), value: nf((mx - mn) * 1000), unit: " mV")
                    }
                    let packs = max(1, app.telemetry.cellPacks)
                    let per = max(1, cells.count / packs)
                    if packs > 1 {
                        Text(L("cells.packs", ["p": packs, "n": per])).font(.caption).foregroundStyle(Theme.fg3)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: per % 15 == 0 ? 15 : 12), spacing: 4) {
                        ForEach(Array(cells.enumerated()), id: \.offset) { i, v in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.05))
                                RoundedRectangle(cornerRadius: 4).fill(v == mn ? Theme.warn : Theme.ok).opacity(0.8)
                                    .frame(height: Self.barHeight(v, mn, mx))
                                Text("\(i % per + 1)").font(.system(size: 8, design: .monospaced)).foregroundStyle(.black.opacity(0.75)).padding(.bottom, 2)
                            }
                            .frame(height: 46)
                            .accessibilityLabel("\(L("cells.cell")) \(i + 1) : \(nf(v, 3)) V")
                        }
                    }
                    if let low = cells.firstIndex(of: mn) {
                        let letters: [String] = ["A", "B", "C", "D"]
                        let name: String = packs > 1 ? letters[min(3, low / per)] + String(low % per + 1) : String(low + 1)
                        Text(L("cells.lowCell", ["n": name])).font(.caption).foregroundStyle(Theme.fg3)
                    }
                }
                .padding(16).pane()
                if (mx - mn) * 1000 > 40 {
                    VStack(spacing: 12) {
                        infoCard(icon: "arrow.triangle.2.circlepath", tone: .warn, title: L("cells.bal"), body: L("cells.balB"))
                        Button(L("cells.balBtn")) {
                            let tonight = Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: .now) ?? .now
                            Notifier.schedule(L("cells.bal"), L("cells.balB"), at: tonight, id: "balance")
                            app.toast(.ok, "bell", L("cells.balDone"))
                        }
                        .buttonStyle(.gyraSecondary)
                    }
                }
            }
        }
    }
}

// MARK: - Assistant de charge

struct ChargeView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        ScreenScroll {
            LargeTitle(title: L("chg.assistant"), subtitle: L("chg.lead"))
            ChargeReminder(wheel: app.currentWheel).id(app.currentWheel.id)
            if app.isConnected && !app.wheel.stale && app.telemetry.isCharging && app.rangeConfigured { ChargeCard() } else {
                infoCard(icon: "powerplug", tone: .neutral, title: L("chg.notNow"), body: L("chg.notNowB"))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(L("chg.targetT")).font(.headline); Spacer(); Text("\(nf(app.settings.chargeTarget)) %").font(.num(22)) }
                Slider(value: Binding(get: { app.settings.chargeTarget }, set: { app.settings.chargeTarget = $0 }), in: 60...100, step: 5).tint(Theme.cyan)
                Text(L("chg.targetB")).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            .padding(16).pane()
            GroupedList {
                ToggleRow(icon: "moon.fill", tone: .violet, title: L("chg.offpeak"), subtitle: L("chg.offpeakB"), isOn: Binding(get: { app.settings.offPeakReminder }, set: { app.settings.offPeakReminder = $0 }))
                ListRow(icon: "eurosign", title: L("chg.price"), value: "\(nf(app.settings.electricityPrice, 2)) €/kWh")
                Button { app.selectedTab = 1 } label: { ListRow(icon: "powerplug.fill", tone: .ok, title: L("chg.club"), subtitle: L("chg.clubB")) }.buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Usure anormale

struct WearView: View {
    @Environment(AppState.self) private var app
    private var points: [PackSnapshot] { (app.currentWheel.batteryHistory ?? []).filter { $0.date >= (app.currentWheel.packChangedAt ?? .distantPast) } }
    var body: some View {
        let ref = points.first?.whPerKmAt20 ?? 0
        let now = points.last?.whPerKmAt20 ?? ref
        let drift = ref > 0 ? (now - ref) / ref * 100 : 0
        ScreenScroll {
            if points.count < 2 {
                Text("Deux relevés hebdomadaires de cette roue sont nécessaires pour comparer la consommation.").padding()
            } else {
            LargeTitle(title: L("wear.title"), subtitle: L("wear.lead"))
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(L("wear.cons")).font(.headline); Spacer(); Pill(text: drift > 12 ? L("wear.abnormal") : L("wear.normal"), tone: drift > 12 ? .crit : .ok) }
                Chart {
                    ForEach(points) { p in LineMark(x: .value("d", p.date), y: .value("Wh/km", p.whPerKmAt20)).foregroundStyle(Theme.cyan).symbol(.circle) }
                    RuleMark(y: .value("ref", ref)).foregroundStyle(Theme.fg3).lineStyle(.init(dash: [4, 4]))
                        .annotation(position: .top, alignment: .leading) { Text(L("wear.ref")).font(.caption2).foregroundStyle(Theme.fg3) }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 140)
            }
            .padding(16).pane()
            Text(L("wear.body")).font(.subheadline).foregroundStyle(Theme.fg2).padding(16).pane()
            GroupedList {
                ListRow(icon: "circle.dashed", title: L("wear.tyre"), value: drift > 12 ? L("wear.check") : "Non mesuré")
                ListRow(icon: "gearshape.2", title: L("wear.bear"), value: "Non mesuré")
                ListRow(icon: "bolt.fill", title: L("wear.motor"), value: "Non mesuré")
                NavRow(icon: "scalemass.fill", tone: .cyan, title: L("wt.title"), subtitle: L("wt.sub", ["v": nf(app.settings.carriedWeightKg)])) { SettingsView() }
            }
            }
        }
    }
}

// MARK: - Entretien

struct MaintenanceView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var ctx
    @Query(sort: \MaintenanceRecord.dueKm) private var items: [MaintenanceRecord]
    var body: some View {
        let odo = app.telemetry.totalDistance > 0 ? app.telemetry.totalDistance : app.currentWheel.odometerKm
        let next = items.first { $0.doneDate == nil }
        ScreenScroll {
            LargeTitle(title: L("maint.title"), subtitle: odo > 0 ? L("maint.lead", ["v": nf(odo)]) : L("maint.sub"))
            if items.isEmpty {
                infoCard(icon: "wrench.and.screwdriver.fill", tone: .neutral, title: L("maint.emptyT"), body: L("maint.emptyB"))
            } else {
            VStack(spacing: 0) {
                ForEach(items) { m in
                    HStack(alignment: .top, spacing: 12) {
                        Circle()
                            .strokeBorder(m.doneDate != nil ? Theme.ok : m.id == next?.id ? Theme.warn : Theme.fg3, lineWidth: 2)
                            .background(Circle().fill(m.doneDate != nil ? Theme.ok : .clear))
                            .frame(width: 12, height: 12).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("mt.\(m.key)")).font(.subheadline.weight(.semibold))
                            Text(m.doneDate != nil ? L("maint.done") : m.dueKm <= odo ? L("maint.now") : L("maint.planned")).font(.caption).foregroundStyle(Theme.fg3)
                        }
                        Spacer()
                        Text("\(nf(m.dueKm)) km").font(.num(13)).foregroundStyle(Theme.fg3)
                        if m.doneDate == nil {
                            Button { m.doneDate = .now; try? ctx.save() } label: { Image(systemName: "checkmark.circle") }.accessibilityLabel(L("maint.markDone"))
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(16).pane()
            }
            infoCard(icon: "checkmark.seal.fill", tone: .ok, title: L("bi.title"), body: L("bi.body"))
            Link(destination: URL(string: "https://wa.me/?text=\(L("maint.waText").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")!) {
                Label(L("maint.book"), systemImage: "calendar")
            }
            .buttonStyle(.gyraPrimary)
        }
        .task(id: odo) {
            // Plan d’entretien créé au premier kilométrage réel lu sur la roue.
            guard items.isEmpty, odo > 0, app.hasWheel, app.wheel.state != .demo else { return }
            for (key, every) in [("tyre", 500.0), ("axle", 1000), ("bal", 1500), ("tyre2", 3000), ("bear", 5000)] {
                ctx.insert(MaintenanceRecord(key: key, dueKm: (odo / every).rounded(.up) * every))
            }
            try? ctx.save()
        }
    }
}

// MARK: - Journal d’erreurs

/// Capacité de la batterie saisie à la main, en Wh ou en Ah (convertie avec la tension nominale du pack).
struct CapacityEditor: View {
    @Environment(AppState.self) private var app
    @State private var value = ""
    @State private var inAh = false
    @FocusState private var focused: Bool

    private var nominalV: Double { Double(app.wheel.cells) * 3.6 }
    private var wh: Double? {
        guard let v = Double(value.replacingOccurrences(of: ",", with: ".")), v > 0 else { return nil }
        guard !inAh || app.seriesConfirmed else { return nil }
        return inAh ? v * nominalV : v
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("bat.capT")).font(.headline)
            Text(L("bat.capB")).font(.subheadline).foregroundStyle(Theme.fg2)
            HStack(spacing: 10) {
                TextField(inAh ? "18" : "2700", text: $value)
                    .keyboardType(.decimalPad).focused($focused)
                    .font(.num(20))
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                Picker("", selection: $inAh) { Text("Wh").tag(false); Text("Ah").tag(true) }
                    .pickerStyle(.segmented).frame(width: 110)
            }
            if inAh, !app.seriesConfirmed { Text("Sélectionne la série avant de convertir les Ah.").foregroundStyle(Theme.warn) }
            if inAh, let wh {
                Text(L("bat.capConv", ["v": nf(nominalV, 1), "w": nf(wh)])).font(.caption).foregroundStyle(Theme.fg3)
            }
            Button(L("save")) {
                if let wh { app.setCapacity(wh); value = ""; focused = false }
            }
            .buttonStyle(.gyraSecondary)
            .disabled(wh.map { $0 < 100 || $0 > 20_000 } ?? true)
        }
        .padding(16).pane()
    }
}

private struct RideLimitEditor: View {
    @Environment(AppState.self) private var app

    private func value(_ key: WritableKeyPath<RideLimits, Int>) -> Binding<Int> {
        Binding(get: { (app.currentWheel.rideLimits ?? RideLimits())[keyPath: key] },
                set: { newValue in
            var limits = app.currentWheel.rideLimits ?? RideLimits()
            limits[keyPath: key] = newValue
            app.setRideLimits(limits)
        })
    }

    var body: some View {
        let limits = app.currentWheel.rideLimits ?? RideLimits()
        DisclosureGroup("Alertes de conduite · \(app.currentWheel.model)") {
            VStack(alignment: .leading, spacing: 12) {
                Text("0 désactive le seuil. Ces alertes Gyra ne modifient pas la roue.").font(.footnote)
                Stepper("Batterie faible · \(limits.lowPercent) %", value: value(\.lowPercent), in: 0...60, step: 5)
                if limits.lowPercent > 0 {
                    Stepper("Vitesse à ce niveau · \(limits.lowSpeed) km/h", value: value(\.lowSpeed), in: 0...70, step: 5)
                    Text("Après 5 secondes sous le seuil en roulant.").font(.caption)
                }
                AdditionalRideLimits().id(app.currentWheel.id)
                Stepper("Courant prolongé · \(limits.sustainedAmps) A", value: value(\.sustainedAmps), in: 0...120, step: 5)
                if limits.sustainedAmps > 0 {
                    Stepper("Pendant \(limits.duration) s", value: value(\.duration), in: 2...30)
                    Text("Courant de décharge mesuré uniquement, hors freinage.").font(.caption)
                }
            }.padding(.top, 12)
        }.padding(16).pane()
    }
}

private struct CellJournal: View {
    @Environment(AppState.self) private var app
    let wheelID: UUID
    @State private var records: [CellReading] = []
    @State private var baseline: UUID?
    @State private var failure = false
    @State private var confirm = false
    private var key: String { "gyra.cells." + wheelID.uuidString }
    private var canSave: Bool {
        app.wheel.deviceID == wheelID && app.wheel.physicalConnection && !app.wheel.stale &&
            CellReading(app.telemetry, now: .now) != nil
    }

    private func save() {
        guard canSave, let reading = CellReading(app.telemetry, now: .now) else { return }
        let next = Array(([reading] + records).prefix(12))
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: key)
            records = next
            baseline = next.dropFirst().first?.id
            failure = false
        } catch { failure = true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Suivi des cellules", systemImage: "chart.bar.xaxis").font(.headline)
            Button("Enregistrer un relevé") { save() }.buttonStyle(.gyraSecondary).disabled(!canSave)
            Text("À l’arrêt avec données BMS récentes. Les 12 derniers relevés restent sur cet appareil, par roue.")
                .font(.caption).foregroundStyle(Theme.fg2)
            if failure { Text("Relevé illisible ou enregistrement impossible.").foregroundStyle(Theme.warn) }
            if let last = records.first {
                Text("Dernier relevé · \(last.time.formatted()) · \(nf(last.voltage, 1)) V")
                if records.count > 1 {
                    Picker("Comparer avec", selection: $baseline) {
                        ForEach(Array(records.dropFirst())) { row in
                            Text("\(row.time.formatted()) · \(nf(row.voltage, 1)) V").tag(Optional(row.id))
                        }
                    }
                    Text("La variation relative retranche la variation moyenne du pack. Comparer à température et charge proches.").font(.caption)
                }
                ForEach(last.packs.keys.sorted(), id: \.self) { pack in
                    CellReadingDetail(reading: last, earlier: records.first { $0.id == baseline }, pack: pack)
                }
                Button("Effacer les relevés de cette roue", role: .destructive) { confirm = true }
            }
        }.padding(16).pane()
        .onAppear {
            guard let data = UserDefaults.standard.data(forKey: key) else { return }
            do {
                records = try JSONDecoder().decode([CellReading].self, from: data)
                baseline = records.dropFirst().first?.id
            } catch { failure = true }
        }
        .confirmationDialog("Effacer les relevés BMS de cette roue ?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) {
                UserDefaults.standard.removeObject(forKey: key)
                records = []; baseline = nil
            }
        }
    }
}

private struct CellReadingDetail: View {
    let reading: CellReading
    let earlier: CellReading?
    let pack: Int
    var body: some View {
        let values = reading.packs[pack] ?? []
        let delta = earlier.flatMap { reading.relativeChange(pack: pack, from: $0) }
        DisclosureGroup("Pack \(pack + 1) · \(values.count) cellules") {
            if let low = values.min(), let high = values.max() {
                LabeledContent("Écart", value: "\(nf((high - low) * 1000)) mV")
            }
            if let cycles = reading.cycles[pack] { LabeledContent("Cycles", value: "\(cycles)") }
            if let temp = reading.temperatures[pack]?.max() { LabeledContent("Température max.", value: "\(nf(temp, 1)) °C") }
            if earlier != nil && delta == nil { Text("Pack absent ou nombre de cellules différent.").font(.caption) }
            ForEach(values.indices, id: \.self) { i in
                HStack {
                    Text("C\(i + 1)")
                    Spacer()
                    Text("\(nf(values[i], 3)) V")
                    if let delta { Text("\(delta[i] > 0 ? "+" : "")\(nf(delta[i], 1)) mV").frame(width: 100, alignment: .trailing) }
                }.font(.caption.monospacedDigit())
            }
        }
    }
}

private struct ChargeReminder: View {
    let wheel: KnownWheel
    @State private var minutes = 60
    @State private var deadline: Date?
    @State private var busy = false
    @State private var failed = false
    private var key: String { "gyra.charge.reminder." + wheel.id.uuidString }

    private func schedule() async {
        busy = true
        defer { busy = false }
        let center = UNUserNotificationCenter.current()
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { failed = true; return }
            let content = UNMutableNotificationContent()
            content.title = "Vérifie la charge · " + wheel.displayName
            content.body = "Le délai choisi est écoulé. Gyra ne coupe pas le chargeur."
            content.sound = .default
            let seconds = TimeInterval(minutes * 60)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
            let end = Date().addingTimeInterval(seconds)
            UserDefaults.standard.set(end, forKey: key)
            deadline = end
            failed = false
        } catch { failed = true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Rappel de charge", systemImage: "timer").font(.headline)
            Text("Notification sur cet iPhone, même après déconnexion. Ce rappel ne coupe pas le chargeur.").font(.footnote)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let deadline, deadline > context.date {
                    HStack {
                        Text(deadline, style: .timer).monospacedDigit()
                        Button("Annuler") {
                            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [key])
                            UserDefaults.standard.removeObject(forKey: key)
                            self.deadline = nil
                        }
                    }
                } else {
                    Stepper("Durée · \(minutes / 60) h \(minutes % 60) min", value: $minutes, in: 15...1440, step: 15)
                    Button("Programmer le rappel") { Task { await schedule() } }.buttonStyle(.gyraSecondary)
                }
            }.disabled(busy)
            if failed { Text("Rappel indisponible. Vérifie les autorisations de notification.").foregroundStyle(Theme.warn) }
        }.padding(16).pane()
        .onAppear { deadline = UserDefaults.standard.object(forKey: key) as? Date }
    }
}

private struct AdditionalRideLimits: View {
    @Environment(AppState.self) private var app
    @State private var floorText = ""
    @State private var ceilingText = ""
    @State private var saved = false

    private func binding(_ index: Int, _ path: WritableKeyPath<BatterySpeedBand, Int>) -> Binding<Int> {
        Binding(get: {
            let bands = app.currentWheel.rideLimits?.extraBands ?? []
            return bands.indices.contains(index) ? bands[index][keyPath: path] : 0
        }, set: { v in
            var limits = app.currentWheel.rideLimits ?? RideLimits()
            var bands = limits.extraBands ?? []
            while bands.count <= index { bands.append(BatterySpeedBand()) }
            bands[index][keyPath: path] = v
            limits.extraBands = bands
            app.setRideLimits(limits)
        })
    }

    private func volts(_ text: String) -> Double? {
        if text.isEmpty { return 0 }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")),
              value.isFinite, (0...300).contains(value) else { return nil }
        return value
    }

    private var valid: Bool {
        guard let a = volts(floorText), let b = volts(ceilingText) else { return false }
        return a == 0 || b == 0 || a < b
    }

    var body: some View {
        DisclosureGroup("Deux paliers supplémentaires") {
            ForEach(0..<2, id: \.self) { i in
                let level = binding(i, \.percent)
                let speed = binding(i, \.speed)
                VStack(alignment: .leading) {
                    Stepper("Palier \(i + 2) · \(level.wrappedValue) %", value: level, in: 0...100, step: 5)
                    Stepper("Vitesse · \(speed.wrappedValue) km/h", value: speed, in: 0...70, step: 5)
                }.padding(.vertical, 6)
            }
            Text("Après 5 s de roulage sous le niveau choisi, le plus bas des deux seuils actifs s’applique. Le premier palier reste indépendant.").font(.caption)
        }
        DisclosureGroup("Alertes de tension du pack") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Valeurs personnelles en volts pour le pack entier. Seuil franchi pendant 2 s. Un champ vide désactive l’alerte.").font(.caption)
                TextField("Seuil bas (V)", text: $floorText).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                TextField("Seuil haut (V)", text: $ceilingText).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                if !valid { Text("Saisis de 0 à 300 V avec le seuil bas inférieur au seuil haut.").foregroundStyle(Theme.warn) }
                Button(saved ? "Seuils enregistrés" : "Enregistrer les seuils") {
                    var limits = app.currentWheel.rideLimits ?? RideLimits()
                    limits.voltageFloor = volts(floorText)
                    limits.voltageCeiling = volts(ceilingText)
                    app.setRideLimits(limits)
                    saved = true
                }.disabled(!valid)
            }.padding(.top, 8)
        }
        .onAppear {
            let limits = app.currentWheel.rideLimits
            if let v = limits?.voltageFloor, v > 0 { floorText = String(v) }
            if let v = limits?.voltageCeiling, v > 0 { ceilingText = String(v) }
        }
        .onChange(of: floorText) { _, _ in saved = false }
        .onChange(of: ceilingText) { _, _ in saved = false }
    }
}

private struct AutomaticConnectionOptions: View {
    @State private var confirmDisconnect = false
    @State private var pendingConnection: UUID?
    @Environment(AppState.self) private var app

    var body: some View {
        let wheels = app.settings.knownWheels
        let enabled = wheels.filter { $0.automaticConnection != false }.count
        DisclosureGroup("Reconnexion Bluetooth · \(enabled)/\(wheels.count)") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(wheels) { saved in
                    Toggle(isOn: Binding(get: { saved.automaticConnection != false },
                                         set: { app.setAutomaticConnection($0, for: saved.id) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(saved.displayName).font(.headline)
                            Text(app.wheel.reconnectStatus(for: saved.id))
                                .font(.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                }
                if enabled == 0 {
                    Text("Recherche automatique désactivée. Les roues restent disponibles dans le sélecteur.").font(.caption)
                } else if app.wheel.automaticSearchPaused {
                    Button("Reprendre la recherche automatique") { app.wheel.resumeAutomaticSearch() }
                        .buttonStyle(.gyraSecondary)
                }
                Text("La première roue autorisée qui répond se connecte. Désactiver une roue garde la liaison en cours et empêche sa prochaine connexion automatique.")
                    .font(.caption).foregroundStyle(Theme.fg2)
                if app.wheel.physicalConnection {
                    Button("Déconnecter la roue et suspendre la recherche", role: .destructive) {
                        pendingConnection = app.wheel.connectionID
                        confirmDisconnect = true
                    }.disabled(app.wheel.hasSample && !app.wheel.stale && app.telemetry.speed >= 1)
                } else if app.wheel.state == .connecting {
                    Button("Annuler la connexion") {
                        pendingConnection = app.wheel.connectionID
                        confirmDisconnect = true
                    }
                } else if enabled > 0 && !app.wheel.automaticSearchPaused && app.wheel.state != .demo {
                    Button("Suspendre la recherche") {
                        guard !app.wheel.physicalConnection, app.wheel.state != .connecting else { return }
                        app.wheel.disconnect()
                    }
                }
                Button("Choisir une roue manuellement") { app.showWheelPicker = true }
                    .buttonStyle(.gyraSecondary)
            }.padding(.top, 12)
        }.padding().pane()
        .confirmationDialog("Déconnecter la roue ?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Déconnecter", role: .destructive) {
                guard pendingConnection == app.wheel.connectionID,
                      app.wheel.physicalConnection || app.wheel.state == .connecting,
                      !app.wheel.hasSample || app.wheel.stale || app.telemetry.speed < 1 else { return }
                app.wheel.disconnect()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Le partage en direct et le journal CSV s’arrêtent. Le trajet en cours se termine après 90 s sans reconnexion. La recherche reste en pause jusqu’à sa reprise, une connexion manuelle ou un nouveau lancement.")
        }
    }
}

private struct WheelFirmwarePage: View {
    @Environment(AppState.self) private var app
    let device: UUID
    let brand: WheelBrand
    @AppStorage private var previous: String

    init(device: UUID, brand: WheelBrand) {
        self.device = device
        self.brand = brand
        _previous = AppStorage(wrappedValue: "", "gyra.firmware." + device.uuidString + "." + brand.rawValue)
    }

    private var storeID: String? {
        switch brand {
        case .leaperkim: "6466134098"
        case .gotway: "6762254331"
        case .kingsong: "1497491652"
        case .nosfet: "6754307336"
        case .inmotion: "6762603280"
        case .ninebot: "1484302191"
        case .vesc: nil
        }
    }

    private var sameWheel: Bool {
        app.wheel.physicalConnection && app.wheel.deviceID == device && app.wheel.brand == brand
    }
    private var stationary: Bool {
        let t = app.telemetry
        return sameWheel && !app.wheel.stale && t.sampleReceived && t.speed == 0 &&
            (0...1).contains(Date().timeIntervalSince(t.timestamp))
    }
    private struct Reference: Codable {
        let model: String
        let version: String
        let numeric: Bool
        let date: Date
    }

    private var saved: Reference? {
        try? JSONDecoder().decode(Reference.self, from: Data(previous.utf8))
    }

    private var current: Reference? {
        guard sameWheel, !app.wheel.stale else { return nil }
        let t = app.telemetry
        let model = t.controllerModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let v = t.firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !["", "0", "0.0.0", "Non reçu", "—"].contains(v) {
            return Reference(model: model, version: v, numeric: false, date: .now)
        }
        guard let code = t.firmwareCode, code > 0 else { return nil }
        return Reference(model: model, version: String(code), numeric: true, date: .now)
    }

    var body: some View {
        List {
            Section("Identification · " + brand.displayName) {
                if sameWheel, let model = app.telemetry.controllerModel {
                    LabeledContent("Modèle reçu", value: model)
                }
                LabeledContent("Firmware reçu", value: current?.version ?? "Indisponible")
                if let saved {
                    LabeledContent("Avant intervention", value: saved.version)
                    LabeledContent("Modèle mémorisé", value: saved.model)
                    LabeledContent("Date", value: saved.date.formatted(date: .abbreviated, time: .shortened))
                    if let current {
                        if current.model != saved.model || current.numeric != saved.numeric {
                            Text("Comparaison suspendue. Le modèle ou le format de version diffère.")
                        } else {
                            Text(current.version == saved.version ? "Version identique" : "Version différente de la référence")
                        }
                    }
                } else if !previous.isEmpty {
                    LabeledContent("Ancienne référence", value: previous)
                    Text("Modèle absent de cette référence. Mémorise la version actuelle pour les prochaines comparaisons.")
                }
                if current?.model.isEmpty == true { Text("En attente du modèle du contrôleur.") }
                Button("Mémoriser la version actuelle") {
                    if stationary, let current, !current.model.isEmpty,
                       let data = try? JSONEncoder().encode(current) {
                        previous = String(decoding: data, as: UTF8.self)
                    }
                }.disabled(!stationary || current?.model.isEmpty != false)
            }
            Section("Mise à jour constructeur") {
                Text("Gyra ne vérifie pas la disponibilité des mises à jour. L’application du fabricant vérifie la compatibilité et réalise l’installation sur les modèles pris en charge.")
                if sameWheel {
                    Button("Déconnecter la roue de Gyra") {
                        if stationary { app.wheel.disconnect() }
                    }.disabled(!stationary)
                    if !stationary { Text("En attente de données récentes à l’arrêt.") }
                } else if app.wheel.physicalConnection {
                    Text("Une autre roue est connectée. Reviens au garage pour vérifier la sélection.")
                } else if let storeID, let url = URL(string: "https://apps.apple.com/app/id" + storeID) {
                    Link("Application " + brand.displayName + " sur l’App Store", destination: url)
                } else {
                    Text("Pour un contrôleur VESC, consulte le fabricant de la roue pour identifier le matériel et le logiciel adaptés.")
                }
                Text("Suis les consignes du fabricant. Une fois l’installation terminée, reconnecte la même roue à Gyra pour comparer les versions.")
            }
        }.navigationTitle("Firmware").navigationBarTitleDisplayMode(.inline)
    }
}

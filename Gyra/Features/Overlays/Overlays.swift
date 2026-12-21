import SwiftUI

// MARK: - Chute détectée : compte à rebours de 30 s

struct FallView: View {
    @Environment(AppState.self) private var app
    let started: Date
    @State private var sent = false

    var body: some View {
        TimelineView(.periodic(from: started, by: 1)) { ctx in
            let left = max(0, 30 - Int(ctx.date.timeIntervalSince(started)))
            VStack(spacing: 18) {
                IconTile(icon: "exclamationmark.triangle.fill", tone: .red, size: 56)
                Text(L("fall.title")).font(.title(30))
                Text(L("fall.body")).font(.body).foregroundStyle(Theme.fg2).multilineTextAlignment(.center).frame(maxWidth: 300)
                ZStack {
                    Circle().stroke(.white.opacity(0.1), lineWidth: 10)
                    Circle().trim(from: 0, to: Double(sent ? 0 : left) / 30).stroke(Theme.red, style: .init(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.linear(duration: 1), value: left)
                    Text("\(sent ? 0 : left)").font(.num(96, .medium, width: .compressed)).contentTransition(.numericText(countsDown: true))
                }
                .frame(width: 220, height: 220)
                Text(sent ? "Procédure SOS déclenchée · réception non confirmée" : L("fall.will", ["n": primaryName]))
                    .font(.subheadline.weight(sent ? .semibold : .regular))
                    .foregroundStyle(sent ? Theme.red2 : Theme.fg2)
                Spacer()
                Button(L("fall.ok")) { app.fallConfirmedOK() }.buttonStyle(.gyraLight)
                Button(L("fall.now")) { send() }.buttonStyle(GyraButtonStyle(kind: .emergency)).disabled(sent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RadialGradient(colors: [Color(hex: 0x4A0716), Color(hex: 0x16040A), Color(hex: 0x0A0205)], center: .init(x: 0.5, y: 0.3), startRadius: 0, endRadius: 520).ignoresSafeArea())
            .onChange(of: left, initial: true) { _, l in
                guard !sent else { return }
                if l % 2 == 0 { app.sound.beep(frequency: 880, duration: 0.12) }
                if l == 0, !sent { send() }
            }
        }
        .onAppear { app.voice.say(L("fall.say"), urgent: true) }
        .sensoryFeedback(.warning, trigger: sent)
    }

    private var primaryName: String { app.settings.contacts.first(where: \.primary)?.name ?? app.settings.contacts.first?.name ?? L("saf.noContact") }

    private func send() {
        guard !sent else { return }
        sent = true
        app.sendEmergency(kind: "fall")
        app.sound.siren(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { app.sound.siren(false) }
    }
}

// MARK: - Alerte panique

struct PanicView: View {
    @Environment(AppState.self) private var app
    @State private var strobe = false
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            IconTile(icon: "light.beacon.max.fill", tone: .red, size: 64)
            Text(L("pan.title")).font(.title())
            Text(L("pan.body")).foregroundStyle(Theme.fg2).multilineTextAlignment(.center).frame(maxWidth: 300)
            Label(L("pan.live"), systemImage: "location.fill").font(.subheadline).padding(14).frame(maxWidth: .infinity, alignment: .leading).pane()
            Spacer()
            Button(L("pan.stop")) { app.stopPanic() }.buttonStyle(.gyraLight)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((strobe ? Color(hex: 0x5A0618) : .black).ignoresSafeArea())
        .task {
            // Phare stroboscopique + écran qui clignote.
            while !Task.isCancelled {
                strobe.toggle()
                app.wheel.send(.light(strobe))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
}

// MARK: - Mode guidon

struct HandlebarView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let t = app.telemetry
        let live = app.isConnected && (!app.wheel.physicalConnection || (app.wheel.hasSample && !app.wheel.stale))
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                VStack {
                    Text(live ? nf(app.displaySpeed) : "—")
                        .font(.num(210, .medium, width: .compressed)).minimumScaleFactor(0.3).lineLimit(1)
                        .contentTransition(.numericText(value: app.displaySpeed))
                    CapLabel(live ? "km/h" : "Signal indisponible")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    Text(app.currentWheel.displayName).font(.headline)
                    if live {
                        RideMarginStrip()
                        HStack {
                            KV(label: L("st.battery"), value: app.livePercent.map { nf($0) } ?? "—", unit: "%")
                            KV(label: L("st.range"), value: app.liveRangeAvailable ? nf(app.rangeKm) : "—", unit: " km")
                            KV(label: L("st.temp"), value: nf(t.temperature), unit: "°")
                        }.minimumScaleFactor(0.65)
                    }
                    Text(L("hb.tap")).font(.caption).foregroundStyle(Theme.fg2)
                }.frame(maxWidth: .infinity)
            }
        }
        .padding(20)
        .background(Color.black.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture { app.overlay = nil }
        .safeAreaInset(edge: .bottom, spacing: 0) { RideHeadlight() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .persistentSystemOverlays(.hidden)
    }
}

// MARK: - Écran Contrôle (police)

struct PoliceView: View {
    @Environment(AppState.self) private var app
    @State private var sheen = false
    /// Luminosité d’avant : rendue en quittant l’écran (sinon le téléphone reste ébloui et vide sa batterie).
    @State private var brightnessBefore: CGFloat?
    var body: some View {
        let w = app.currentWheel
        ScrollView {
            VStack(spacing: 16) {
                HStack { Button { app.overlay = nil } label: { Label(L("close"), systemImage: "chevron.left") }; Spacer() }
                VStack(spacing: 12) {
                    CountryFlag(country: app.lockCountry)
                    Text(app.controllerLimitText).font(.title2.bold())
                    Label("Bridage non vérifié", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(clockString(ctx.date, seconds: true)).font(.system(size: 20, design: .monospaced))
                    }
                    Text("Ce relevé ne certifie pas la limitation du moteur.").font(.caption).foregroundStyle(Theme.fg2)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background {
                    ZStack {
                        Color(hex: 0x0F1218)
                        LinearGradient(colors: [.clear, Theme.cyan.opacity(0.13), Theme.red.opacity(0.12), .clear], startPoint: .leading, endPoint: .trailing)
                            .offset(x: sheen ? 200 : -200)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                }
                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.line2))
                GroupedList {
                    ListRow(icon: nil, title: L("cert.wheel"), value: w.displayName)
                    ListRow(icon: nil, title: L("cert.sn"), value: w.serial)
                    ListRow(icon: nil, title: L("pol.gpsNow"), value: "\(nf(app.location.gpsSpeedKmh ?? 0, 1)) km/h")
                    ListRow(icon: nil, title: L("cert.date"), value: app.currentLock.map { dateString($0.date, "d MMM yyyy") } ?? "—")
                    ListRow(icon: nil, title: L("cert.by"), value: app.currentLock.map { $0.owner.isEmpty ? L("cert.ownerAnon") : $0.owner } ?? "—")
                }
                Image(uiImage: Documents.qrImage(AccountService.verifyURL(serial: w.serial)))
                    .interpolation(.none).resizable().frame(width: 140, height: 140)
                    .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(18)
        }
        .background(Theme.ink.ignoresSafeArea())
        .onAppear {
            withAnimation(.linear(duration: 3.2).repeatForever(autoreverses: false)) { sheen = true }
            if brightnessBefore == nil { brightnessBefore = UIScreen.main.brightness }
            UIScreen.main.brightness = 1
        }
        .onDisappear {
            if let b = brightnessBefore { UIScreen.main.brightness = b }
            brightnessBefore = nil
        }
    }
}

// MARK: - Code atelier

struct PinPadView: View {
    @Environment(AppState.self) private var app
    @State private var code = ""
    @State private var shake = 0
    var body: some View {
        VStack(spacing: 18) {
            HStack { Button { app.overlay = nil } label: { Label(L("close"), systemImage: "chevron.left") }; Spacer() }
            IconTile(icon: "key.fill", tone: .red, size: 56)
            Text(L("ws.code")).font(.title(30))
            Text(L("ws.codeB")).font(.subheadline).foregroundStyle(Theme.fg2)
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { i in
                    Circle().strokeBorder(Theme.fg2, lineWidth: 1.5).background(Circle().fill(i < code.count ? Theme.fg : .clear)).frame(width: 14, height: 14)
                }
            }
            .modifier(Shake(shakes: CGFloat(shake)))
            Spacer()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"], id: \.self) { k in
                    if k.isEmpty { Color.clear.frame(height: 72) } else {
                        Button { press(k) } label: {
                            Text(k).font(.num(30, .medium)).frame(maxWidth: .infinity, minHeight: 72).background(Theme.pane2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(k == "⌫" ? L("ws.delete") : k)
                    }
                }
            }
        }
        .padding(24)
        .background(Theme.ink.ignoresSafeArea())
        .sensoryFeedback(.error, trigger: shake)
    }

    private func press(_ k: String) {
        if k == "⌫" { code = String(code.dropLast()); return }
        guard code.count < 4 else { return }
        code += k
        guard code.count == 4 else { return }
        if WorkshopLock.verify(code) {
            app.workshopUnlocked = true
            app.overlay = nil
            app.selectedTab = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { app.openWorkshop = true }
        } else {
            withAnimation(.default) { shake += 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { code = "" }
        }
    }
}

struct Shake: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat { get { shakes } set { shakes = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(shakes * .pi * 4), y: 0))
    }
}

// MARK: - Guide de démarrage

struct OnboardingView: View {
    @Environment(AppState.self) private var app
    @State private var step = 0
    var body: some View {
        VStack(spacing: 18) {
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { i in Capsule().fill(i == step ? Theme.fg : .white.opacity(0.2)).frame(width: i == step ? 22 : 7, height: 7) }
                }
                Spacer()
                Button(L("onb.skip")) { finish() }.font(.subheadline)
            }
            Spacer()
            art.frame(height: 260)
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Text(L("onb.t\(step + 1)")).font(.title())
                Text(L("onb.b\(step + 1)")).font(.body).foregroundStyle(Theme.fg2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(step < 3 ? L("onb.next") : L("onb.go")) {
                if step < 3 { withAnimation(.smooth) { step += 1 } } else { finish() }
            }
            .buttonStyle(.gyraPrimary)
        }
        .padding(26)
        .background(Theme.ink.ignoresSafeArea())
    }

    @ViewBuilder private var art: some View {
        switch step {
        case 0: VStack(spacing: 18) { BrandMark(size: 120); Wordmark(size: 64) }
        case 1:
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    PhaseAnimator([0.3, 1.0]) { s in
                        Circle().stroke(Theme.cyan.opacity(0.35 * (1.3 - s))).scaleEffect(s)
                    } animation: { _ in .easeOut(duration: 2.4).delay(Double(i) * 0.8) }
                }
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 64)).foregroundStyle(Theme.cyan)
            }
            .frame(width: 240, height: 240)
        case 2:
            ZStack {
                Circle().stroke(Theme.red.opacity(0.25), lineWidth: 10)
                Circle().trim(from: 0, to: 0.64).stroke(Theme.red, style: .init(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
                Text("SOS").font(.num(44, .bold, width: .expanded))
            }
            .frame(width: 200, height: 200)
        default:
            VStack(spacing: 10) { FlagBE(); Text("25").font(.num(90, .semibold, width: .compressed)); CapLabel("km/h") }
                .padding(30).pane(30)
        }
    }

    private func finish() {
        app.settings.onboardingDone = true
        app.overlay = nil
    }
}

// MARK: - Choix de la roue

struct WheelPickerSheet: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if !app.settings.knownWheels.isEmpty { Section(L("wh.known")) {
                    ForEach(app.settings.knownWheels) { w in
                        Button {
                            app.switchWheel(w.id); dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                WheelPhoto(wheel: w).frame(width: 54, height: 54)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(w.displayName).font(.headline)
                                    Text("\(w.brand.protocolName) · \(w.cells)S · \(nf(w.fullVoltage, 1)) V")
                                        .font(.caption).foregroundStyle(Theme.fg2)
                                }
                                Spacer()
                                if w.id == app.currentWheel.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok) }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } }
                Section(L("wh.found")) {
                    let candidates = app.wheel.discovered.filter { $0.likelyWheel }
                    if candidates.isEmpty {
                        Label(L("wh.searching"), systemImage: "antenna.radiowaves.left.and.right").foregroundStyle(Theme.fg3)
                    }
                    ForEach(candidates) { d in deviceButton(d) }
                    Button("Relancer la recherche Bluetooth") { app.wheel.beginPickerScan() }
                }
                Section("Autres appareils Bluetooth") {
                    Text("V8 ou V10 absente ? Vérifie aussi les appareils sans nom, identifiés par BLE et six caractères.").font(.caption)
                    ForEach(app.wheel.discovered.filter { !$0.likelyWheel }) { d in deviceButton(d) }
                }
                // Roue simulée : réservée à l’atelier (démonstrations en boutique).
                if app.workshopUnlocked || app.settings.demoMode { Section {
                    Toggle(L("wh.demo"), isOn: Binding(get: { app.settings.demoMode }, set: { on in
                        app.settings.demoMode = on
                        on ? app.wheel.startDemo() : app.wheel.stopDemo()
                    }))
                } footer: { Text(L("wh.note")) } }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ink2)
            .navigationTitle(L("wh.title"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { app.wheel.beginPickerScan() }
            .onDisappear { app.wheel.endPickerScan() }
            .onChange(of: phase) { _, value in
                if value == .background { app.wheel.endPickerScan() }
                if value == .active { app.wheel.beginPickerScan() }
            }
        }
    }

    private func deviceButton(_ d: WheelManager.Discovered) -> some View {
        let title = app.settings.knownWheels.first(where: { $0.id == d.id })?.model ?? d.name
        let signal = d.rssi == 127 ? "Signal inconnu" : "\(d.rssi) dBm"
        let detail = d.systemConnected ? "Déjà connecté à iOS" : signal
        return Button { app.wheel.connect(d); dismiss() } label: {
            ListRow(icon: "dot.radiowaves.left.and.right", tone: .cyan, title: title,
                    subtitle: "\(d.brand?.displayName ?? "BLE") · \(d.id.uuidString.prefix(6)) · \(detail)")
        }
        .buttonStyle(.plain)
    }
}

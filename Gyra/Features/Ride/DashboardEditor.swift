import SwiftUI

extension RideProfile {
    var title: String {
        switch self {
        case .sport: "Sport"
        case .trail: L("ridePlus.trail")
        case .distance: L("ridePlus.distance")
        default: L("prof.\(rawValue)")
        }
    }
}

struct RidePresetPicker: View {
    @Environment(AppState.self) private var app
    @State private var choice: RideProfile?
    var body: some View {
        Menu {
            ForEach(RideProfile.allCases, id: \.self) { mode in
                Button(mode.title) { choice = mode }.disabled(mode == app.settings.profile)
            }
        } label: {
            HStack {
                Label(L("ridePlus.profile"), systemImage: "slider.horizontal.3")
                Spacer()
                Text(app.settings.profile.title)
                Image(systemName: "chevron.up.chevron.down")
            }.font(.subheadline.bold()).padding(16).pane()
        }
        .confirmationDialog("Changer le profil local ?", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                            titleVisibility: .visible, presenting: choice) { mode in
            Button("Appliquer · " + mode.title) { app.applyProfile(mode) }
            Button("Annuler", role: .cancel) {}
        } message: { mode in
            let limits = app.currentWheel.profileWarnings?[mode.rawValue] ?? app.currentWheel.warnings ?? app.defaultWarnings
            let pwm = limits.effectivePWM(winter: app.settings.winterMode && app.telemetry.temperature < 5, rain: mode == .rain)
            Text("Alertes de base \(nf(limits.speed)) km/h · PWM \(nf(pwm)) %. Les paramètres du contrôleur restent inchangés.")
        }
    }
}

struct RideMarginStrip: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let t = app.telemetry
        let approx = app.wheel.profile == .inMotionV1
        if t.hasPWM(app.wheel.profile) {
            VStack(spacing: 7) {
                HStack {
                    Text("PWM \(approx ? "≈ " : "")\(nf(t.pwm)) %")
                    Spacer()
                    Text("Marge \(approx ? "≈ " : "")\(nf(t.margin)) %")
                }.font(.subheadline.bold()).monospacedDigit()
                ProgressView(value: min(100, max(0, t.pwm)), total: 100)
                    .tint(approx ? Theme.fg2 : Theme.margin(t.margin))
                if approx { Text("Estimation à partir du courant · PWM non transmis").font(.caption2).foregroundStyle(Theme.fg2) }
            }.padding(.horizontal, 12)
        } else { Text(L("ridePlus.pwm")).font(.caption).foregroundStyle(Theme.fg2) }
    }
}

struct DashboardEditor: View {
    @Environment(AppState.self) private var app
    @AppStorage("gyra.autoNight") private var autoNight = true
    @AppStorage("gyra.quickHorn") private var quickHorn = true
    @AppStorage("gyra.quickCockpit") private var quickCockpit = true
    @AppStorage("gyra.quickWheel") private var quickWheel = true
    @AppStorage("gyra.quickWeather") private var quickWeather = true
    @AppStorage("gyra.haptic") private var haptic = "warning"
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gyra.dashboardTheme") private var theme = "standard"
    @AppStorage("gyra.dashboardFields") private var fields = "0,1,2,3,4,5"
    @AppStorage("gyra.autoCockpit") private var automatic = false
    private let names = [L("ridePlus.battery"), L("ridePlus.range"), L("ridePlus.temperature"),
                         L("ridePlus.power"), L("ridePlus.voltage"), "Distance", "PWM", L("ridePlus.usage"),
                         "Courant", "Consommation moyenne", "Énergie récupérée", "Énergie nette",
                         "Vitesse GPS", "Écart des cellules", "Température BMS", "Signal Bluetooth",
                         "Batterie à destination", "Marge PWM", "Cadence Bluetooth", "Vitesse moyenne"]
    private func store(_ ids: [Int]) {
        let raw = ids.map { String($0) }.joined(separator: ",")
        if app.currentWheel.dashboardFields != nil { app.setDashboardFields(raw) }
        else { fields = raw }
    }
    var body: some View {
        let ids = DashboardLayout.parse(app.currentWheel.dashboardFields ?? fields)
        NavigationStack {
            List {
                Section(L("ridePlus.display")) {
                    Picker("Style", selection: $theme) {
                        Text(L("ridePlus.classic")).tag("standard")
                        Text("OLED").tag("oled")
                        Text("Sport").tag("sport")
                        Text("Minimal").tag("minimal")
                    }
                    Toggle(L("ridePlus.autoFull"), isOn: $automatic)
                }
                Section(L("ridePlus.dashboard.quick")) {
                    Toggle(L("ridePlus.autoNight"), isOn: $autoNight)
                    Toggle(L("ridePlus.full"), isOn: $quickCockpit)
                    Toggle(L("ridePlus.horn"), isOn: $quickHorn)
                    Toggle(L("ridePlus.controls"), isOn: $quickWheel)
                    Toggle(L("ridePlus.weather"), isOn: $quickWeather)
                }
                Section(L("ridePlus.haptic")) {
                    Picker("Signal", selection: $haptic) {
                        Text(L("ridePlus.none")).tag("off")
                        Text(L("ridePlus.weak")).tag("light")
                        Text(L("ridePlus.warning")).tag("warning")
                        Text(L("ridePlus.strong")).tag("strong")
                    }
                    Button(L("ridePlus.test")) { app.pulse() }
                    AlertPulsePicker(title: "Vitesse", category: "speed")
                    AlertPulsePicker(title: "Marge PWM", category: "pwm")
                    AlertPulsePicker(title: "Autres seuils et antivol", category: "threshold")
                }
                Section("Disposition du compteur") {
                    if app.hasWheel && !app.settings.demoMode {
                        Toggle("Propre à \(app.currentWheel.displayName)", isOn: Binding(
                            get: { app.currentWheel.dashboardFields != nil },
                            set: { app.setDashboardFields($0 ? fields : nil) }))
                        Text(app.currentWheel.dashboardFields == nil ? "Les changements s’appliquent aux roues sans disposition personnelle." : "Désactiver cette option rétablit la disposition commune.").font(.caption)
                    }
                    Menu("Appliquer un préréglage") {
                        Button("Conduite") { store(DashboardLayout.standard) }
                        Button("Autonomie") { store(DashboardLayout.endurance) }
                        Button("Diagnostic") { store(DashboardLayout.diagnostic) }
                    }
                }
                Section(L("ridePlus.fields")) {
                    ForEach(ids, id: \.self) { i in Text(names[i]) }
                        .onMove { from, to in var next = ids; next.move(fromOffsets: from, toOffset: to); store(next) }
                        .onDelete { offsets in var next = ids; next.remove(atOffsets: offsets); if !next.isEmpty { store(next) } }
                }
                Section(L("ridePlus.add")) {
                    ForEach(names.indices.filter { !ids.contains($0) }, id: \.self) { i in
                        Button { store(ids + [i]) } label: { Label(names[i], systemImage: "plus.circle") }
                    }
                }
                TripPreferences()
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L("ridePlus.dash"))
            .toolbar { Button(L("ridePlus.finish")) { dismiss() } }
        }
    }
}

struct TripPreferences: View {
    @AppStorage("gyra.minimumTrip") private var minimum = 200.0
    var body: some View {
        Picker(L("ridePlus.minimum"), selection: $minimum) {
            ForEach([0.0, 50, 100, 200, 500, 1000], id: \.self) { value in
                Text(value == 0 ? L("ridePlus.all") : "\(Int(value)) m").tag(value)
            }
        }
    }
}

private struct AlertPulsePicker: View {
    @Environment(AppState.self) private var app
    let title: String
    let category: String
    @AppStorage private var style: String
    init(title: String, category: String) {
        self.title = title
        self.category = category
        _style = AppStorage(wrappedValue: "default", "gyra.haptic." + category)
    }
    var body: some View {
        Picker(title, selection: $style) {
            Text("Signal général").tag("default")
            Text(L("ridePlus.none")).tag("off")
            Text(L("ridePlus.weak")).tag("light")
            Text(L("ridePlus.warning")).tag("warning")
            Text(L("ridePlus.strong")).tag("strong")
        }.onChange(of: style) { _, _ in app.pulse(category) }
    }
}

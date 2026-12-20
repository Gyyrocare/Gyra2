import SwiftUI

/// Vraie vitesse : facteur entre la vitesse GPS et la vitesse annoncée par la roue.
/// Disponible pour tous (Garage) et dans le menu atelier. Tant que la roue est bridée définitivement,
/// seul l’atelier peut le changer (le facteur sert aussi à régler le bridage).
enum TrueSpeed {
    static var enabled: Bool {
        get { SharedStore.defaults.object(forKey: "gyra.trueSpeed") as? Bool ?? true }
        set { SharedStore.defaults.set(newValue, forKey: "gyra.trueSpeed") }
    }
}

struct GpsCalibrationCard: View {
    var workshop = false
    @Environment(AppState.self) private var app
    @State private var calRunning = false
    @State private var calCount = 0
    @State private var calWheel: Double = 0
    @State private var calGPS: Double?
    @State private var showTrue = TrueSpeed.enabled

    private var locked: Bool { !workshop && app.isLocked }

    var body: some View {
        let f = app.settings.workshop.gpsCalibration
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(L("ws.cal")).font(.headline); Spacer(); Text("×\(nf(f, 3))").font(.num(18)) }
            Text(L(workshop ? "ws.calLead" : "cal.lead")).font(.subheadline).foregroundStyle(Theme.fg2)
            if !workshop {
                Toggle(L("cal.show"), isOn: $showTrue)
                    .font(.subheadline)
                    .onChange(of: showTrue) { _, v in TrueSpeed.enabled = v }
                if f != 1 {
                    Text(L("cal.example", ["w": "30", "r": nf(30 * f, 1)])).font(.caption).foregroundStyle(Theme.fg3)
                }
            }
            if locked {
                Label(L("cal.locked"), systemImage: "lock.fill").font(.caption).foregroundStyle(Theme.warn)
            } else {
                if calRunning {
                    // Lecture en direct : on voit tout de suite si la roue et le GPS répondent.
                    HStack(spacing: 18) {
                        VStack(alignment: .leading) { CapLabel(L("ws.calWheel")); Text(nf(calWheel, 1)).font(.num(22)) }
                        VStack(alignment: .leading) { CapLabel("GPS"); Text(calGPS.map { nf($0, 1) } ?? "—").font(.num(22)) }
                        Spacer()
                        VStack(alignment: .trailing) { CapLabel(L("ws.calPts")); Text("\(calCount)/40").font(.num(22)) }
                    }
                    Meter(value: Double(calCount) / 40, color: Theme.cyan)
                    Text(calHint).font(.caption).foregroundStyle(Theme.fg2)
                }
                HStack {
                    Button(calRunning ? L("ws.calRunning", ["n": calCount]) : L("ws.calStart")) { calibrate() }
                        .buttonStyle(.gyraSecondary).disabled(calRunning || !app.isConnected)
                    if !calRunning, f != 1 {
                        Button(L("ws.calReset")) {
                            app.settings.workshop.gpsCalibration = 1
                            app.toast(.ok, "arrow.counterclockwise", L("ws.calResetDone"))
                        }
                        .buttonStyle(.gyraSecondary)
                    }
                }
                if !app.isConnected { Text(L("ws.calNeedWheel")).font(.caption).foregroundStyle(Theme.warn) }
            }
            if workshop {
                Text("Correction de l’affichage dans Gyra uniquement.").font(.caption).foregroundStyle(Theme.fg3)
            }
        }
        .padding(16).pane()
    }

    /// Compare la vitesse roue et GPS pendant 30 s de croisière (> 15 km/h, GPS précis).
    private var calHint: String {
        if calWheel <= 15 { return L("ws.calFaster") }
        if calGPS == nil { return L("ws.calNoGps") }
        return L("ws.calSteady")
    }

    /// Calibrage : compare la vitesse de la roue à la vitesse Doppler du GPS (bien plus précise que la position).
    /// Seuls les points fiables comptent : roue connectée au-dessus de 15 km/h, vitesse stable (pas d’accélération),
    /// fix GPS récent et précis (vitesse à ±1,5 m/s, position à ±20 m), un point par mesure GPS.
    /// Résultat : médiane, puis moyenne des points proches de la médiane (les valeurs aberrantes sont écartées).
    private func calibrate() {
        calRunning = true
        calCount = 0
        Task {
            var ratios: [Double] = []
            var lastFix: Date?
            var previous: Double?
            let deadline = Date().addingTimeInterval(150)
            while Date() < deadline, ratios.count < 40, app.isConnected {
                try? await Task.sleep(for: .milliseconds(250))
                let w = app.telemetry.speed
                let prev = previous
                previous = w
                calWheel = w
                calGPS = app.location.gpsSpeedKmh
                guard w > 15, let p = prev, abs(w - p) < 1.0,
                      let l = app.location.location, l.timestamp != lastFix,
                      Date().timeIntervalSince(l.timestamp) < 1.5,
                      l.speed > 0, l.speedAccuracy >= 0, l.speedAccuracy < 1.5,
                      l.horizontalAccuracy >= 0, l.horizontalAccuracy < 20 else { continue }
                lastFix = l.timestamp
                let r = l.speed * 3.6 / w
                guard r > 0.7, r < 1.4 else { continue }
                ratios.append(r)
                calCount = ratios.count
            }
            calRunning = false
            guard ratios.count >= 15 else {
                app.toast(.warn, "location.slash", L("ws.calFail"))
                return
            }
            let sorted = ratios.sorted()
            let median = sorted[sorted.count / 2]
            let kept = sorted.filter { abs($0 - median) < 0.04 }
            let f = (kept.reduce(0, +) / Double(max(1, kept.count)) * 1000).rounded() / 1000
            guard f >= 0.85, f <= 1.15 else {
                app.toast(.warn, "exclamationmark.triangle.fill", L("ws.calOdd", ["f": nf(f, 3)]), L("ws.calOddB"))
                return
            }
            app.settings.workshop.gpsCalibration = f
            app.toast(.ok, "location.fill", L("ws.calDone", ["f": nf(f, 3)]),
                      "Correction enregistrée dans Gyra uniquement.")
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

struct ControllerReadings {
    let telemetry: Telemetry
    let profile: BLEProfile?
    let legacySettings: InMotionV1Settings?
    let p6Settings: P6Settings?
    let vSettings: InMotionVSettings?

    func rows(archive: Bool = false) -> [(String, String)] {
        let t = telemetry
        func fresh(_ stamp: Date, _ span: Double) -> Bool {
            archive || (0...span).contains(Date().timeIntervalSince(stamp))
        }
        let model = t.controllerModel ?? legacySettings?.model ?? (p6Settings != nil ? "P6" : "Non identifié")
        let version = legacySettings?.firmware ?? t.firmwareVersion ?? t.firmwareCode.map { String($0) } ?? "Non reçu"
        var rows = [("Modèle", model), ("Firmware", version)]
        if let profile = self.profile { rows.append(("Protocole", profile.rawValue)) }
        if let state = t.ksHeadlight, fresh(state.received, 3) {
            rows.append(("Phare", state.mode.title))
            rows.append(("Annonces vocales", state.voiceByte == 0 ? "Activées" : "Désactivées"))
        } else if let light = t.lightOn, self.profile == .inMotionV2 {
            rows.append(("Phare", light ? "Allumé" : "Éteint"))
        }
        for kind in KSDecoration.allCases {
            if let state = t.decorations[kind], fresh(state.received, 30) {
                rows.append((kind.rawValue, state.enabled ? "Actif" : "Inactif"))
            }
            if let mode = t.decorationModes[kind], fresh(mode.received, 30) {
                rows.append(("Mode " + kind.rawValue, kind.label(mode.mode)))
            }
        }
        if let palette = t.ledPalette, fresh(palette.received, 30) {
            rows.append(("Palette", palette.colors.map { String(format: "#%06X", $0) }.joined(separator: " ")))
        }
        if let level = t.headlightBrightness, let read = t.brightnessReceived, fresh(read, 30) {
            rows.append(("Luminosité du phare", "\(level) %"))
        }
        if !t.speedAlarms.isEmpty {
            rows.append(("Alarmes de vitesse", t.speedAlarms.map { String($0) }.joined(separator: " / ") + " km/h"))
        }
        if let alarm = t.controllerSpeedAlarm {
            rows.append(("Alarme de vitesse", "\(nf(alarm, 1)) km/h"))
        }
        if let bg = t.begodeSettings, fresh(bg.received, 15) {
            rows.append(("Type Begode", String(bg.deviceType)))
            rows.append(("Unité de l’écran", bg.displayMiles ? "mph" : "km/h"))
            if let alarms = bg.alarmDescription { rows.append(("Alarmes de la roue", alarms)) }
            if let value = bg.tiltLevel { rows.append(("Seuil d’inclinaison", ["Bas", "Moyen", "Haut"][value])) }
            if let value = bg.ambientMode { rows.append(("Mode LED", String(value))) }
            if let value = bg.tiltbackSpeed { rows.append(("Relèvement des pédales", value == 100 ? "Désactivé" : "\(value) km/h")) }
            if let value = bg.lightMode { rows.append(("Phare", value == 0 ? "Éteint" : "Mode \(value)")) }
        }
        if let mode = t.pedals, t.begodeSettings.map({ fresh($0.received, 15) }) ?? true {
            rows.append(("Mode des pédales", L("ped.\(mode.rawValue)")))
        }
        if let level = t.leaperKimRideLevel { rows.append(("Mode de conduite", "\(level) / 100")) }
        if let hot = t.leaperKimBatteryHot { rows.append(("État thermique de la batterie", hot ? "Élevé" : "Normal")) }
        if let limit = t.reportedLimit {
            rows.append(("Limite signalée", "\(nf(limit, 1)) km/h"))
        }
        if let s = t.veteranSettings, fresh(s.received, 15) {
            if let light = s.light { rows.append(("Phare", light ? "Allumé" : "Éteint")) }
            if let level = s.beeper { rows.append(("Volume des bips", "\(level) %")) }
            if let level = s.brightness { rows.append(("Rétroéclairage", "\(level) %")) }
            if let low = s.nosfetLowSpeed { rows.append(("Mode basse vitesse", low ? "Actif" : "Inactif")) }
            if let low = s.veteranLowBattery { rows.append(("Mode batterie faible", low ? "Actif" : "Inactif")) }
            if let correction = s.voltageCorrectionPercent {
                rows.append(("Correction de tension", nf(correction, 1) + " %"))
            }
            if let active = s.highSpeedMode { rows.append(("Mode haute vitesse", active ? "Actif" : "Inactif")) }
            if let active = s.transport { rows.append(("Transport", active ? "Actif" : "Inactif")) }
            if let pwm = s.pwmThreshold {
                rows.append(("Seuil PWM", "\(pwm) %"))
                rows.append(("Marge correspondante", "\(100 - pwm) %"))
            }
            if let speed = s.stopSpeedKmh { rows.append(("Seuil de vitesse", "\(speed) km/h")) }
            if let limit = s.chargeLimitV { rows.append(("Limite de charge", nf(limit, 1) + " V")) }
            if let alarm = s.brakeAlarmPercent { rows.append(("Alarme de surtension au freinage", "\(alarm) %")) }
            if let level = s.sensitivity { rows.append((s.continuousHardness == nil ? "Sensibilité des pédales" : "Dureté des pédales", "\(level) %")) }
            if let level = s.dip { rows.append((self.profile == .veteran ? "Réduction à l’accélération" : "Compensation des pédales", "\(level) %")) }
            if let level = s.assist { rows.append(("Assistance dynamique", "\(level) %")) }
        }
        if let date = t.lateralReceived, fresh(date, 15), let angle = t.lateralCutoff {
            rows.append(("Coupure latérale", "\(angle)°"))
        }
        if let date = t.tiltReceived, fresh(date, 15), let angle = t.pedalTiltDegrees {
            rows.append(("Inclinaison des pédales", "\(nf(angle, 2))°"))
        }
        if let s = legacySettings, fresh(s.received, 15) {
            rows.append(("Inclinaison des pédales", "\(nf(s.pedalAngle, 2))°"))
            rows.append(("Phare", s.headlight ? "Allumé" : "Éteint"))
            if let level = s.pedalSensitivity { rows.append(("Sensibilité des pédales", "\(level) %")) }
            if let level = s.volume { rows.append(("Volume", "\(level) %")) }
            if let leds = s.leds { rows.append(("LED", leds ? "Actives" : "Inactives")) }
            if let handle = s.handleButton { rows.append(("Poignée", handle ? "Active" : "Inactive")) }
            if let mode = s.ridingMode { rows.append(("Mode de conduite reçu", String(mode))) }
            rows.append(("Tilt-back", "\(nf(s.tiltback, 2)) km/h"))
        }
        if let s = p6Settings, fresh(s.received, 15) {
            rows.append(("Inclinaison des pédales", "\(nf(s.pedalAngle, 2))°"))
            if let level = s.pedals.sensitivity { rows.append(("Sensibilité des pédales", "\(level) %")) }
            if let level = s.volume { rows.append(("Volume", "\(level) %")) }
            rows.append(("Feux de jour", s.daytime ? "Actifs" : "Inactifs"))
            rows.append(("Feu arrière fixe", s.tail ? "Actif" : "Inactif"))
            if let indicators = s.indicators { rows.append(("Clignotants", String(indicators))) }
            rows.append(("Alarme de vitesse P6", nf(s.alarm, 2) + " km/h"))
            if let level = s.logo { rows.append(("Logo", "\(level) %")) }
            if let threshold = s.dynamicPWM { rows.append(("PWM du tilt-back dynamique", "\(nf(threshold, 1)) %")) }
            if let threshold = s.pwmAlarm1 { rows.append(("Alarme PWM 1", "\(nf(threshold, 1)) %")) }
            if let threshold = s.pwmAlarm2 { rows.append(("Alarme PWM 2", "\(nf(threshold, 1)) %")) }
            if let limit = s.tiltback { rows.append(("Tilt-back", "\(nf(limit, 2)) km/h")) }
            rows.append(("Poignée", s.handleButton ? "Active" : "Inactive"))
            rows.append(("Son moteur", s.motorSound ? "Actif" : "Inactif"))
            rows.append(("Mode transport", s.transport ? "Actif" : "Inactif"))
            rows.append(("Réglage séparé", s.split ? "Actif" : "Inactif"))
            if s.split && s.acceleration <= 100 && s.braking <= 100 {
                rows.append(("Accélération", "\(s.acceleration) %"))
                rows.append(("Freinage", "\(s.braking) %"))
            }
        }
        if let s = vSettings, fresh(s.received, 15) {
            if let level = s.volume { rows.append(("Volume", String(level) + " %")) }
            if let day = s.daytime { rows.append(("Feux de jour", day ? "Actifs" : "Inactifs")) }
            if let angle = s.pedalAngle { rows.append(("Inclinaison des pédales", "\(nf(angle, 2))°")) }
            if let level = s.pedals.sensitivity { rows.append(("Sensibilité des pédales", "\(level) %")) }
            if let limit = s.tiltback { rows.append(("Tilt-back", "\(nf(limit, 2)) km/h")) }
            if let alarm = s.speedAlarm { rows.append(("Alarme de vitesse InMotion", "\(nf(alarm, 2)) km/h")) }
        }
        return rows
    }
}

extension BLERecording.Reading {
    var settingsReport: String? {
        var lines: [String] = []
        if let match = tiltEvidence {
            let from = nf(Double(match.originalHundredths) / 100, 2)
            let to = nf(Double(match.targetTenths) / 10, 1)
            lines.append("Firmware \(match.firmware) · \(from)° → \(to)° · deux lectures concordantes en \(match.delayMS) ms.")
        } else if tiltWriteSeen && observations.isEmpty {
            lines.append("Inclinaison non vérifiée. Il faut une seule écriture encadrée de lectures à l’arrêt sur le même firmware.")
        }
        if !observations.isEmpty {
            let count = observations.filter { $0.delayMS != nil }.count
            lines.append("Réglages reconnus · \(count)/\(observations.count) suivis d’une valeur concordante")
            if observations.count > 8 { lines.append("Huit dernières commandes") }
            for item in observations.suffix(8) {
                let detail = item.delayMS.map { "valeur relue après \($0) ms" } ?? "retour non vérifié"
                lines.append(item.title + " · " + detail)
            }
        }
        if profile == .vesc || profile == .ninebotLegacy {
            return "Télémétrie seule. Gyra ne vérifie pas les écritures de réglages de ce protocole."
        }
        if lines.isEmpty { return "Aucune commande de réglage reconnue dans cet extrait." }
        lines.append("Analyse hors ligne. Aucune commande envoyée ni débloquée.")
        return lines.joined(separator: "\n")
    }
}

/// Read only. No reference to WheelManager or the active peripheral.
struct CaptureComparison: View {
    private struct Sample {
        let title: String
        let rows: [(String, String)]
        let reference: ControllerReference?
        let quality: String
        let name: String
        let cells: Int
        init(recording: BLERecording, reading: BLERecording.Reading, title: String) throws {
            guard reading.telemetry.sampleReceived, reading.stats.decoded > 0 else { throw BLERecording.Failure.invalid }
            self.title = title
            name = recording.name
            cells = recording.cells
            let fields = ControllerReadings(telemetry: reading.telemetry, profile: reading.profile, legacySettings: reading.legacy,
                                      p6Settings: reading.p6, vSettings: reading.modern).rows(archive: true)
            rows = fields
            reference = ControllerReference(rows: fields)
            let report = reading.settingsReport.map { "\n" + $0 } ?? ""
            quality = "\(reading.stats.decoded) décodées · \(reading.stats.rejected) rejetées · \(reading.stats.checksumErrors) erreurs de contrôle" + report
        }
    }

    @State private var before: Sample?
    @State private var after: Sample?
    @State private var importing = false
    @State private var second = false
    @State private var busy = false
    @State private var errorText = ""

    private var comparison: [String] {
        guard let before, let after else { return [] }
        guard !before.name.isEmpty, before.name == after.name, before.cells == after.cells else {
            return ["Nom Bluetooth ou configuration de batterie différents. Comparaison suspendue."]
        }
        guard let a = before.reference, let b = after.reference, a.knownFirmware,
              let diff = a.compare(with: b) else {
            return ["Modèle, firmware ou protocole différent ou incomplet. Les deux relevés restent consultables séparément."]
        }
        let missing = a.values.keys.filter { b.values[$0] == nil }.sorted()
        let added = b.values.keys.filter { a.values[$0] == nil }.sorted()
        var lines = ["\(a.model) · \(a.firmware) · \(a.profile)",
                     "\(diff.common) valeurs communes · \(diff.changes.count) différences"]
        lines += diff.changes
        lines += missing.map { "Absent du second relevé · " + $0 }
        lines += added.map { "Nouveau dans le second relevé · " + $0 }
        return lines
    }

    @ViewBuilder private func section(_ title: String, sample: Sample?, isSecond: Bool) -> some View {
        Section(title) {
            Button(sample?.title ?? "Choisir un fichier JSON") {
                second = isSecond
                importing = true
            }.disabled(busy)
            if let sample {
                Text(sample.quality).font(.caption)
                DisclosureGroup("Dernières valeurs reçues") {
                    ForEach(sample.rows.indices, id: \.self) { i in
                        LabeledContent(sample.rows[i].0, value: sample.rows[i].1)
                    }
                }
            }
        }
    }

    var body: some View {
        List {
            Text("Sélectionne deux captures de la même roue. Le nom Bluetooth ne garantit pas son identité. Les valeurs sont les dernières reçues dans chaque fichier, sans garantie de simultanéité. Aucune commande ne sera envoyée.").font(.caption)
            section("Avant", sample: before, isSecond: false)
            section("Après", sample: after, isSecond: true)
            if busy { ProgressView() }
            if !errorText.isEmpty { Text(errorText).foregroundStyle(Theme.warn) }
            if !comparison.isEmpty {
                Section("Comparaison locale") {
                    ForEach(comparison, id: \.self) { line in Text(line) }
                    ShareLink(item: comparison.joined(separator: "\n")) { Label("Partager le bilan", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Comparer les captures")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            errorText = ""
            busy = true
            let target = second
            if target { after = nil } else { before = nil }
            Task {
                defer { busy = false }
                do {
                    let (recording, reading) = try await Task.detached(priority: .userInitiated) {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: 4_000_001) ?? Data()
                        guard data.count <= 4_000_000 else { throw BLERecording.Failure.invalid }
                        let recording = try JSONDecoder().decode(BLERecording.self, from: data)
                        return (recording, try recording.inspect())
                    }.value
                    let sample = try Sample(recording: recording, reading: reading, title: url.lastPathComponent)
                    if target { after = sample } else { before = sample }
                } catch { errorText = "Capture illisible, trop volumineuse (4 Mo maximum) ou sans télémétrie exploitable." }
            }
        }
    }
}

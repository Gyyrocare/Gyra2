import Foundation
import Observation
import SwiftUI

/// Journal de mesures décodées, indépendant des trajets et des captures BLE brutes.
@MainActor @Observable
final class RideJournal {
    private(set) var active: URL?
    private(set) var count = 0
    private(set) var files: [URL] = []
    private(set) var issue: String?
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var wheelID: UUID?
    @ObservationIgnored private var pending = Data()
    @ObservationIgnored private var handle: FileHandle?
    @ObservationIgnored private var chargeOnly = false
    @ObservationIgnored private var suppressed = false
    @ObservationIgnored private var chargeStart: Date?
    @ObservationIgnored private var lastCharge: Date?
    @ObservationIgnored private let writer = DispatchQueue(label: "gyra.csv", qos: .utility)
    private let folder = URL.applicationSupportDirectory.appendingPathComponent("RideLogs", isDirectory: true)


    func refresh() {
        let paths = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files = paths.filter { $0.pathExtension == "csv" && $0 != active }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func connected(_ id: UUID) {
        stop()
        suppressed = false
        wheelID = id
        if UserDefaults.standard.integer(forKey: "log.mode") == 1 { start(id) }
    }

    func start(_ id: UUID, charging: Bool = false) {
        guard active == nil else { return }
        issue = nil
        refresh()
        guard files.count < 50 else {
            issue = "Limite de 50 journaux atteinte. Exporte puis supprime les fichiers inutiles."
            suppressed = true
            return
        }
        let name = "\(Int(Date().timeIntervalSince1970))_\(charging ? "charge" : "roue")_\(UUID().uuidString).csv"
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var directory = folder
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            try Data(JournalRow.header.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            let file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            handle = file
            wheelID = id
            count = 0
            active = url
            chargeOnly = charging
            suppressed = false
            last = nil
        } catch {
            issue = "Création du journal impossible. Vérifie le stockage disponible."
            suppressed = true
        }
    }

    func sample(_ t: Telemetry, wheel: KnownWheel, profile: BLEProfile?, percent: Double?, range: Double?, series: Int?) {
        guard wheel.id == wheelID, !suppressed else { return }
        let now = t.timestamp
        let available = t.hasCurrent(profile)
        let charging = available && !t.currentEstimated && t.isCharging
        if charging {
            if let previous = lastCharge, now.timeIntervalSince(previous) > 5 { chargeStart = nil }
            if chargeStart == nil { chargeStart = now }
            lastCharge = now
            if active == nil, UserDefaults.standard.integer(forKey: "log.mode") == 2,
               let startTime = chargeStart, now.timeIntervalSince(startTime) >= 5 {
                start(wheel.id, charging: true)
            }
        } else {
            chargeStart = nil
            if chargeOnly, let previous = lastCharge, now.timeIntervalSince(previous) >= 30 { stop(); return }
        }
        guard active != nil, t.voltage > 0 || profile == .gotway else { return }
        let interval = UserDefaults.standard.double(forKey: "log.interval")
        let delay = [0.2, 1, 5, 10].contains(interval) ? interval : 1
        if let last, now.timeIntervalSince(last) < delay { return }
        last = now
        let line = JournalRow.encode(t, wheel: wheel, profile: profile, percent: percent, range: range, series: series)
        pending.append(contentsOf: (line + "\n").utf8)
        count += 1
        if count == 1 || count % 5 == 0 || pending.count >= 4096 || delay >= 1 { flush() }
        if count >= 100000 {
            stop(manual: true)
            issue = "Journal terminé à 100 000 mesures. Tu peux en ouvrir un nouveau."
        }
    }

    private func flush() {
        guard let file = handle, let url = active, !pending.isEmpty else { return }
        let data = pending
        pending = Data()
        writer.async { [weak self] in
            do { try file.write(contentsOf: data) }
            catch {
                Task { @MainActor in
                    guard let self else { return }
                    if self.active == url { self.stop(manual: true) }
                    self.issue = "Écriture interrompue. Le fichier peut être incomplet."
                }
            }
        }
    }

    func stop(manual: Bool = false) {
        suppressed = manual
        chargeStart = nil
        lastCharge = nil
        chargeOnly = false
        guard let file = handle else { return }
        flush()
        do { try writer.sync { try file.close() } }
        catch { issue = "Fermeture du journal impossible. Vérifie le fichier." }
        handle = nil
        active = nil
        refresh()
    }

    func remove(_ url: URL) {
        guard files.contains(url), url != active else { return }
        do { try FileManager.default.removeItem(at: url); refresh() }
        catch { issue = "Suppression impossible." }
    }
}

struct JournalView: View {
    @Environment(AppState.self) private var app
    @AppStorage("log.mode") private var mode = 0
    @AppStorage("log.interval") private var interval = 1.0
    @State private var removing: URL?
    var body: some View {
        let log = app.journal
        List {
            Section("Enregistrement CSV") {
                Picker("Démarrage", selection: $mode) {
                    Text("Manuel").tag(0)
                    Text("À la connexion").tag(1)
                    Text("En charge").tag(2)
                }
                Picker("Intervalle minimal", selection: $interval) {
                    ForEach([0.2, 1, 5, 10], id: \.self) { d in Text(nf(d, 1) + " s").tag(d) }
                }
                if log.active != nil {
                    Label("\(log.count) mesures", systemImage: "record.circle").foregroundStyle(Theme.warn)
                    Button("Terminer le journal") { log.stop(manual: true) }
                } else {
                    Button("Démarrer maintenant") { log.start(app.currentWheel.id) }
                        .disabled(!app.wheel.physicalConnection || app.wheel.deviceID != app.currentWheel.id)
                }
                if let issue = log.issue { Text(issue).foregroundStyle(Theme.warn) }
                Text("Le journal reste indépendant de la pause du trajet. Il conserve les horaires et les mesures sans coordonnées ni identifiant Bluetooth. La déconnexion ferme le fichier.").font(.footnote)
                Text("Le mode charge attend 5 s de courant de charge mesuré et se termine après 30 s sans charge. Un arrêt manuel suspend le démarrage automatique jusqu’à la prochaine connexion.").font(.footnote)
            }
            Section("Fichiers sur cet iPhone · \(log.files.count)/50") {
                ForEach(log.files, id: \.self) { url in
                    let stamp = Double(String(url.lastPathComponent.prefix(while: { $0.isNumber }))) ?? 0
                    let date = Date(timeIntervalSince1970: stamp)
                    VStack(alignment: .leading) {
                        Text(date.formatted()).bold()
                        Text(url.lastPathComponent.contains("_charge_") ? "Charge" : "Télémétrie").font(.caption)
                        ShareLink(item: url) { Label("Partager le CSV", systemImage: "square.and.arrow.up") }
                    }.swipeActions { Button("Supprimer", role: .destructive) { removing = url } }
                }
                Text("100 000 mesures maximum par fichier. Les journaux ne sont pas inclus dans les sauvegardes.").font(.caption)
            }
        }
        .navigationTitle("Journal de roue")
        .onAppear { log.refresh() }
        .confirmationDialog("Supprimer ce fichier CSV ?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Supprimer", role: .destructive) { if let url = removing { log.remove(url) } }
        }
    }
}

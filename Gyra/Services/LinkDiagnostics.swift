import SwiftUI
import Observation

@MainActor @Observable
final class LinkDiagnostics {
    private(set) var version = 0
    @ObservationIgnored private var current: UUID?
    @ObservationIgnored private var profile: String?
    @ObservationIgnored private var transitions = LinkTransitions(start: .now)
    @ObservationIgnored private var last: Telemetry?
    @ObservationIgnored private var lastSignal: Int?
    @ObservationIgnored private var interruptedWheel: UUID?
    @ObservationIgnored private var interruptedAt: Date?
    @ObservationIgnored private var history: [LinkObservation] = []

    private func key(_ id: UUID) -> String { "gyra.ble.history." + id.uuidString }

    func entries(_ id: UUID) -> [LinkObservation] {
        _ = version
        if current == id { return history }
        guard let data = UserDefaults.standard.data(forKey: key(id)) else { return [] }
        return (try? JSONDecoder().decode([LinkObservation].self, from: data)) ?? []
    }

    func erase(_ id: UUID) {
        UserDefaults.standard.removeObject(forKey: key(id))
        if current == id { history = [] }
        version += 1
    }

    private func add(_ kind: LinkObservation.Kind, at date: Date, stats: DecoderStats, seconds: Double? = nil) {
        guard let current else { return }
        let event = LinkObservation(id: UUID(), time: date, kind: kind, code: kind == .fault ? last?.errorCode : nil,
                                    seconds: seconds, profile: profile, decoded: stats.decoded, rejected: stats.rejected,
                                    checksumErrors: stats.checksumErrors, signalDBm: lastSignal, voltage: last.flatMap { $0.voltage > 0 ? $0.voltage : nil }, speed: last?.speed)
        history.insert(event, at: 0)
        if history.count > 150 { history.removeLast() }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: key(current))
        }
        version += 1
    }

    func begin(_ id: UUID, profile: BLEProfile?) {
        history = entries(id)
        current = id
        self.profile = profile?.rawValue
        last = nil
        lastSignal = nil
        let now = Date()
        transitions = LinkTransitions(start: now)
        if interruptedWheel != id { interruptedWheel = nil; interruptedAt = nil }
        add(.connected, at: now, stats: DecoderStats())
    }

    func silence(at date: Date, stats: DecoderStats) -> Bool {
        guard current != nil, transitions.check(at: date) else { return false }
        add(.silence, at: date, stats: stats)
        return true
    }

    func sample(_ t: Telemetry, stats: DecoderStats, signal: Int?) -> Bool {
        guard let current else { return false }
        last = t
        lastSignal = signal
        var restored = false
        for (kind, duration) in transitions.sample(at: t.timestamp, error: t.errorCode) {
            add(kind, at: t.timestamp, stats: stats, seconds: duration)
            if kind == .resumed { restored = true }
        }
        if interruptedWheel == current, let interruptedAt {
            let duration = t.timestamp.timeIntervalSince(interruptedAt)
            if (0...90).contains(duration) {
                add(.resumed, at: t.timestamp, stats: stats, seconds: duration)
                restored = true
            }
            interruptedWheel = nil
            self.interruptedAt = nil
        }
        return restored
    }

    func end(_ reason: LinkEnd, stats: DecoderStats) -> Bool {
        guard let current, let kind = LinkObservation.Kind(rawValue: reason.rawValue) else { return false }
        let now = Date()
        add(kind, at: now, stats: stats)
        if reason.unexpected {
            interruptedWheel = current
            interruptedAt = transitions.lastSample ?? now
        } else {
            interruptedWheel = nil
            interruptedAt = nil
        }
        self.current = nil
        last = nil
        lastSignal = nil
        return reason.unexpected && !transitions.interrupted
    }
}

struct ErrorLogView: View {
    @Environment(AppState.self) private var app
    @AppStorage("gyra.linkNotices") private var notices = false
    @State private var confirm = false
    @State private var errorsOnly = false
    @State private var file: URL?
    @State private var failed = false

    private func export(_ events: [LinkObservation]) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Gyra_BLE_\(UUID().uuidString).json")
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(events).write(to: url, options: [.atomic, .completeFileProtection])
            file = url
            failed = false
        } catch { failed = true }
    }

    var body: some View {
        let id = app.currentWheel.id
        let live = app.wheel.physicalConnection && app.wheel.deviceID == id
        let all = app.diagnostics.entries(id)
        let rows = errorsOnly ? all.filter { [.silence, .fault, .lost, .bluetoothUnavailable].contains($0.kind) } : all
        List {
            Section(app.currentWheel.displayName) {
                if live {
                    let stats = app.wheel.stats
                    LabeledContent("Protocole", value: app.wheel.profile?.rawValue ?? "Détection")
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LabeledContent("Signal Bluetooth", value: app.wheel.recentSignal(at: context.date).map { "\($0) dBm" } ?? "—")
                        if app.wheel.hasSample {
                            LabeledContent("Dernière mesure", value: nf(max(0, context.date.timeIntervalSince(app.telemetry.timestamp)), 1) + " s")
                        }
                    }
                    LabeledContent("Cadence", value: "\(nf(app.wheel.hz, 1)) Hz")
                    LabeledContent("Trames décodées", value: String(stats.decoded))
                    LabeledContent("Rejets", value: String(stats.rejected))
                    LabeledContent("Erreurs de contrôle", value: String(stats.checksumErrors))
                    if !app.wheel.hasSample { Text("En attente de la première mesure") }
                    else if app.wheel.stale { Text("Mesures périmées").foregroundStyle(Theme.warn) }
                    else if let code = app.telemetry.errorCode { Text("Code actuel · \(code)").foregroundStyle(Theme.warn) }
                    else { Text("Aucun code reçu dans la dernière mesure.") }
                } else { Text("Roue déconnectée") }
                Toggle("Avertir des coupures et reprises", isOn: $notices)
                Text("Option commune à toutes les roues. Les annonces utilisent le réglage vocal de Gyra.").font(.caption)
            }
            Section("Historique local · \(all.count)/150") {
                Text("Mesures observées par Gyra. Les codes constructeur ne sont disponibles que sur certains protocoles. Les valeurs de vitesse et tension sont les dernières reçues.").font(.caption)
                Toggle("Incidents uniquement", isOn: $errorsOnly)
                if rows.isEmpty { Text("Aucun événement pour cette sélection.") }
                ForEach(rows) { row in
                    DisclosureGroup {
                        if let profile = row.profile { LabeledContent("Protocole", value: profile) }
                        if let d = row.seconds { LabeledContent("Délai", value: nf(d, 1) + " s") }
                        if let signal = row.signalDBm { LabeledContent("Dernier signal", value: "\(signal) dBm") }
                        if let speed = row.speed { LabeledContent("Vitesse", value: nf(speed, 1) + " km/h") }
                        if let v = row.voltage { LabeledContent("Tension", value: nf(v, 1) + " V") }
                        LabeledContent("Décodées / rejetées", value: "\(row.decoded) / \(row.rejected)")
                        LabeledContent("Erreurs de contrôle", value: String(row.checksumErrors))
                    } label: {
                        VStack(alignment: .leading) {
                            Text(row.kind.title + (row.code.map { " · " + $0 } ?? ""))
                            Text(row.time.formatted(date: .numeric, time: .standard)).font(.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                }
            }
            Section("Données de diagnostic") {
                if let file {
                    ShareLink(item: file) { Label("Partager le JSON", systemImage: "square.and.arrow.up") }
                } else {
                    Button("Préparer la sélection en JSON") { export(rows) }.disabled(rows.isEmpty)
                }
                if failed { Text("Export impossible.").foregroundStyle(Theme.warn) }
                Text("Horaires et mesures inclus. Sans GPS, numéro de série ni identifiant Bluetooth.").font(.caption)
                Button("Effacer tout le journal de cette roue", role: .destructive) { confirm = true }.disabled(all.isEmpty)
            }
        }
        .navigationTitle("Diagnostic Bluetooth")
        .onChange(of: id) { _, _ in file = nil }
        .onChange(of: errorsOnly) { _, _ in file = nil }
        .onChange(of: app.diagnostics.version) { _, _ in file = nil }
        .confirmationDialog("Effacer tous les événements de cette roue ?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { app.diagnostics.erase(id) }
        }
    }
}

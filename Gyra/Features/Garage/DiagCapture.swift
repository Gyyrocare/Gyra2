import SwiftUI
import UniformTypeIdentifiers

struct ControlChecksView: View {
    @Environment(AppState.self) private var app
    let device: UUID
    @State private var removing = false

    var body: some View {
        let checks = app.wheel.controlHistory.filter { $0.device == device }
        List {
            Section("Essais à l’arrêt") {
                Text("Utilise les commandes disponibles dans Conduite. Reviens ici pour comparer la réponse du contrôleur avec ce que tu as vu ou entendu.")
                Text("Les 50 derniers essais restent en mémoire jusqu’à la fermeture de Gyra. Aucune observation ne débloque de commande.").font(.caption)
                LabeledContent("Retours conformes", value: "\(checks.filter { $0.confirmed }.count) / \(checks.count)")
                LabeledContent("Effets différents", value: String(checks.filter { $0.observed == false }.count))
            }
            if !checks.isEmpty {
                Section {
                    ShareLink(item: checks.map(\.summary).joined(separator: "\n")) {
                        Label("Partager le bilan sans trames ni position", systemImage: "square.and.arrow.up")
                    }
                    Button("Effacer les essais de cette roue", role: .destructive) { removing = true }
                }
            }
            ForEach(checks) { check in
                Section {
                    Text(check.command).font(.headline)
                    Text(check.model + " · " + check.profile + " · Firmware " + check.version).font(.caption)
                    Label(check.result, systemImage: check.confirmed ? "checkmark.circle" : "questionmark.circle")
                        .foregroundStyle(check.confirmed ? Theme.ok : Theme.warn)
                    Picker("Sur la roue", selection: Binding<Bool?>(
                        get: { check.observed },
                        set: { app.wheel.observeCheck(check.id, matched: $0) })) {
                        Text("Non vérifié").tag(nil as Bool?)
                        Text("Effet constaté").tag(Optional(true))
                        Text("Effet différent").tag(Optional(false))
                    }
                    if check.observed == false {
                        Text("Vérifie le réglage dans l’application constructeur avant un autre essai.").foregroundStyle(Theme.warn)
                    }
                } header: { Text(check.date.formatted()) }
            }
        }
        .navigationTitle("Essais de cette roue")
        .confirmationDialog("Effacer ce journal ?", isPresented: $removing, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { app.wheel.clearChecks(for: device) }
        }
    }
}

struct DiagCaptureCard: View {
    @Environment(AppState.self) private var app
    @State private var session: UUID?
    @State private var remaining = 30
    @State private var note = ""
    @State private var message = ""
    @State private var document: BLEDocument?
    @State private var recording: BLERecording?
    @State private var brand = ""
    @State private var sending = false
    @State private var saving = false
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("dg.title"), systemImage: "waveform.path.ecg").font(.headline)
            NavigationLink { CaptureComparison() } label: {
                Label("Comparer deux captures Bluetooth", systemImage: "doc.on.doc")
            }.buttonStyle(.gyraSecondary)
            Text("Capture locale de 30 secondes. Les trames Bluetooth brutes et le nom de la roue peuvent contenir des identifiants. Aucun envoi automatique.").font(.caption)
            if let session {
                ProgressView(value: Double(30 - remaining), total: 30)
                Button("Annuler · \(remaining) s") { cancel(session) }
            } else if let recording {
                Text(recording.name + " · " + (recording.profile?.rawValue ?? "Protocole inconnu"))
                Text("\(recording.frames.count) trames enregistrées")
                Button("Enregistrer le JSON dans Fichiers") { saving = true }.buttonStyle(.gyraSecondary)
                    .disabled(document == nil)
                if app.account.isSignedIn {
                    TextField("Note facultative pour Gyrocare", text: $note, axis: .vertical).lineLimit(1...3)
                    Button("Envoyer à Gyrocare…") { asking = true }
                }
                Button("Retirer la capture en mémoire", role: .destructive) {
                    self.recording = nil; document = nil; note = ""; message = ""
                }
            } else if app.wheel.physicalConnection {
                Button("Enregistrer 30 s sur l’iPhone") {
                    let wheel = app.wheel
                    guard wheel.startCapture() else { message = "Capture indisponible."; return }
                    remaining = 30
                    message = ""
                    session = wheel.connectionID
                }.buttonStyle(.gyraPrimary)
            } else { Text(L("dg.needWheel")).font(.caption) }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.fg2) }
        }
        .padding(16).pane()
        .disabled(sending)
        .task(id: session) {
            guard let token = session else { return }
            await record(token)
        }
        .onDisappear { if let session { cancel(session) } }
        .fileExporter(isPresented: $saving, document: document, contentType: .json, defaultFilename: "Gyra-BLE") { result in
            switch result {
            case .success: message = "Fichier enregistré."
            case .failure(let error): message = error.localizedDescription
            }
        }
        .confirmationDialog("Transmettre à Gyrocare ?", isPresented: $asking, titleVisibility: .visible) {
            Button("Envoyer cette capture") {
                guard let recording, !sending, app.account.isSignedIn else { return }
                sending = true
                Task { await send(recording) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { Text("L’envoi inclut les trames brutes, le nom de la roue, la marque, le protocole, la version de Gyra et ta note, via ton compte.") }
    }

    private func cancel(_ token: UUID) {
        guard session == token else { return }
        if app.wheel.connectionID == token { _ = app.wheel.stopCapture() }
        session = nil
        message = "Capture annulée. Aucune donnée envoyée."
    }

    private func record(_ token: UUID) async {
        let wheel = app.wheel
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while remaining > 0 {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, session == token else { return }
            guard wheel.physicalConnection, wheel.connectionID == token, wheel.capturing else {
                cancel(token)
                return
            }
            remaining = max(0, Int(ceil(deadline - ProcessInfo.processInfo.systemUptime)))
        }
        let frames = wheel.stopCapture()
        session = nil
        guard !frames.isEmpty else { message = "Aucune trame reçue."; return }
        let log = BLERecording(profile: wheel.profile, name: wheel.connectedName ?? "", cells: wheel.cells, frames: frames)
        brand = wheel.brand?.displayName ?? ""
        recording = log
        do {
            let file = try BLEDocument(log)
            document = file
            if file.bytes.count > 4_000_000 { message = "Ce fichier dépasse la limite de relecture de 4 Mo." }
        } catch { message = error.localizedDescription }
    }

    private func send(_ log: BLERecording) async {
        defer { sending = false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let body: [String: Any] = [
            "wheelName": log.name, "brand": brand, "protocol": log.profile?.rawValue ?? "unknown",
            "platform": "ios", "app": version, "note": note,
            "frames": log.frames.map { [$0.t, $0.d, $0.hex] as [Any] }
        ]
        guard let r = await app.account.request("POST", "diag", any: body) else { message = L("up.offline"); return }
        if r.1 == 200 { message = L("dg.sent", ["n": "\(log.frames.count)"]); note = "" }
        else { message = L("acc.fail") }
    }
}

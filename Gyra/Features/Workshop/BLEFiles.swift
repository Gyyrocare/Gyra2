import SwiftUI
import UniformTypeIdentifiers

struct BLEStatus: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let w = app.wheel
        let live = w.state == .demo || (w.hasSample && !w.stale)
        let t = app.telemetry
        Group {
            LabeledContent("BLE", value: w.connectedName ?? "—")
            Text(w.deviceID?.uuidString ?? "—").font(.caption.monospaced()).textSelection(.enabled)
            LabeledContent(L("ws.diagProto"), value: w.profile?.rawValue ?? w.protocolName)
            LabeledContent("RSSI", value: w.signal.map { "\($0) dBm" } ?? "—")
            LabeledContent("Notifications", value: "\(nf(w.hz, 1)) Hz")
            LabeledContent("Décodées / rejetées", value: "\(w.stats.decoded) / \(w.stats.rejected)")
            LabeledContent("CRC / sommes en erreur", value: "\(w.stats.checksumErrors)")
            LabeledContent("Pertes de liaison", value: "\(w.losses)")
            LabeledContent("ACK GATT", value: w.ackMS.map { "\($0) ms" } ?? "—")
        }
        if w.profile == .inMotionV1 {
            LabeledContent("Taille d’écriture FFE9", value: "\(w.legacyWriteLimit) octets")
            if let reason = w.legacyBlockReason { Text(reason).font(.caption) }
        }
        if let s = w.legacySettings {
            DisclosureGroup("Réglages InMotion V1 · lecture seule") {
                Text(s.received, style: .time)
                if let leds = s.leds { LabeledContent("LED", value: leds ? "Activées" : "Désactivées") }
                LabeledContent("Modèle", value: s.model ?? "Non identifié")
                LabeledContent("Firmware", value: s.firmware)
                LabeledContent("Inclinaison", value: nf(s.pedalAngle, 2) + "°")
                LabeledContent("Tilt-back", value: nf(s.tiltback, 2) + " km/h")
                LabeledContent("Phare", value: s.headlight ? "Allumé" : "Éteint")
                if let v = s.volume { LabeledContent("Volume", value: "\(v) %") }
                if let button = s.handleButton { LabeledContent("Bouton de poignée", value: button ? "Actif" : "Inactif") }
            }
        }
        if w.canReadNinebot, let id = w.deviceID {
            Button("Lire une Ninebot ancienne (55 AA)") { w.readNinebot(for: id) }
            Text("Uniquement pour le protocole série classique. S2, A1 et Z exclus.").font(.caption)
        }
        if live, let battery = t.reportedBatteryPercent {
            LabeledContent("Batterie indiquée par la roue", value: "\(battery) %")
        }
        LabeledContent("Modèle contrôleur", value: t.controllerModel ?? "—")
        LabeledContent("Firmware", value: t.firmwareVersion ?? t.firmwareCode.map { String($0) } ?? "—")
        LabeledContent("Nº de série", value: t.controllerSerial ?? "—")
        if live, let alarm = t.controllerSpeedAlarm {
            LabeledContent("Alarme du contrôleur", value: "\(nf(alarm, 1)) km/h")
        }
        if live, let pedals = t.pedals {
            LabeledContent("Mode des pédales", value: L("ped.\(pedals.rawValue)"))
        }
        if !t.speedAlarms.isEmpty {
            LabeledContent("Alarmes (km/h)", value: t.speedAlarms.map { String($0) }.joined(separator: " / "))
        }
        ForEach([0, 1], id: \.self) { id in
            let pack = id == 0 ? "A" : "B"
            if live, let status = t.packStatus[id] {
                LabeledContent("Pack " + pack, value: "\(nf(status.voltage, 2)) V · \(nf(status.current, 2)) A")
                if let charge = status.charge { LabeledContent("Charge " + pack, value: "\(charge) %") }
                if let health = status.health { LabeledContent("Capacité / nominale " + pack, value: "\(health) %") }
            }
            if let cycles = t.packCycles[id] { LabeledContent("Cycles " + pack, value: String(cycles)) }
            if let values = t.packTemperatures[id], !values.isEmpty {
                LabeledContent("Sondes " + pack + " (°C)", value: values.indices.map { index in
                    "n° \(t.probeNumber(pack: id, index: index)) · " + nf(values[index], 1)
                }.joined(separator: " / "))
            }
        }
        if w.stale { Text("Télémétrie périmée").foregroundStyle(Theme.warn) }
        LabeledContent(L("st.volt"), value: live ? "\(nf(t.voltage, 2)) V" : "—")
        LabeledContent("PWM", value: live && t.hasPWM(w.profile) ? "\(w.profile == .inMotionV1 ? "≈ " : "")\(nf(t.pwm, 1)) %" : "—")
        LabeledContent(L("ws.diagLimit"), value: live ? t.reportedLimit.map { "\(nf($0, 1)) km/h" } ?? "—" : "—")
        DisclosureGroup("GATT") {
            ForEach(w.channels.indices, id: \.self) { i in Text(w.channels[i]).font(.caption.monospaced()) }
        }
    }
}

struct BLEDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let bytes: Data
    init(_ recording: BLERecording) throws { bytes = try JSONEncoder().encode(recording) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BLERecording.Failure.invalid }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

struct BLEFiles: View {
    @Environment(AppState.self) private var app
    @State private var document: BLEDocument?
    @State private var saving = false
    @State private var opening = false
    @State private var message = ""

    var body: some View {
        Section("Capture locale • JSON") {
            Text("Jusqu’à 1 000 échanges récents. Le nom et les trames peuvent identifier la roue.").font(.caption)
            Button(app.wheel.state == .connected ? "Exporter la session" : "Exporter la dernière session") {
                do {
                    document = try BLEDocument(app.wheel.snapshot())
                    saving = true
                } catch { message = error.localizedDescription }
            }.disabled(!app.wheel.canExport)
            Button("Rejouer hors ligne") { opening = true }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .fileExporter(isPresented: $saving, document: document, contentType: .json, defaultFilename: "Gyra-BLE") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $opening, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: 4000001) ?? Data()
                guard bytes.count <= 4000000 else { throw BLERecording.Failure.invalid }
                let log = try JSONDecoder().decode(BLERecording.self, from: bytes)
                let reading = try log.inspect()
                let (t, stats) = (reading.telemetry, reading.stats)
                message = "\(stats.decoded) décodées, \(stats.rejected) rejetées"
                if t.sampleReceived { message += " • \(nf(t.voltage, 2)) V • \(nf(t.speed, 1)) km/h" }
                if let model = t.controllerModel { message += "\n" + model + " · " + (t.firmwareVersion ?? "—") }
                if let report = reading.settingsReport { message += "\n" + report }
                if reading.profile == .nosfet, let count = t.nosfetSeries {
                    message += "\nBMS · \(count)S par pack"
                    for pack in 0...1 {
                        let side = pack == 0 ? "Gauche" : "Droite"
                        if let cells = t.bms[pack], cells.count == count {
                            message += "\n\(side) · \(nf(cells.reduce(0, +), 2)) V"
                        } else {
                            message += "\n\(side) · relevé incomplet ou absent"
                        }
                        if let amps = t.packCurrentMagnitude[pack] {
                            message += " · \(nf(amps, 2)) A en valeur absolue"
                        }
                    }
                    if let delta = t.nosfetPackDifference {
                        message += "\nÉcart entre packs · \(nf(delta, 3)) V"
                    }
                }
                if let angle = t.pedalTiltDegrees {
                    message += "\nInclinaison reçue · " + nf(angle, 2) + "°"
                }
                for kind in KSDecoration.allCases {
                    if let state = t.decorations[kind] {
                        message += "\n" + kind.rawValue + (state.enabled ? " actif" : " inactif")
                        if let mode = t.decorationModes[kind] { message += " · " + kind.label(mode.mode) }
                    }
                }
                if let palette = t.ledPalette {
                    message += "\n" + palette.colors.map { String(format: "#%06X", $0) }.joined(separator: " ")
                }
                for index in t.packStatus.keys.sorted() {
                    if let pack = t.packStatus[index] {
                        message += "\nPack \(index + 1) · \(nf(pack.voltage, 2)) V · \(nf(pack.current, 2)) A"
                    }
                }
            } catch { message = "Rejeu impossible • \(error.localizedDescription)" }
        }
    }
}

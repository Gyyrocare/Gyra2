import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct PackReceptionView: View {
    let t: Telemetry

    private func reason(_ issue: PackReception.Issue) -> String {
        switch issue {
        case .missingPage: return "Page manquante ou reçue dans le désordre"
        case .timeout: return "Réception interrompue après 10 s"
        case .truncated: return "Page Bluetooth incomplète"
        case .invalidCell(let index): return "Mesure rejetée pour la cellule \(index)"
        }
    }

    var body: some View {
        ForEach(t.packReception.keys.sorted(), id: \.self) { pack in
            if let progress = t.packReception[pack], t.bms[pack] == nil || progress.issue != nil {
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent("Pack \(pack + 1) · réception", value: "\(progress.received)/\(progress.expected) cellules")
                    if let issue = progress.issue {
                        Text(reason(issue)).foregroundStyle(Theme.warn)
                        Text(t.bms[pack] == nil ? "En attente d’un relevé complet." : "Le dernier relevé complet reste affiché.").foregroundStyle(Theme.fg2)
                    } else {
                        ProgressView(value: Double(progress.received), total: Double(progress.expected)).tint(Theme.cyan)
                    }
                }.font(.footnote).padding(12).pane()
            }
        }
    }
}

struct NosfetPackOverview: View {
    let t: Telemetry

    var body: some View {
        if let count = t.nosfetSeries {
            VStack(alignment: .leading, spacing: 10) {
                Label("BMS · \(count)S par pack", systemImage: "battery.100").font(.headline)
                ForEach(0..<2, id: \.self) { pack in
                    let side = pack == 0 ? "Gauche" : "Droite"
                    let values = t.bms[pack] ?? []
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(side).bold()
                            Spacer()
                            if values.count == count {
                                Text(nf(values.reduce(0, +), 2) + " V").monospacedDigit()
                            } else {
                                Text("Cellules en attente").foregroundStyle(Theme.fg2)
                            }
                        }
                        if let amps = t.packCurrentMagnitude[pack] {
                            LabeledContent("Courant absolu", value: nf(amps, 2) + " A")
                        }
                        if let probes = t.nosfetRawProbes[pack] {
                            DisclosureGroup("Sondes · unité à confirmer") {
                                Text("Valeurs brutes, exclues des alertes de température.")
                                Text(probes.map { String($0) }.joined(separator: " · ")).monospacedDigit()
                            }.font(.caption)
                        }
                    }
                    if pack == 0 { Divider() }
                }
                if let difference = t.nosfetPackDifference {
                    LabeledContent("Écart entre les deux packs", value: nf(difference, 3) + " V")
                } else if t.bms.count == 2 {
                    Text("Relevés trop éloignés pour comparer les packs.").font(.caption).foregroundStyle(Theme.fg2)
                }
            }.font(.subheadline).padding(14).pane()
        }
    }
}

struct PackComparison: View {
    let t: Telemetry
    var body: some View {
        let keys = t.batteryPackIDs
        NosfetPackOverview(t: t)
        PackReceptionView(t: t)
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let delta = t.ksPackDifference {
                    Label("Comparaison des packs KingSong", systemImage: "battery.100").font(.headline)
                    LabeledContent("Écart de tension", value: nf(delta.volts, 2) + " V")
                    if let points = delta.chargePoints {
                        LabeledContent("Écart de charge", value: "\(points) pt")
                    }
                    Divider()
                } else if t.packStatus.count == 2 {
                    Text("Relevés KingSong trop éloignés pour comparer les packs.").font(.caption).foregroundStyle(Theme.fg2)
                }
                ForEach(keys, id: \.self) { key in
                    let cells = (t.bms[key] ?? []).filter { $0 > 0 }
                    HStack {
                        Text(t.nosfetSeries == nil ? "Pack \(key + 1)" : (key == 0 ? "Pack gauche" : "Pack droit")).font(.headline)
                        Spacer()
                        if let stamp = t.cellDates[key] {
                            Text(stamp.formatted(date: .omitted, time: .standard)).font(.caption.monospacedDigit()).foregroundStyle(Theme.fg2)
                        }
                    }
                    if cells.count > 1, let low = cells.min(), let high = cells.max() {
                        if low != high, let minIndex = cells.firstIndex(of: low), let maxIndex = cells.firstIndex(of: high) {
                            LabeledContent("Plus basse · n° \(minIndex + 1)", value: nf(low, 3) + " V")
                            LabeledContent("Plus haute · n° \(maxIndex + 1)", value: nf(high, 3) + " V")
                        }
                        LabeledContent("Cellules", value: "\(nf(low, 3)) – \(nf(high, 3)) V")
                        LabeledContent("Écart", value: "\(nf((high - low) * 1000)) mV")
                    }
                    if let status = t.packStatus[key] {
                        LabeledContent("Tension du pack", value: nf(status.voltage, 2) + " V")
                        LabeledContent("Courant", value: nf(status.current, 2) + " A")
                        if let charge = status.charge { LabeledContent("Charge", value: "\(charge) %") }
                        if let health = status.health { LabeledContent("Capacité / nominale", value: "\(health) %") }
                    }
                    if let n = t.packCycles[key] { LabeledContent("Cycles", value: String(n)) }
                    if t.nosfetSeries == nil, let amps = t.packCurrentMagnitude[key] {
                        LabeledContent("Courant absolu", value: nf(amps, 2) + " A")
                    }
                    if let sensors = t.packTemperatures[key], let maxTemp = sensors.max() {
                        DisclosureGroup("Température maximale · " + nf(maxTemp, 1) + " °C") {
                            ForEach(sensors.indices, id: \.self) { i in
                                LabeledContent("Sonde \(t.probeNumber(pack: key, index: i))", value: nf(sensors[i], 1) + " °C")
                            }
                        }
                    }
                }
            }.font(.subheadline).padding().pane()
        }
    }
}

private struct ServiceEntry: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var part: String
    var km: Double
    var amount: Double
    var next: Double?
    var notes: String
}

private struct PassportData: Codable {
    var bought: Date?
    var warranty: Date?
    var pressure = ""
    var entries: [ServiceEntry] = []
    var files: [String] = []
}

struct WheelPassport: View {
    let wheel: KnownWheel
    @Environment(AppState.self) private var app
    @State private var book = PassportData()
    @State private var part = "Pneu"
    @State private var date = Date()
    @State private var km = 0.0
    @State private var amount = 0.0
    @State private var next = 0.0
    @State private var notes = ""
    @State private var picking = false
    @State private var photo: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var error = ""
    @State private var pdf: URL?
    @State private var loaded = false
    private var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Garage/" + wheel.id.uuidString, directoryHint: .isDirectory)
    }
    private var dataURL: URL { folder.appending(path: "carnet.json") }
    private var photoURL: URL { folder.appending(path: "photo.jpg") }
    private var total: Double { book.entries.reduce(0) { $0 + $1.amount } }
    private var odo: Double { app.currentWheel.id == wheel.id && app.isConnected ? max(wheel.odometerKm, app.telemetry.totalDistance) : wheel.odometerKm }

    private func load() {
        guard !loaded else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dataURL.path) {
                book = try JSONDecoder().decode(PassportData.self, from: Data(contentsOf: dataURL))
            }
            image = UIImage(contentsOfFile: photoURL.path)
            km = odo.rounded()
            loaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        guard loaded else { return }
        do {
            try JSONEncoder().encode(book).write(to: dataURL, options: [.atomic, .completeFileProtection])
            error = ""
            pdf = nil
        } catch { self.error = error.localizedDescription }
    }

    private func attach(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let name = UUID().uuidString + "." + url.pathExtension
            try FileManager.default.copyItem(at: url, to: folder.appending(path: name))
            book.files.append(name)
            save()
        } catch { self.error = error.localizedDescription }
    }

    private var details: some View {
        Section("Ma roue") {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 160) }
            PhotosPicker("Choisir une photo", selection: $photo, matching: .images)
            LabeledContent("Compteur", value: odo > 0 ? nf(odo) + " km" : "—")
            TextField("Pression relevée en bar", text: $book.pressure).keyboardType(.decimalPad)
            if book.bought != nil {
                DatePicker("Achat", selection: Binding(get: { book.bought ?? .now }, set: { book.bought = $0 }), displayedComponents: .date)
                Button("Retirer la date d’achat") { book.bought = nil }
            } else { Button("Ajouter la date d’achat") { book.bought = .now } }
            if book.warranty != nil {
                DatePicker("Fin de garantie", selection: Binding(get: { book.warranty ?? .now }, set: { book.warranty = $0 }), displayedComponents: .date)
                Button("Retirer la garantie") { book.warranty = nil }
            } else { Button("Ajouter la garantie") { book.warranty = .now } }
            Button("Enregistrer la fiche") { save() }
        }
    }

    @ViewBuilder private var maintenance: some View {
        Section("Nouvel entretien") {
            Picker("Type", selection: $part) {
                ForEach(["Pneu", "Suspension", "Roulements", "Batterie", "Freinage", "Réparation", "Autre"], id: \.self) { Text($0) }
            }
            DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
            LabeledContent("Compteur (km)") { TextField("km", value: $km, format: .number).keyboardType(.decimalPad) }
            LabeledContent("Coût (€)") { TextField("€", value: $amount, format: .number).keyboardType(.decimalPad) }
            LabeledContent("Prochaine échéance (km)") { TextField("0 si aucune", value: $next, format: .number).keyboardType(.decimalPad) }
            TextField("Notes", text: $notes, axis: .vertical)
            Button("Ajouter au carnet") {
                book.entries.insert(ServiceEntry(date: date, part: part, km: km, amount: amount, next: next > 0 ? next : nil, notes: notes), at: 0)
                amount = 0; next = 0; notes = ""
                save()
            }.disabled(km < 0 || amount < 0 || (next != 0 && next <= km))
        }
        Section("Historique") {
            LabeledContent("Total", value: nf(total, 2) + " €")
            ForEach(book.entries.sorted { $0.date > $1.date }) { entry in
                VStack(alignment: .leading) {
                    Text(entry.part + " · " + entry.date.formatted(date: .numeric, time: .omitted)).bold()
                    Text("\(nf(entry.km)) km · \(nf(entry.amount, 2)) €")
                    Text(entry.notes)
                    if let due = entry.next, !book.entries.contains(where: { $0.part == entry.part && $0.km > entry.km }) {
                        Text((odo >= due ? "Échéance atteinte · " : "À prévoir · ") + nf(due) + " km").foregroundStyle(odo >= due ? Color.orange : Color.secondary)
                    }
                }
            }
        }
    }

    private func preparePDF() {
        let recent = book.entries.sorted { $0.date > $1.date }.prefix(10)
        let lines: [String] = recent.map { entry in
            let day = entry.date.formatted(date: .numeric, time: .omitted)
            return "\(day) · \(entry.part) · \(nf(entry.km)) km"
        }
        let summary = VStack(alignment: .leading, spacing: 14) {
            Text("Gyra · " + wheel.brand.displayName).font(.title)
            Text("Entretien déclaré · 10 dernières interventions au maximum")
            Text(lines.joined(separator: "\n\n"))
        }.padding().foregroundStyle(Color.black).background(Color.white)
        pdf = Documents.pdf(summary, name: "Gyra-" + UUID().uuidString)
        if pdf == nil { error = "Création du PDF impossible." }
    }

    private func fileRow(_ index: Int) -> some View {
        let file = book.files[index]
        let url = folder.appending(path: file)
        let label = "Document \(index + 1) · \(url.pathExtension)"
        return ShareLink(item: url) { Text(label) }
    }

    private var documents: some View {
        Section("Documents conservés sur cet appareil") {
            Button("Importer une facture ou une image") { picking = true }
            ForEach(book.files.indices, id: \.self) { i in fileRow(i) }
            Button("Préparer le résumé PDF", action: preparePDF)
            if let pdf { ShareLink(item: pdf) { Text("Partager le résumé sans notes ni factures") } }
        }
    }

    var body: some View {
        Form {
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            if loaded { details; maintenance; documents }
        }
        .navigationTitle(wheel.displayName)
        .onAppear { load() }
        .onDisappear { save() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image, .pdf], onCompletion: attach)
        .task(id: photo) {
            guard let photo else { return }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self), let original = UIImage(data: data),
                      let scaled = await original.byPreparingThumbnail(ofSize: CGSize(width: 1280, height: 1280)),
                      let jpeg = scaled.jpegData(compressionQuality: 0.85) else { error = "Image illisible."; return }
                try Task.checkCancellation()
                try jpeg.write(to: photoURL, options: [.atomic, .completeFileProtection])
                image = scaled
            } catch { self.error = error.localizedDescription }
        }
    }
}

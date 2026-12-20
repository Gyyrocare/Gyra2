import SwiftUI
import SwiftData
import CoreLocation

struct TripInsights: View {
    @Environment(AppState.self) private var app
    let trip: Trip
    let samples: [TripSample]
    var body: some View {
        let a = RideAnalysis(samples)
        VStack(alignment: .leading, spacing: 10) {
            Label(L("ridePlus.trip"), systemImage: "chart.xyaxis.line").font(.headline)
            LabeledContent(L("ridePlus.moving"), value: durationString(minutes: a.moving / 60))
            LabeledContent(L("ridePlus.stopped"), value: durationString(minutes: a.stopped / 60))
            if a.hasElevation { LabeledContent("Dénivelé positif estimé", value: "\(nf(a.uphill)) m") }
            if let peak = a.peakPWM {
                LabeledContent("PWM maximal", value: "\(nf(peak)) %")
                LabeledContent("Marge minimale", value: "\(nf(100 - peak)) %")
            }
            if let temp = a.peakTemp { LabeledContent("Température maximale", value: "\(nf(temp, 1)) °C") }
            if let used = a.batteryUsed { LabeledContent("Variation de batterie", value: "\(nf(-used, 1)) points") }
            if a.hasEnergy {
                LabeledContent("Énergie récupérée estimée", value: "\(nf(a.recovery, 1)) Wh")
                let cost = max(0, trip.distanceKm * trip.whPerKm - a.recovery) * app.settings.electricityPrice / 1000
                LabeledContent("Coût estimé", value: "\(nf(cost, 2)) €")
            }
            Text("Bilan sur les mesures enregistrées. Les interruptions de plus de trois secondes sont exclues des durées.").font(.caption).foregroundStyle(Theme.fg2)
            BreakdownView(samples: samples)
            NavigationLink { TripWorkshop(trip: trip) } label: { Label(L("ridePlus.workshop"), systemImage: "slider.horizontal.3") }
        }.font(.subheadline).padding(16).pane()
    }
}

struct RideCalendar: View {
    let trips: [Trip]
    @State private var date = Date()
    @State private var period = 0
    @State private var wheel = ""
    var body: some View {
        let cal = Calendar.current
        let unit: Calendar.Component = period == 0 ? .day : period == 1 ? .weekOfYear : period == 2 ? .month : .year
        let filtered = trips.filter { (wheel.isEmpty || $0.wheelName == wheel) && cal.isDate($0.start, equalTo: date, toGranularity: unit) }
        let km = filtered.reduce(0.0) { $0 + $1.distanceKm }
        ScreenScroll {
            DatePicker(L("ridePlus.period"), selection: $date, displayedComponents: .date).datePickerStyle(.graphical)
            Picker("Échelle", selection: $period) {
                Text(L("ridePlus.day")).tag(0); Text(L("ridePlus.week")).tag(1); Text(L("ridePlus.month")).tag(2); Text(L("ridePlus.year")).tag(3)
            }.pickerStyle(.segmented)
            Picker("Roue", selection: $wheel) {
                Text("Toutes les roues").tag("")
                ForEach(Set(trips.map(\.wheelName)).sorted(), id: \.self) { Text($0).tag($0) }
            }
            VStack(spacing: 10) {
                LabeledContent("Trajets", value: String(filtered.count))
                LabeledContent("Distance", value: "\(nf(km, 1)) km")
                if let longest = filtered.map(\.distanceKm).max() {
                    LabeledContent("Plus long trajet", value: "\(nf(longest, 1)) km")
                    LabeledContent("Meilleur score", value: "\(filtered.map(\.score).max() ?? 0)/100")
                }
                ForEach(Dictionary(grouping: filtered, by: \.wheelName).keys.sorted(), id: \.self) { model in
                    let total = filtered.filter { $0.wheelName == model }.reduce(0.0) { $0 + $1.distanceKm }
                    LabeledContent(model, value: "\(nf(total, 1)) km")
                }
            }.padding(16).pane()
            ForEach(filtered) { item in
                NavigationLink { TripDetailView(trip: item) } label: { TripRow(trip: item) }.buttonStyle(.plain)
            }
        }.navigationTitle(L("ridePlus.calendar"))
    }
}

struct TripWorkshop: View {
    let trip: Trip
    @Query(sort: \Trip.start, order: .reverse) private var all: [Trip]
    @Environment(\.modelContext) private var context
    @State private var selected: UUID?
    @State private var cut = 0.5
    @State private var message = ""
    @State private var preview: [Trip] = []
    @State private var saving = false
    private var others: [Trip] { all.filter { $0.id != trip.id && !$0.tags.contains("edited") } }

    private func copy(_ source: [TripSample], from start: Date, title: String) -> Trip? {
        guard source.count >= 2, let first = source.first, let last = source.last, last.t > first.t else { return nil }
        let rows = source.map { item -> TripSample in var x = item; x.t -= first.t; return x }
        var km = 0.0, wh = 0.0
        for (a,b) in zip(rows, rows.dropFirst()) {
            let dt = b.t - a.t
            if b.segmentStart != true && dt > 0 && dt <= 3 {
                km += (a.speed + b.speed) / 2 * dt / 3600
                if b.currentKnown == true { wh += max(0, b.voltage * b.current) * dt / 3600 }
            }
        }
        let duration = last.t - first.t
        guard km > 0 else { return nil }
        return Trip(start: start.addingTimeInterval(first.t), end: start.addingTimeInterval(last.t),
                    name: title, wheelName: trip.wheelName, distanceKm: km, avgSpeed: km * 3600 / duration,
                    maxSpeed: rows.map(\.speed).max() ?? 0, whPerKm: wh / km, score: trip.score,
                    tips: [], tags: ["edited"], samples: rows)
    }

    private func stage(_ items: [Trip?]) {
        preview = items.compactMap { $0 }
        if preview.count != items.count { message = "Données insuffisantes pour cette modification."; preview = []; return }
        saving = true
    }

    var body: some View {
        let rows = trip.samples
        let index = Int(Double(max(0, rows.count - 1)) * cut)
        Form {
            Section("Comparer") {
                Picker("Autre trajet", selection: $selected) {
                    Text("Choisir").tag(nil as UUID?)
                    ForEach(others) { item in Text(item.name + " · " + item.start.formatted()).tag(Optional(item.id)) }
                }
                if let other = others.first(where: { $0.id == selected }) {
                    LabeledContent("Distance", value: "\(nf(trip.distanceKm, 1)) / \(nf(other.distanceKm, 1)) km")
                    LabeledContent("Moyenne", value: "\(nf(trip.avgSpeed, 1)) / \(nf(other.avgSpeed, 1)) km/h")
                    LabeledContent(L("ridePlus.usage"), value: "\(nf(trip.whPerKm, 1)) / \(nf(other.whPerKm, 1)) Wh/km")
                    LabeledContent("Score", value: "\(trip.score) / \(other.score)")
                    let pair = [trip, other].sorted { $0.start < $1.start }
                    let offset = pair[1].start.timeIntervalSince(pair[0].start)
                    let first = pair[0].samples
                    let last = pair[1].samples
                    let same = first.first?.wheelID != nil && first.first?.wheelID == last.first?.wheelID
                    if !same { Text("Fusion disponible uniquement avec deux trajets de la même roue identifiée.").font(.caption) }
                    if same, offset > (first.last?.t ?? 0), pair[1].start.timeIntervalSince(pair[0].end) < 86400 {
                        Button("Fusionner ces trajets") {
                            let shifted = last.map { item -> TripSample in var x = item; x.t += offset; return x }
                            stage([copy(first + shifted, from: pair[0].start, title: trip.name + " · Fusion")])
                        }
                    }
                }
            }
            if rows.count > 3 {
                Section("Découper") {
                    Slider(value: $cut, in: 0.05...0.95)
                    Text("Séparation à " + durationString(minutes: rows[index].t / 60))
                    Button("Créer deux parties") {
                        stage([copy(Array(rows[...index]), from: trip.start, title: trip.name + " · 1"),
                               copy(Array(rows[index...]), from: trip.start, title: trip.name + " · 2")])
                    }.disabled(index < 1 || index >= rows.count - 1)
                }
                Section("GPS") {
                    Button("Retirer les points GPS isolés") {
                        var edited = rows
                        var count = 0
                        for i in 1..<(rows.count - 1) {
                            guard let a = rows[i-1].fix, let b = rows[i].fix, let c = rows[i+1].fix,
                                  rows[i+1].t - rows[i-1].t < 4 else { continue }
                            if a.distance(from: b) > 100 && c.distance(from: b) > 100 && a.distance(from: c) < 60 {
                                edited[i].lat = nil; edited[i].lon = nil; count += 1
                            }
                        }
                        if count == 0 { message = "Aucun point isolé détecté." }
                        else { stage([copy(edited, from: trip.start, title: trip.name + " · GPS")]) }
                    }
                }
            }
            Section {
                Text("Tes originaux sont conservés. Les copies reprennent le score du trajet ouvert. Les distances sont recalculées sur les mesures disponibles.")
                if !message.isEmpty { Text(message).foregroundStyle(Theme.cyan) }
            }
        }
        .navigationTitle(L("ridePlus.edit"))
        .confirmationDialog("Enregistrer des copies ?", isPresented: $saving, titleVisibility: .visible) {
            Button("Enregistrer") {
                for item in preview { context.insert(item) }
                do { try context.save(); message = "Copies enregistrées dans Trajets."; preview = [] }
                catch { for item in preview { context.delete(item) }; message = error.localizedDescription }
            }
            Button("Annuler", role: .cancel) { preview = [] }
        } message: { Text(preview.map { $0.name + " · " + nf($0.distanceKm, 1) + " km" }.joined(separator: "\n")) }
    }
}

private struct BreakdownView: View {
    let samples: [TripSample]
    var body: some View {
        let report = RideBreakdown(samples)
        DisclosureGroup("Consommation par vitesse") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(report.bands.indices, id: \.self) { i in
                    let band = report.bands[i]
                    if band.seconds > 0 {
                        let label = i == 4 ? "40 et +" : "\(10 * i)–\(10 * i + 10)"
                        HStack {
                            Text(label + " km/h")
                            Spacer()
                            Text(nf(band.distance, 2) + " km")
                            Text(band.netPerKm.map { nf($0, 1) + " Wh/km" } ?? "—")
                        }.font(.caption.monospacedDigit())
                        ProgressView(value: band.seconds, total: max(1, report.bands.reduce(0.0) { $0 + $1.seconds }))
                    }
                }
                Text("Barres en proportion du temps en mouvement. Bilan net avec récupération sur au moins 50 m et 90 % de couverture électrique.").font(.caption).foregroundStyle(Theme.fg2)
                if let w = report.electricalPeak { LabeledContent("Pic de décharge", value: nf(w) + " W") }
                if let w = report.brakingPeak { LabeledContent("Pic de récupération", value: nf(w) + " W") }
                if let mv = report.maxGap { LabeledContent("Écart maximal des cellules", value: nf(mv) + " mV") }
                if let temp = report.hottest { LabeledContent("Pic de température BMS", value: nf(temp, 1) + " °C") }
                if report.gpsKm > 0.1 {
                    LabeledContent("Roue / GPS sur points communs", value: "\(nf(report.wheelKm, 2)) / \(nf(report.gpsKm, 2)) km")
                }
                if report.gaps > 0 { LabeledContent("Pauses ou coupures", value: "\(report.gaps) · \(nf(report.lostSeconds)) s") }
            }.padding(.top, 10)
        }
    }
}

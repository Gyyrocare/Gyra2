import Charts
import SwiftUI

struct ChargeLog: View {
    @Environment(AppState.self) private var app
    let id: UUID
    @State private var date = Date()
    @State private var file: URL?
    @State private var failed = false
    private func summary(_ rows: [ChargeEntry], in period: DateInterval? = nil) -> String {
        let wh = rows.reduce(0.0) { total, row in total + row.energy * (period.map { row.fraction(in: $0) } ?? 1) }
        let cost = rows.reduce(0.0) { total, row in total + row.cost * (period.map { row.fraction(in: $0) } ?? 1) }
        return "\(nf(wh / 1000, 2)) kWh · \(nf(cost, 2)) €"
    }
    var body: some View {
        @Bindable var app = app
        let rows = app.monitor.history.filter { $0.wheel == id && $0.id != app.monitor.active?.id }
        let monthPeriod = Calendar.current.dateInterval(of: .month, for: date)
        let yearPeriod = Calendar.current.dateInterval(of: .year, for: date)
        let month = rows.filter { Calendar.current.isDate($0.start, equalTo: date, toGranularity: .month) }
        let year = rows.filter { Calendar.current.isDate($0.start, equalTo: date, toGranularity: .year) }
        List {
            Section(L("ridePlus.observed")) {
                DatePicker(L("ridePlus.period"), selection: $date, displayedComponents: .date)
                LabeledContent(L("ridePlus.month"), value: summary(rows, in: monthPeriod))
                LabeledContent(L("ridePlus.year"), value: summary(rows, in: yearPeriod))
                Stepper("Tarif futur · \(nf(app.settings.electricityPrice, 2)) €/kWh", value: $app.settings.electricityPrice, in: 0...5, step: 0.01)
                Text("Charges terminées. Les charges à cheval sur deux périodes sont réparties au prorata du temps. L’historique et le CSV utilisent la date de début.").font(.caption)
                Text("Estimation côté batterie, hors pertes du chargeur. Seules les mesures reçues pendant la connexion sont intégrées. Les sessions de moins de 30 secondes sont exclues.").font(.caption)
            }
            if let active = app.monitor.active, active.wheel == id {
                LabeledContent(L("ridePlus.inProgress"), value: summary([active]))
            }
            if app.wheel.physicalConnection && app.wheel.deviceID == id && !app.wheel.stale {
                let packs = app.telemetry.bms
                if !packs.isEmpty {
                    Section(L("ridePlus.packs")) {
                        Chart {
                            ForEach(packs.keys.sorted(), id: \.self) { key in
                                let values = packs[key] ?? []
                                ForEach(values.indices, id: \.self) { i in
                                    if values[i] > 0 {
                                        LineMark(x: .value("Cellule", i + 1), y: .value("V", values[i]))
                                            .foregroundStyle(by: .value("Pack", String(key + 1))).symbol(.circle)
                                    }
                                }
                            }
                        }.frame(height: 190).chartYScale(domain: .automatic(includesZero: false))
                    }
                }
            }
            Section("Historique annuel") {
                if !year.isEmpty {
                    if let file {
                        ShareLink(item: file) { Label("Partager les charges en CSV", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("Préparer le CSV de l’année") {
                            file = Exporters.charges(year)
                            failed = file == nil
                        }
                    }
                    if failed { Text("Impossible de créer le fichier.").foregroundStyle(Theme.warn) }
                } else { Text("Aucune charge cette année.") }
            }.onChange(of: date) { _, _ in file = nil; failed = false }
             .onChange(of: year.map(\.id)) { _, _ in file = nil }
            Section(L("ridePlus.monthly")) {
                if month.isEmpty { Text(L("ridePlus.empty")) }
                ForEach(month) { row in
                    VStack(alignment: .leading) {
                        Text(row.start.formatted()).bold()
                        Text("\(nf(row.initial)) → \(nf(row.final)) % · \(nf(row.end.timeIntervalSince(row.start) / 60, 1)) min")
                        Text(summary([row]) + " · Pic \(nf(row.peak)) W")
                    }
                }
            }
        }.navigationTitle(L("ridePlus.charge"))
    }
}

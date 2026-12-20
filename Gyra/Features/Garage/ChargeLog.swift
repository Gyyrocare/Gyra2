import Charts
import SwiftUI

struct ChargeLog: View {
    @Environment(AppState.self) private var app
    let id: UUID
    @State private var date = Date()
    private func summary(_ rows: [ChargeEntry]) -> String {
        let wh = rows.reduce(0.0) { $0 + $1.energy }
        let cost = rows.reduce(0.0) { $0 + $1.cost }
        return "\(nf(wh / 1000, 2)) kWh · \(nf(cost, 2)) €"
    }
    var body: some View {
        @Bindable var app = app
        let rows = app.monitor.history.filter { $0.wheel == id }
        let month = rows.filter { Calendar.current.isDate($0.start, equalTo: date, toGranularity: .month) }
        let year = rows.filter { Calendar.current.isDate($0.start, equalTo: date, toGranularity: .year) }
        List {
            Section(L("ridePlus.observed")) {
                DatePicker(L("ridePlus.period"), selection: $date, displayedComponents: .date)
                LabeledContent(L("ridePlus.month"), value: summary(month))
                LabeledContent(L("ridePlus.year"), value: summary(year))
                Stepper("Tarif futur · \(nf(app.settings.electricityPrice, 2)) €/kWh", value: $app.settings.electricityPrice, in: 0...5, step: 0.01)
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

import SwiftUI

/// Packs courants des roues électriques : cellules → tension pleine charge (4,2 V par cellule).
enum WheelPacks {
    static let all = WheelCatalog.packs
    static func label(_ c: Int) -> String { "\(nf(Double(c) * 4.2, c * 42 % 10 == 0 ? 0 : 1)) V · \(c)S" }
}

/// Choix de la tension : demandé à la première connexion d’une roue, modifiable dans Garage → batterie.
struct VoltageSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chosen = app.currentWheel.cellsChosen == true ? app.currentWheel.cells : 0
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(L("bv.title"), systemImage: "battery.100percent.bolt").font(.title3.bold())
                if let pack = app.currentWheel.detectedPack {
                    Text("\(pack.model) · \(WheelPacks.label(pack.series))").foregroundStyle(Theme.cyan)
                    if let wh = pack.wh, app.currentWheel.capacityChosen == true, pack.series == app.wheel.cells {
                        Button("Reprendre la capacité de série · \(nf(wh)) Wh") { app.useCatalogCapacity() }
                    }
                } else {
                    Text("Modèle non identifié. Vérifie la tension de pleine charge et les Wh sur la fiche de ta roue.")
                }
                BatterySearch { profile in
                    app.chooseBatteryProfile(profile)
                    dismiss()
                }
                Stepper("Réserve d’autonomie · \(app.currentWheel.rangeReserve ?? 5) %",
                        value: Binding(get: { app.currentWheel.rangeReserve ?? 5 }, set: { app.setReserve($0) }),
                        in: 0...30, step: 5)
                Text("Marge déduite des kilomètres affichés. Aucun réglage envoyé à la roue. Choisir une tension ici désactive la priorité Atelier.")
                    .font(.footnote).foregroundStyle(Theme.fg2)
                VoltageComparison()
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(app.currentWheel.brand == .gotway ? WheelCatalog.begodePacks : WheelPacks.all, id: \.self) { c in
                        Button { app.setCells(c); dismiss() } label: {
                            Text(WheelPacks.label(c)).font(.headline).monospacedDigit().frame(maxWidth: .infinity).frame(height: 48)
                                .background(c == chosen ? Theme.cyan.opacity(0.25) : Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(c == chosen ? Theme.cyan : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button(L("bv.auto")) { app.setCells(nil); dismiss() }
                    .buttonStyle(.gyraSecondary)
            }
            .padding(20)
        }
    }
}

/// Ligne « Tension de la batterie » (Garage).
struct VoltageRow: View {
    @Environment(AppState.self) private var app
    @State private var open = false

    var body: some View {
        let w = app.currentWheel
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("bv.row")).font(.headline)
                Text(app.seriesConfirmed ? WheelPacks.label(app.wheel.cells) : "Série à vérifier")
                Text(w.workshopSeries != nil ? "Atelier" : (w.cellsChosen == true ? (w.manualPackName ?? "Manuel") : (w.batteryModelID ?? "En attente du modèle")))
                Text(app.rangeConfigured ? "\(nf(w.capacityWh)) Wh · \(w.capacityChosen == true ? "manuel" : "nominal")" : "Vérifier la capacité en Wh")
                    .font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer()
            Button(L("bv.change")) { open = true }.foregroundStyle(Theme.cyan)
        }
        .padding(16).pane()
        .sheet(isPresented: $open) { VoltageSheet().presentationDetents([.medium, .large]) }
    }
}

private struct VoltageComparison: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let w = app.currentWheel
        let low = w.gaugeEmptyCV ?? 330
        let high = w.gaugeFullCV ?? 420
        let n = app.wheel.cells
        DisclosureGroup("Comparer les jauges") {
            VStack(alignment: .leading, spacing: 10) {
                if app.isConnected, app.seriesConfirmed, !app.wheel.stale,
                   let pct = w.comparisonPercent(voltage: app.telemetry.voltage, series: n) {
                    Text("Gyra ≈ \(nf(app.truePercent)) % · Tension ≈ \(nf(pct)) %")
                    if let reported = app.telemetry.reportedBatteryPercent {
                        Text("Contrôleur · \(reported) %")
                    }
                }
                Stepper("0 % · \(nf(Double(low * n) / 100, 1)) V",
                        value: Binding(get: { low }, set: { app.setComparison(empty: $0, full: high) }),
                        in: 300...370, step: 5)
                Stepper("100 % · \(nf(Double(high * n) / 100, 1)) V",
                        value: Binding(get: { high }, set: { app.setComparison(empty: low, full: $0) }),
                        in: 390...420, step: 5)
                Button("Réinitialiser la comparaison") { app.setComparison(empty: 330, full: 420) }
                Text("Lecture comparative uniquement. La tension varie sous charge. Ces repères ne changent ni les alertes, ni l’autonomie, ni la charge.")
                    .font(.footnote).foregroundStyle(Theme.fg2)
            }.padding(.top, 8)
        }
    }
}

private struct BatterySearch: View {
    @Environment(AppState.self) private var app
    let choose: (BatteryProfile) -> Void
    @State private var search = ""
    @State private var expanded = false
    @State private var selection: BatteryProfile?
    var body: some View {
        let profiles = BatteryProfile.catalog.filter { $0.brand == app.currentWheel.brand }
        let matches = profiles.filter { $0.matchesSearch(search) }.sorted { $0.model.localizedStandardCompare($1.model) == .orderedAscending }
        if !profiles.isEmpty {
            if app.currentWheel.brand == .gotway, app.currentWheel.detectedPack == nil,
               let family = BatteryProfile.begodeName(app.currentWheel.name),
               BatteryProfile.find(.gotway, app.currentWheel.name) == nil {
                Button("Voir les variantes de \(family)") {
                    search = family
                    expanded = true
                }.buttonStyle(.bordered)
                Text("Vérifie la variante et la tension de pleine charge avant de choisir.").font(.caption)
            }
            DisclosureGroup("Choisir un profil batterie · \(profiles.count)", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Modèle, série ou tension", text: $search)
                        .autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    if matches.isEmpty { Text("Aucun profil pour cette recherche.").font(.footnote) }
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(matches, id: \.model) { profile in
                                Button { selection = profile } label: {
                                    HStack {
                                        Text(profile.model).font(.headline)
                                        Spacer()
                                        VStack(alignment: .trailing) {
                                            Text(WheelPacks.label(profile.series))
                                            Text(profile.wh.map { "\(nf($0)) Wh" } ?? "Wh à saisir").font(.caption)
                                        }
                                    }.padding(.vertical, 6)
                                }
                                Divider()
                            }
                        }
                    }.frame(height: 230)
                }.padding(.top, 8)
            }
            .confirmationDialog("Appliquer ce profil ?", isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }), titleVisibility: .visible, presenting: selection) { profile in
                Button("Appliquer") { choose(profile) }
                Button("Annuler", role: .cancel) {}
            } message: { profile in
                Text("\(profile.model) · \(WheelPacks.label(profile.series)). La série et les Wh seront remplacés. Vérifie la capacité si la batterie est modifiée.")
            }
        }
    }
}

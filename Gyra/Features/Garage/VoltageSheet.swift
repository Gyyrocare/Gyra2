import SwiftUI

/// Packs courants des roues électriques : cellules → tension pleine charge (4,2 V par cellule).
enum WheelPacks {
    static let all = [16, 20, 24, 30, 32, 36, 40, 42]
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
                Text(L("bv.body")).font(.subheadline).foregroundStyle(Theme.fg2)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(WheelPacks.all, id: \.self) { c in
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
                Text(w.cellsChosen == true ? WheelPacks.label(w.cells) : WheelPacks.label(app.wheel.cells) + " · " + L("bv.autoTag"))
                    .font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer()
            Button(L("bv.change")) { open = true }.foregroundStyle(Theme.cyan)
        }
        .padding(16).pane()
        .sheet(isPresented: $open) { VoltageSheet().presentationDetents([.medium, .large]) }
    }
}

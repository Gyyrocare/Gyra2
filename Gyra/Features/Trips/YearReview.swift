import Charts
import SwiftData
import SwiftUI

/// Bilan de l’année : distance, trajets, temps en selle, records, mois le plus actif, roue préférée, série de jours.
struct YearStats {
    let year: Int
    let km: Double, rides: Int, hours: Double, maxSpeed: Double, longestKm: Double, avgSpeed: Double, kWh: Double
    let months: [Double]            // 12 valeurs (km)
    let wheel: String?
    let streak: Int

    init(trips all: [Trip], year: Int) {
        let cal = Calendar.current
        let trips = all.filter { cal.component(.year, from: $0.start) == year }
        self.year = year
        km = trips.reduce(0) { $0 + $1.distanceKm }
        rides = trips.count
        hours = trips.reduce(0) { $0 + $1.minutes } / 60
        maxSpeed = trips.map(\.maxSpeed).max() ?? 0
        longestKm = trips.map(\.distanceKm).max() ?? 0
        avgSpeed = hours > 0 ? km / hours : 0
        kWh = trips.reduce(0) { $0 + $1.distanceKm * $1.whPerKm } / 1000
        var m = Array(repeating: 0.0, count: 12)
        for t in trips { m[cal.component(.month, from: t.start) - 1] += t.distanceKm }
        months = m
        let byWheel = Dictionary(grouping: trips, by: \.wheelName).mapValues { $0.reduce(0) { $0 + $1.distanceKm } }
        wheel = byWheel.filter { !$0.key.isEmpty }.max { $0.value < $1.value }?.key
        // Plus longue série de jours consécutifs avec au moins un trajet.
        let days = Set(trips.map { cal.startOfDay(for: $0.start) }).sorted()
        var best = days.isEmpty ? 0 : 1, run = best
        for i in days.indices.dropFirst() {
            run = cal.dateComponents([.day], from: days[i - 1], to: days[i]).day == 1 ? run + 1 : 1
            best = max(best, run)
        }
        streak = best
    }

    var busiestMonth: Int? { months.max() ?? 0 > 0 ? months.firstIndex(of: months.max()!) : nil }
}

/// Carte d’accès au bilan, dans l’onglet Trajets.
struct YearReviewCard: View {
    let trips: [Trip]
    var body: some View {
        let y = Calendar.current.component(.year, from: .now)
        let s = YearStats(trips: trips, year: y)
        NavigationLink { YearReviewView(trips: trips) } label: {
            HStack(spacing: 12) {
                IconTile(icon: "sparkles", tone: .violet)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("yr.card", ["y": "\(y)"])).font(.headline)
                    Text(L("yr.cardB", ["k": nf(s.km), "n": "\(s.rides)"])).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.fg3)
            }
            .padding(16).pane()
        }
        .buttonStyle(.plain)
    }
}

struct YearReviewView: View {
    let trips: [Trip]
    @State private var year = Calendar.current.component(.year, from: .now)

    private var years: [Int] {
        let ys = Set(trips.map { Calendar.current.component(.year, from: $0.start) })
        return Array(ys.union([Calendar.current.component(.year, from: .now)])).sorted(by: >)
    }

    var body: some View {
        let s = YearStats(trips: trips, year: year)
        ScreenScroll {
            LargeTitle(title: L("yr.title", ["y": "\(year)"]), subtitle: L("yr.sub"))
            if years.count > 1 {
                Picker("", selection: $year) { ForEach(years, id: \.self) { Text(String($0)).tag($0) } }
                    .pickerStyle(.segmented)
            }
            if s.rides == 0 {
                Text(L("yr.empty")).foregroundStyle(Theme.fg2).frame(maxWidth: .infinity).padding(24).pane()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    CapLabel(L("yr.km"))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(nf(s.km)).font(.num(54))
                        Text("km").font(.title3).foregroundStyle(Theme.fg3)
                    }
                    Text(L("yr.earth", ["p": nf(s.km / 40_075 * 100, 1)])).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(18).pane(tint: Theme.violet)

                Grid(horizontalSpacing: 12, verticalSpacing: 14) {
                    GridRow {
                        KV(label: L("yr.rides"), value: "\(s.rides)")
                        KV(label: L("yr.hours"), value: nf(s.hours, 1), unit: " h")
                        KV(label: L("yr.avg"), value: nf(s.avgSpeed, 1), unit: " km/h")
                    }
                    GridRow {
                        KV(label: L("yr.max"), value: nf(s.maxSpeed, 1), unit: " km/h")
                        KV(label: L("yr.longest"), value: nf(s.longestKm, 1), unit: " km")
                        KV(label: "kWh", value: nf(s.kWh, 1))
                    }
                }
                .padding(16).pane()

                VStack(alignment: .leading, spacing: 10) {
                    CapLabel(L("yr.months"))
                    Chart(Array(s.months.enumerated()), id: \.offset) { i, km in
                        BarMark(x: .value("m", i), y: .value("km", km), width: .ratio(0.7))
                            .foregroundStyle(i == s.busiestMonth ? Theme.red2.gradient : Theme.cyan.gradient)
                            .cornerRadius(5)
                    }
                    .chartXScale(domain: -0.5...11.5)
                    .chartXAxis {
                        AxisMarks(values: Array(0..<12)) { v in
                            AxisValueLabel { if let i = v.as(Int.self) { Text(Calendar.current.veryShortMonthSymbols[i]) } }
                        }
                    }
                    .frame(height: 150)
                }
                .padding(16).pane()

                VStack(alignment: .leading, spacing: 10) {
                    if let m = s.busiestMonth {
                        row("calendar", L("yr.month", ["m": Calendar.current.monthSymbols[m], "k": nf(s.months[m])]))
                    }
                    if s.streak > 1 { row("flame.fill", L("yr.streak", ["n": "\(s.streak)"])) }
                    if let w = s.wheel { row("circle.circle.fill", L("yr.wheel", ["w": w])) }
                    row("bolt.fill", L("yr.energy", ["e": nf(s.kWh, 1)]))
                }
                .padding(16).pane()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}

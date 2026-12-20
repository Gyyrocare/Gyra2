import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct GyraWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MyWheelWidget()
        GarageWidget()
        RideLiveActivity()
        LightControl()
        ShareLocationControl()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { .init(date: .now, snap: .placeholder) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) { completion(.init(date: .now, snap: SharedStore.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timeline(entries: [.init(date: .now, snap: SharedStore.load())], policy: .after(.now.addingTimeInterval(1800))))
    }
}

// MARK: - « Ma roue » : batterie et km de la semaine (accueil + verrouillage)

struct MyWheelWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "be.gyrocare.gyra.mywheel", provider: SnapshotProvider()) { e in
            MyWheelView(snap: e.snap).containerBackground(for: .widget) { Theme.ink2 }
        }
        .configurationDisplayName(L("wid.my"))
        .description(L("wid.myB"))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct MyWheelView: View {
    @Environment(\.widgetFamily) private var family
    let snap: WidgetSnapshot
    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: snap.battery, in: 0...100) { Image(systemName: "bolt.fill") } currentValueLabel: { Text(nf(snap.battery)) }
                .gaugeStyle(.accessoryCircularCapacity)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(snap.model).font(.headline)
                Text("\(nf(snap.battery)) % · \(nf(snap.rangeKm)) km")
                Text("\(nf(snap.weekKm)) km \(L("wid.week"))").foregroundStyle(.secondary)
            }
        case .accessoryInline:
            Text("\(snap.model) \(nf(snap.battery)) %")
        case .systemMedium:
            HStack(spacing: 16) {
                ring
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text(snap.model).font(.headline); Spacer(); if snap.limit > 0 { limitPill } }
                    HStack(spacing: 14) {
                        stat(L("st.range"), "\(nf(snap.rangeKm))", "km")
                        stat(L("wid.week"), "\(nf(snap.weekKm))", "km")
                    }
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(L("wid.my").uppercased()).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Theme.fg2)
                ring
                Text("\(nf(snap.weekKm)) km ").font(.caption.bold()) + Text(L("wid.week")).font(.caption).foregroundStyle(Theme.fg3)
            }
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.1), lineWidth: 8)
            Circle().trim(from: 0, to: snap.battery / 100).stroke(Theme.battery(snap.battery), style: .init(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(nf(snap.battery))%").font(.num(18))
        }
        .frame(width: 70, height: 70)
    }

    private var limitPill: some View {
        HStack(spacing: 4) { Image(systemName: "bell"); Text(nf(snap.limit)).font(.caption.bold()) }
            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.red.opacity(0.15), in: Capsule()).foregroundStyle(Theme.red2)
    }

    private func stat(_ l: String, _ v: String, _ u: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(l.uppercased()).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.fg3)
            HStack(alignment: .firstTextBaseline, spacing: 2) { Text(v).font(.num(22)); Text(u).font(.caption2).foregroundStyle(Theme.fg3) }
        }
    }
}

// MARK: - « Mon garage » : toutes les roues

struct GarageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "be.gyrocare.gyra.garage", provider: SnapshotProvider()) { e in
            VStack(alignment: .leading, spacing: 8) {
                Text(L("wid.garage").uppercased()).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Theme.fg2)
                ForEach(e.snap.garage, id: \.model) { w in
                    HStack {
                        Text(w.model).font(.subheadline.bold())
                        if w.charging { Image(systemName: "bolt.fill").foregroundStyle(Theme.warn) }
                        Spacer()
                        Text("\(nf(w.battery)) %").font(.num(15))
                    }
                }
                Spacer(minLength: 0)
            }
            .containerBackground(for: .widget) { Theme.ink2 }
        }
        .configurationDisplayName(L("wid.garage"))
        .description(L("wid.garageB"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Live Activity et Dynamic Island

private extension GyraActivityAttributes.ContentState {
    var pwmLabel: String {
        guard pwmKnown == true else { return "PWM —" }
        return "PWM " + (pwmEstimated == true ? "≈ " : "") + nf(100 - margin) + " %"
    }
}

struct RideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GyraActivityAttributes.self) { ctx in
            RideActivityView(ctx: ctx)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading) {
                        Text(nf(s.speed)).font(.num(38, .semibold, width: .compressed))
                        Text("km/h").font(.caption2).foregroundStyle(Theme.fg3)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing) {
                        Text("\(nf(s.battery))%").font(.num(30)).foregroundStyle(Theme.battery(s.battery))
                        Text(s.pwmLabel).font(.caption2).foregroundStyle(s.pwmKnown == true && s.pwmEstimated != true ? Theme.margin(s.margin) : Theme.fg2)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack { Text(s.pwmLabel); Spacer(); Text(s.rangeKm.map { "≈ " + nf($0) + " km" } ?? "—") }.font(.caption)
                }
            } compactLeading: {
                HStack(spacing: 3) { Image(systemName: s.charging ? "bolt.fill" : "gauge.with.dots.needle.67percent"); Text(nf(s.speed)).font(.num(14)) }
                    .foregroundStyle(Theme.cyan)
            } compactTrailing: {
                Text("\(nf(s.battery))%").font(.num(14)).foregroundStyle(Theme.battery(s.battery))
            } minimal: {
                Text(nf(s.speed)).font(.num(13)).foregroundStyle(Theme.cyan)
            }
            .keylineTint(Theme.red)
        }
        // Apple Watch (watchOS 11) : la Live Activity s’affiche dans le Smart Stack, avec ses boutons.
        .supplementalActivityFamilies([.small])
    }
}

/// Écran verrouillé (iPhone) et Apple Watch : vitesse, batterie, klaxon et alerte au groupe.
struct RideActivityView: View {
    let ctx: ActivityViewContext<GyraActivityAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        let s = ctx.state
        if family == .small {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .lastTextBaseline) {
                    Text(nf(s.speed)).font(.num(30, .semibold, width: .compressed))
                    Text("km/h").font(.caption2).foregroundStyle(Theme.fg3)
                    Spacer()
                    Text("\(nf(s.battery))%").font(.num(18)).foregroundStyle(Theme.battery(s.battery))
                }
                Text(s.pwmLabel).font(.caption2.bold()).foregroundStyle(Theme.fg2)
                if let left = s.routeLeftKm {
                    HStack(spacing: 4) {
                        Image(systemName: s.offRoute == true ? "exclamationmark.triangle.fill" : "location.north.line.fill")
                        Text(s.offRoute == true ? L("wt.off") : "\(nf(left, 1)) km")
                        if let p = s.routeProgress { Spacer(); Text("\(nf(p * 100)) %") }
                    }
                    .font(.caption2.weight(.semibold)).foregroundStyle(s.offRoute == true ? Theme.warn : Theme.cyan)
                }
                if let n = s.leaderName, let d = s.leaderDistance {
                    HStack(spacing: 4) {
                        Image(systemName: "crown.fill").foregroundStyle(Theme.warn)
                        Text("\(n) · \(d < 1000 ? "\(Int(d)) m" : String(format: "%.1f km", d / 1000))").lineLimit(1)
                    }
                    .font(.caption2)
                }
                HStack(spacing: 6) {
                    Button(intent: GroupAlertIntent()) { Image(systemName: "exclamationmark.triangle.fill").frame(maxWidth: .infinity) }
                        .tint(Theme.red)
                }
                .font(.caption)
            }
            .padding(6)
            .activityBackgroundTint(Color(hex: 0x0A0C10))
        } else {
            VStack(spacing: 10) {
                HStack {
                    Text(ctx.attributes.wheelName).font(.headline)
                    Spacer()
                    Text(s.pwmLabel).font(.caption.bold()).foregroundStyle(s.pwmKnown == true && s.pwmEstimated != true ? Theme.margin(s.margin) : Theme.fg2)
                }
                HStack(alignment: .lastTextBaseline) {
                    Text(nf(s.speed)).font(.num(44, .semibold, width: .compressed))
                    Text("km/h").font(.caption).foregroundStyle(Theme.fg3)
                    Spacer()
                    Text("\(nf(s.battery)) %").font(.num(24))
                }
                ProgressView(value: s.battery, total: 100).tint(Theme.battery(s.battery))
                HStack(spacing: 10) {
                    if let r = s.rangeKm { Label("\(nf(r)) km", systemImage: "road.lanes") }
                    if let t = s.temperature, t > 0 { Label("\(nf(t)) °C", systemImage: "thermometer.medium") }
                    if let left = s.routeLeftKm {
                        Label(s.offRoute == true ? L("wt.off") : "\(nf(left, 1)) km", systemImage: "location.north.line.fill")
                            .foregroundStyle(s.offRoute == true ? Theme.warn : Theme.cyan)
                    }
                    if let n = s.leaderName, let d = s.leaderDistance {
                        Label("\(n) \(d < 1000 ? "\(Int(d)) m" : String(format: "%.1f km", d / 1000))", systemImage: "crown.fill")
                            .foregroundStyle(Theme.warn).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2)
                HStack(spacing: 8) {
                    Button(intent: GroupAlertIntent()) { Label(L("watch.alert"), systemImage: "exclamationmark.triangle.fill").frame(maxWidth: .infinity) }
                        .tint(Theme.red)
                }
                .font(.caption.weight(.semibold))
            }
            .padding(16)
            .activityBackgroundTint(Color(hex: 0x0A0C10))
            .activitySystemActionForegroundColor(Theme.fg)
        }
    }
}

// MARK: - Centre de contrôle (iOS 18)

struct LightControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "be.gyrocare.gyra.light") {
            ControlWidgetButton(action: ToggleLightIntent()) { Label(L("ctl.light"), systemImage: "headlight.high.beam.fill") }
        }
        .displayName("Phare")
    }
}

struct ShareLocationControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "be.gyrocare.gyra.share") {
            ControlWidgetButton(action: ShareLocationIntent()) { Label(L("cc.share"), systemImage: "location.fill") }
        }
        .displayName("Partager ma position")
    }
}

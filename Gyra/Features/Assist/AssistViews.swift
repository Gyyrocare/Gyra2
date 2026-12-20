import Charts
import SwiftUI

// MARK: - Client : demander l’assistance

struct AssistView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let a = app.assist
        ScreenScroll {
            LargeTitle(title: L("as.title"), subtitle: L("as.lead"))

            switch a.phase {
            case .off, .failed:
                if case .failed(let msg) = a.phase {
                    Label(msg, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Theme.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                infoList
                if !app.hasWheel {
                    // Sans roue, l’atelier voit quand même l’appli ; le bridage s’appliquera à la première roue connectée.
                    Label(L("as.noWheel"), systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.fg2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    a.start(name: app.account.user?.display ?? app.intercom.riderName,
                            wheel: app.hasWheel ? app.currentWheel.displayName : L("wh.none"))
                } label: { Label(L("as.start"), systemImage: "person.wave.2.fill") }
                .buttonStyle(.gyraPrimary)
                if let last = a.lastAction { Text(last).font(.caption).foregroundStyle(Theme.fg2) }

            case .opening:
                ProgressView().frame(maxWidth: .infinity).padding(30)

            case .waiting:
                codeCard
                HStack(spacing: 10) {
                    ProgressView()
                    Text(L("as.waiting")).font(.subheadline).foregroundStyle(Theme.fg2)
                }
                stopButton

            case .active(let workshop):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        IconTile(icon: "checkmark.shield.fill", tone: .ok)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("as.activeT", ["w": workshop])).font(.headline)
                            if let t = a.lastSent { Text(L("as.sentAt", ["h": clockString(t, seconds: true)])).font(.caption).foregroundStyle(Theme.fg3) }
                        }
                    }
                    if let last = a.lastAction { Text(last).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.cyan) }
                    if let e = a.expires { Text(L("as.until", ["h": clockString(e)])).font(.caption).foregroundStyle(Theme.fg2) }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading).pane()
                infoList
                stopButton
            }
        }
    }

    private var codeCard: some View {
        let code = app.assist.code ?? ""
        let shown = code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code
        return VStack(spacing: 10) {
            CapLabel(L("as.codeT"))
            Text(shown).font(.system(size: 44, weight: .bold, design: .monospaced)).textSelection(.enabled)
            if let e = app.assist.expires { Text(L("as.codeValid", ["h": clockString(e)])).font(.caption).foregroundStyle(Theme.fg2) }
            HStack {
                Button { UIPasteboard.general.string = shown; app.toast(.ok, "doc.on.doc", L("as.copied")) } label: {
                    Label(L("as.copy"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.gyraSecondary)
                ShareLink(item: L("as.shareText", ["c": shown])) { Label(L("as.send"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(.gyraSecondary)
            }
            Text(L("as.codeB")).font(.caption).foregroundStyle(Theme.fg3).multilineTextAlignment(.center)
        }
        .padding(20).frame(maxWidth: .infinity).pane()
    }

    private var infoList: some View {
        GroupedList {
            ListRow(icon: "battery.75percent", tone: .ok, title: L("as.shareBat"), subtitle: L("as.shareBatB"))
            ListRow(icon: "waveform.path.ecg", tone: .warn, title: L("as.shareBox"), subtitle: L("as.shareBoxB"))
            ListRow(icon: "lock.fill", tone: .red, title: L("as.shareLock"), subtitle: L("as.shareLockB"))
            ListRow(icon: "location.slash.fill", title: L("as.noLoc"), subtitle: L("as.noLocB"))
        }
    }

    private var stopButton: some View {
        Button(role: .destructive) { app.assist.stop() } label: { Label(L("as.stop"), systemImage: "xmark.circle.fill") }
            .buttonStyle(.gyraSecondary)
    }
}

// MARK: - Atelier (menu caché)

struct WorkshopAssistSection: View {
    @Environment(AppState.self) private var app
    @State private var code = ""
    @State private var name = WorkshopAssist.workshopName
    @State private var error: String?

    var body: some View {
        let wa = app.workshopAssist
        SectionHeader(title: L("as.admin"))
        VStack(alignment: .leading, spacing: 10) {
            Text(L("as.adminB")).font(.subheadline).foregroundStyle(Theme.fg2)
            HStack {
                TextField(L("as.adminName"), text: $name)
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                    .onSubmit { WorkshopAssist.workshopName = name }
            }
            HStack {
                TextField(L("as.adminCode"), text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                Button {
                    WorkshopAssist.workshopName = name
                    Task {
                        error = await wa.claim(code)
                        if error == nil { code = "" }
                    }
                } label: { if wa.busy { ProgressView() } else { Text(L("as.open")) } }
                .buttonStyle(.gyraPrimary).frame(width: 120)
                .disabled(code.filter { $0.isLetter || $0.isNumber }.count != 8 || wa.busy)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
        }
        .padding(16).pane()

        if !wa.sessions.isEmpty {
            GroupedList {
                ForEach(wa.sessions) { s in
                    NavRow(icon: "person.wave.2.fill", tone: s.state == nil ? .neutral : .ok, title: "\(s.name) · \(s.wheel)",
                           subtitle: s.updated.map { L("as.updated", ["h": clockString($0, seconds: true)]) } ?? L("as.noState")) {
                        WorkshopAssistDetail(code: s.code)
                    }
                }
            }
        }
    }
}

struct WorkshopAssistDetail: View {
    @Environment(AppState.self) private var app
    let code: String
    @State private var confirmLock = false
    @State private var selected: AssistIncident?

    var body: some View {
        let wa = app.workshopAssist
        let s = wa.sessions.first { $0.code == code }
        ScreenScroll {
            LargeTitle(title: s?.name ?? L("as.title"), subtitle: s?.wheel)
            if let st = s?.state {
                Pill(text: st.connected ? L("as.wheelOn") : L("as.wheelOff"), tone: st.connected ? .ok : .warn, icon: "dot.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity, alignment: .leading)
                GroupedList {
                    ListRow(icon: "battery.75percent", tone: .ok, title: L("bat.title"), value: "\(nf(st.battery)) % · \(nf(st.voltage, 1)) V")
                    ListRow(icon: "heart.fill", tone: .red, title: L("bat.health"), value: "\(nf(st.healthPct)) % · \(nf(st.resistance)) mΩ")
                    if let lo = st.cellMin, let hi = st.cellMax {
                        ListRow(icon: "square.grid.3x3.fill", title: L("cells.gap"), value: "\(nf(lo, 3))–\(nf(hi, 3)) V · \(nf((hi - lo) * 1000)) mV")
                    }
                    ListRow(icon: "thermometer.medium", title: L("st.temp"), value: "\(nf(st.temperature)) °C")
                    ListRow(icon: "road.lanes", title: L("hb.odo"), value: "\(nf(st.odometer)) km")
                    ListRow(icon: "cpu", tone: st.errorCode == nil ? .neutral : .crit, title: L("as.err"), value: st.errorCode ?? "—")
                    ListRow(icon: st.locked ? "lock.fill" : "lock.open.fill", tone: st.locked ? .ok : .warn, title: L("br.title"),
                            value: st.locked ? "\(nf(st.lockLimit ?? 25)) km/h" : L("lock.offShort"))
                    ListRow(icon: "exclamationmark.shield.fill", tone: st.unlockAttempts > 0 ? .crit : .neutral, title: L("hb.unl"), value: "\(st.unlockAttempts)")
                    ListRow(icon: "number", title: L("cert.sn"), value: st.serial)
                }

                SectionHeader(title: L("bb.title"))
                if st.incidents.isEmpty {
                    ListRow(icon: "checkmark", tone: .ok, title: L("as.noInc"))
                } else {
                    GroupedList {
                        ForEach(st.incidents) { i in
                            Button { selected = i } label: {
                                ListRow(icon: "waveform.path.ecg", tone: .warn, title: L("cause.\(i.cause)"),
                                        subtitle: "\(dateString(i.date, "d MMM HH:mm")) · \(nf(i.speed)) km/h · \(nf(i.g, 1)) g",
                                        value: i.window == nil ? nil : L("as.boxReady"))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(spacing: 10) {
                    Button { wa.send(.refresh, to: code) } label: { Label(L("as.refresh"), systemImage: "arrow.clockwise") }
                        .buttonStyle(.gyraSecondary)
                    Button { wa.send(.blackbox, to: code) } label: { Label(L("as.getBox"), systemImage: "waveform.path.ecg") }
                        .buttonStyle(.gyraSecondary)
                    if !st.locked {
                        Button { confirmLock = true } label: { Label(L("as.lock"), systemImage: "lock.fill") }
                            .buttonStyle(.gyraPrimary)
                    }
                    Button(role: .destructive) { wa.send(.end, to: code) } label: { Label(L("as.end"), systemImage: "xmark.circle") }
                        .buttonStyle(.gyraSecondary)
                }
            } else {
                HStack(spacing: 10) { ProgressView(); Text(L("as.noState")).foregroundStyle(Theme.fg2) }
                Button(L("as.refresh")) { wa.send(.refresh, to: code) }.buttonStyle(.gyraSecondary)
            }
        }
        .confirmationDialog(L("as.lockT", ["n": s?.name ?? ""]), isPresented: $confirmLock, titleVisibility: .visible) {
            Button(L("lock.askGo", ["v": "25"]), role: .destructive) {
                wa.send(.lock, to: code, limit: 25)
                app.toast(.ok, "lock.fill", L("as.lockSent"))
            }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text(L("as.lockB")) }
        .sheet(item: $selected) { i in BlackBoxChart(incident: i).presentationDetents([.medium, .large]) }
    }
}

struct BlackBoxChart: View {
    let incident: AssistIncident
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("cause.\(incident.cause)")).font(.title3.bold())
            Text(dateString(incident.date, "EEEE d MMMM HH:mm:ss")).font(.subheadline).foregroundStyle(Theme.fg2)
            if let w = incident.window, !w.isEmpty {
                // ~2 points par seconde : l’axe va de −60 s à +10 s autour de l’incident.
                let pts = Array(w.enumerated())
                let step = 70.0 / Double(max(1, w.count))
                Chart {
                    ForEach(pts, id: \.offset) { i, v in
                        LineMark(x: .value("s", Double(i) * step - 60), y: .value("km/h", v[0]), series: .value("k", "speed"))
                            .foregroundStyle(Theme.cyan)
                        LineMark(x: .value("s", Double(i) * step - 60), y: .value("PWM", v.count > 1 ? v[1] : 0), series: .value("k", "pwm"))
                            .foregroundStyle(Theme.red)
                    }
                    RuleMark(x: .value("s", 0)).foregroundStyle(Theme.warn).lineStyle(.init(dash: [4, 4]))
                }
                .chartXAxisLabel("s")
                .frame(height: 220)
                HStack(spacing: 16) {
                    Label(L("as.speed"), systemImage: "circle.fill").foregroundStyle(Theme.cyan)
                    Label("PWM %", systemImage: "circle.fill").foregroundStyle(Theme.red)
                }
                .font(.caption)
            } else {
                Text(L("as.boxAsk")).font(.subheadline).foregroundStyle(Theme.fg2)
            }
            Spacer()
        }
        .padding(20)
    }
}

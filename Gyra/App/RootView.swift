import SwiftUI

/// Cinq onglets (barre flottante en verre), bandeaux d’alerte et écrans plein écran.
struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        ZStack(alignment: .top) {
            TabView(selection: $app.selectedTab) {
                Tab(L("tab.ride"), systemImage: "gauge.with.dots.needle.67percent", value: 0) { NavigationStack { RideView() } }
                Tab(L("tab.map"), systemImage: "map", value: 1) { NavigationStack { MapScreen() } }
                Tab(L("tab.trips"), systemImage: "point.topleft.down.to.point.bottomright.curvepath", value: 2) { NavigationStack { TripsView() } }
                Tab(L("tab.club"), systemImage: "person.2", value: 3) { NavigationStack { ClubView() } }
                    .badge(app.chat.dmUnread)
                Tab(L("tab.garage"), systemImage: "wrench.and.screwdriver", value: 4) { NavigationStack { GarageView() } }
            }
            .tint(Theme.cyan)
            .modifier(StableTabBar())

            VStack(spacing: 6) {
                GroupAlertBanner()
                ToastStack(toasts: app.toasts)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)

            if app.telemetry.margin < 20, app.isRiding {
                Rectangle().fill(Theme.red.opacity(0.18)).ignoresSafeArea().allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .fullScreenCover(item: Binding(get: { app.overlay.map(OverlayBox.init) }, set: { app.overlay = $0?.overlay })) { box in
            switch box.overlay {
            case .fall(let started): FallView(started: started)
            case .panic: PanicView()
            case .handlebar: HandlebarView()
            case .police: PoliceView()
            case .onboarding: OnboardingView()
            case .pin: PinPadView()
            }
        }
        .confirmationDialog("Ajouter une alerte de vitesse Gyra ?", isPresented: $app.askLock, titleVisibility: .visible) {
            Button("Alerte à 25 km/h") { app.setPersonalLimit(25) }
            Button(L("lock.later"), role: .cancel) {}
        } message: { Text("Ce seuil local ne modifie pas la vitesse maximale du moteur. Une alerte plus basse reste prioritaire.") }
        .sheet(isPresented: $app.showUpdate) {
            NavigationStack { UpdateView() }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $app.showWheelPicker) { WheelPickerSheet().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $app.voltageAsk) { VoltageSheet().presentationDetents([.medium, .large]) }
        .sheet(item: $app.smsDraft) { d in
            MessageComposer(recipients: d.recipients, body: d.body) { app.smsDraft = nil }.ignoresSafeArea()
        }
        .animation(.smooth, value: app.telemetry.margin < 20)
    }
}

/// Rend `Overlay` utilisable par `fullScreenCover(item:)`.
struct OverlayBox: Identifiable {
    let overlay: Overlay
    var id: String {
        switch overlay {
        case .fall: "fall"
        case .panic: "panic"
        case .handlebar: "handlebar"
        case .police: "police"
        case .onboarding: "onboarding"
        case .pin: "pin"
        }
    }
}

/// iOS 26 : garder les cinq destinations visibles pendant le défilement.
struct StableTabBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.tabBarMinimizeBehavior(.never) } else { content }
    }
}

struct ToastStack: View {
    let toasts: [Toast]
    var body: some View {
        VStack(spacing: 8) {
            ForEach(toasts) { t in
                HStack(alignment: .top, spacing: 12) {
                    IconTile(icon: t.icon, tone: t.tone, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 14, weight: .semibold))
                        if !t.body.isEmpty { Text(t.body).font(.system(size: 13)).foregroundStyle(Theme.fg2) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .pane(22)
                .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Bandeau rouge en haut de l’écran : un membre du groupe a un problème (ou ma propre alerte en cours).
struct GroupAlertBanner: View {
    @Environment(AppState.self) private var app
    var body: some View {
        VStack(spacing: 6) {
            ForEach(app.tracking.groupAlerts) { m in
                Button {
                    app.followMember = m.id
                    app.selectedTab = 1
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").symbolEffect(.pulse)
                        Text(L("alert.from", ["n": m.name, "k": L("alert.\(m.alert ?? "help")"), "d": app.distanceText(to: m)]))
                            .font(.subheadline.bold()).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(L("alert.join")).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.white.opacity(0.2), in: Capsule())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.crit, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            if let mine = app.myAlert {
                HStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right").symbolEffect(.pulse)
                    Text(L("alert.mine", ["k": L("alert.\(mine)")])).font(.subheadline.bold()).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(L("alert.cancel")) { app.clearAlert() }.font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 4).background(.white.opacity(0.2), in: Capsule())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.warn, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

/// Bouton « Alerte au groupe » : choisir le problème, les autres membres sont prévenus.
struct GroupAlertButton: View {
    @Environment(AppState.self) private var app
    @State private var choose = false
    var body: some View {
        Button {
            if app.myAlert != nil { app.clearAlert() } else { choose = true }
        } label: {
            Label(app.myAlert != nil ? L("alert.cancel") : L("alert.button"),
                  systemImage: app.myAlert != nil ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        .buttonStyle(GyraButtonStyle(kind: app.myAlert != nil ? .secondary : .primary))
        .confirmationDialog(L("alert.chooseT"), isPresented: $choose, titleVisibility: .visible) {
            ForEach(AppState.alertKinds, id: \.self) { k in
                Button(L("alert.\(k)"), role: k == "fall" || k == "help" ? .destructive : nil) { app.raiseAlert(k) }
            }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text(L("alert.chooseB")) }
    }
}

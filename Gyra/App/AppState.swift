import AVFoundation
import UIKit
import CoreLocation
import MapKit
import Foundation
import Observation
import SwiftData
import SwiftUI

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var tone: Tone = .cyan
    var icon: String
    var title: String
    var body: String = ""
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

struct SMSDraft: Identifiable {
    let id = UUID()
    var recipients: [String]
    var body: String
}

enum Overlay: Equatable {
    case fall(Date), panic, handlebar, police, onboarding, pin
}

/// État central de l’appli : relie la roue, le bridage, la batterie, les trajets, la sécurité et Siri.
@MainActor
@Observable
final class AppState: GyraIntentHandling {
    // Réglages persistants
    var settings = SettingsStore.load() {
        didSet {
            SettingsStore.save(settings)
            if oldValue.shareLocationWhenConnected && !settings.shareLocationWhenConnected {
                leading = false
                tracking.iLead = false
                tracking.stopSharing()
            }
            if settings.knownWheels != oldValue.knownWheels {
                wheel.updateGarage(settings.knownWheels)
            }
            // Annonces vocales coupées ou remises tout de suite (pas seulement au prochain lancement).
            if voice.enabled != settings.voiceOn { voice.enabled = settings.voiceOn }
        }
    }
    var language: AppLanguage = L10n.language { didSet { L10n.language = language } }

    // Services
    let wheel = WheelManager()
    let location = LocationService()
    let limiter = SpeedLimiter()
    let zones = ZoneService()
    let battery = BatteryModel()
    private(set) var rideEnergy = RideEnergy()
    func resetRideEnergy() {
        rideEnergy = RideEnergy()
        lastSpokenKm = 0
        lastSpokenMinute = 0
    }
    let recorder = TripRecorder()
    let journal = RideJournal()
    let diagnostics = LinkDiagnostics()
    let fall = FallDetector()
    let emergency = EmergencyService()
    let sound = SoundEngine()
    let voice = VoiceAnnouncer()
    let hazardWatcher = HazardWatcher()
    let roadInfo = RoadInfoService()
    let weather = WeatherService()
    /// Fonctions communautaires et de suivi : sur MQTT (voir TrackingHub).
    let cloud: GyraCloud
    let liveActivity = LiveActivityService()
    let widgets = WidgetPublisher()
    let morse = MorseSOS()
    let intercom = IntercomService()
    let tracking = TrackingHub()
    let updates = UpdateService()
    let account = AccountService()
    /// Assistance à distance : côté client (partage) et côté atelier (menu caché).
    let assist = AssistService()
    let workshopAssist = WorkshopAssist()
    let chat = ChatService()
    let community = CommunityService()
    /// Profils publics des membres et duels.
    let profiles = ProfileService()
    /// Clubs régionaux, photos de sortie et sauvegarde.
    let clubs = ClubService()
    /// Territoire des clubs (hexagones gagnés en roulant).
    let territory = TerritoryService()
    private(set) var backupInfo: (size: Int, date: Date?)?
    /// Mode « suis-moi » : guidage vocal derrière le guide du groupe.
    let guide = GuideCoach()
    private(set) var guidingName: String?
    /// Prévision d’autonomie suivie en roulant : destination et pourcentage prévu à l’arrivée.
    private(set) var rangeWatch: RangePlan?
    @ObservationIgnored private var routeEnergy = RideEnergy()
    private(set) var rangeRate: Double?
    /// Tracé GPX reçu d’une autre appli (Komoot…), en attente d’import.
    var incomingGPX: IncomingGPX?
    /// Dernier tracé importé : la carte propose de l’enregistrer pour la communauté ou d’en faire une sortie.
    var importedRoute: StoredRoute?
    /// Balade suivie : tracé partagé + groupe en direct (positions, vitesse, batterie, intercom).
    private(set) var balade: (rideID: String, title: String)?
    private(set) var rangeArrival: Double?
    private(set) var rangeRemaining: Double?
    private(set) var rangeAlong = 0.0
    @ObservationIgnored private var rangeLoop: Task<Void, Never>?
    @ObservationIgnored private var rangeSaid: Int?
    /// Parcours partagé suivi en ce moment (guidage vocal, progression).
    private(set) var activeRoute: CommunityService.RouteDetail?
    private(set) var routeProgress: Double = 0
    private(set) var offRoute = false
    @ObservationIgnored private var routeLoop: Task<Void, Never>?
    private(set) var routeIndex = 0
    @ObservationIgnored private var routeAnnounced: Set<Int> = []
    @ObservationIgnored private var lastOffRouteSay = Date.distantPast
    @ObservationIgnored private var groupSaid: [UUID: (dist: Double, date: Date)] = [:]
    @ObservationIgnored private var lowBatSaid: Set<UUID> = []
    /// Annonces vocales du groupe pendant une sortie (distance, batterie faible).
    var groupVoice: Bool {
        get { SharedStore.defaults.object(forKey: "gyra.groupVoice") as? Bool ?? true }
        set { SharedStore.defaults.set(newValue, forKey: "gyra.groupVoice") }
    }
    /// Mon alerte de groupe en cours.
    private(set) var myAlert: String?
    @ObservationIgnored private var alertLoop: Task<Void, Never>?
    /// Change quand un bridage définitif est posé ou retiré (les bridages vivent à part des réglages).
    private(set) var locksVersion = 0
    /// Nouvelle roue connectée : proposer le bridage définitif.
    var askLock = false
    var showUpdate = false
    /// Membre à suivre sur la carte (ouvert depuis le Club).
    var followMember: UUID?
    @ObservationIgnored var modelContext: ModelContext?

    // État visible
    private(set) var telemetry = Telemetry()
    private(set) var truePercent: Double = 0
    private(set) var rangeKm: Double = 0
    private(set) var limit: Double = 25
    private(set) var zoneLabel: String?
    private(set) var isRiding = false
    private(set) var weatherReport: WeatherReport?
    private(set) var rainSoon = false
    private(set) var helmetConnected = false
    private(set) var helmetPolicy = HelmetAlertPolicy()
    private(set) var helmetReference: Double?
    private var helmetSince: Date?
    var helmetAutomation = UserDefaults.standard.bool(forKey: "helmet.lk.auto") {
        didSet {
            UserDefaults.standard.set(helmetAutomation, forKey: "helmet.lk.auto")
            if !helmetAutomation { wheel.resetHelmetTilt() }
        }
    }
    private var helmetUID = UserDefaults.standard.string(forKey: "helmet.x1.uid")

    private var x1Output: AVAudioSessionPortDescription? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
                && !$0.uid.isEmpty && HelmetAlertPolicy.matches($0.portName)
        }
    }

    func refreshHelmet(pair: Bool = false) {
        let output = x1Output
        if pair, let output {
            settings.workshop.allowHelmetUnlock = true
            helmetUID = output.uid
            UserDefaults.standard.set(output.uid, forKey: "helmet.x1.uid")
        }
        let active = output != nil && output?.uid == helmetUID
        if active != helmetConnected || pair { helmetSince = active ? .now : nil }
        helmetConnected = active
    }

    var helmetStatus: String {
        if helmetUID == nil { return "Sélectionne le X1 Plus comme sortie audio Bluetooth puis associe-le." }
        if !settings.workshop.allowHelmetUnlock { return "Alerte désactivée" }
        if !wheel.physicalConnection { return "X1 Plus associé · en attente de roue" }
        if helmetPolicy.pending { return "Changement en attente de 3 s à l’arrêt" }
        return helmetConnected ? "X1 Plus actif · alertes habituelles" : "X1 Plus absent · alerte à 25 km/h"
    }
    let monitor = RideMonitor()
    var overlay: Overlay?
    func pulse(_ category: String = "") {
        let defaults = UserDefaults.standard
        let custom = defaults.string(forKey: "gyra.haptic." + category)
        let style = (custom == nil || custom == "default") ? (defaults.string(forKey: "gyra.haptic") ?? "warning") : custom
        guard style != "off" else { return }
        if style == "light" { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        else { UINotificationFeedbackGenerator().notificationOccurred(style == "strong" ? .error : .warning) }
    }
    var toasts: [Toast] = []
    var workshopUnlocked = false
    var openWorkshop = false
    /// Roue déclarée volée (mémorisé : la recherche continue après un redémarrage).
    var stolen = SharedStore.defaults.bool(forKey: "gyra.stolen") {
        didSet { SharedStore.defaults.set(stolen, forKey: "gyra.stolen") }
    }
    /// Suivi à distance par l’atelier Gyrocare (chiffré pour l’atelier seulement).
    var fleetSharing: Bool {
        get { SharedStore.defaults.object(forKey: "gyra.fleetShare") as? Bool ?? true }
        set { SharedStore.defaults.set(newValue, forKey: "gyra.fleetShare") }
    }
    var lightOn = false
    var smsDraft: SMSDraft?
    var showWheelPicker = false
    /// Demande de la tension de la roue (première connexion).
    var voltageAsk = false
    var selectedTab = 0

    @ObservationIgnored private var lastTelemetry: (Date, Double)?
    @ObservationIgnored private var lastSpokenKm = 0
    @ObservationIgnored private var lastSpokenMinute = 0
    @ObservationIgnored private var nextPhoneCheck = Date.distantPast
    @ObservationIgnored private var phoneWarned = false
    @ObservationIgnored private var enabledPhoneMonitor = false
    @ObservationIgnored private var beepTimer = Date.distantPast
    @ObservationIgnored private var tripCloser: Task<Void, Never>?
    @ObservationIgnored private var home = GoingHome()
    @ObservationIgnored private var lastSweep = Date.distantPast
    @ObservationIgnored private var speedWarning = SpeedWarning()
    @ObservationIgnored private var warnedPWM = false
    @ObservationIgnored private var warnedHeat = false
    @ObservationIgnored private var warnedAmps = false
    @ObservationIgnored private var warnedCharge = false
    @ObservationIgnored private var recordingWheel: UUID?
    @ObservationIgnored private var recordingName = ""
    @ObservationIgnored private var lostAt: Date?
    @ObservationIgnored private var chargeStart: Date?
    private(set) var chargeETA: TimeInterval?
    @ObservationIgnored private var warnedHome = false
    @ObservationIgnored private var proximityFar: Date?
    @ObservationIgnored private var pendingSoftPedals = false
    @ObservationIgnored private var nextWidgetUpdate = Date.distantPast

    var currentWheel: KnownWheel {
        if wheel.state == .demo { return Self.demoWheel }
        return settings.knownWheels.first { $0.id == settings.currentWheelID } ?? settings.knownWheels.first ?? Self.noWheel
    }

    /// Une vraie roue a déjà été connectée (ou la roue simulée tourne).
    var hasWheel: Bool { wheel.state == .demo || !settings.knownWheels.isEmpty }
    /// La roue envoie des données en ce moment.
    var isConnected: Bool { wheel.state == .connected || wheel.state == .demo }

    /// Remplaçant tant qu’aucune roue n’a été connectée : aucun chiffre inventé.
    static var noWheel: KnownWheel {
        KnownWheel(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, name: "", brand: .leaperkim, model: L("wh.none"),
                   cells: 36, capacityWh: 2400, serial: "—", odometerKm: 0, lastBattery: 0, lastSeen: .now, kmhPerVolt: 0.6)
    }

    static let demoWheel = KnownWheel(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A11E")!, name: "LK Lynx S",
                                      brand: .leaperkim, model: "Lynx S", cells: 36, capacityWh: 2700, serial: "LK-LYS-24-08817",
                                      odometerKm: 3184, lastBattery: 72, lastSeen: .now, kmhPerVolt: 0.62)

    init() {
        cloud = MQTTCloud(hub: tracking)
        // Versions précédentes : la roue d’exemple et le mode démo étaient actifs d’office.
        if !SharedStore.defaults.bool(forKey: "gyra.cleanup.v1") {
            settings.knownWheels.removeAll { $0.id == Self.demoWheel.id }
            if settings.currentWheelID == Self.demoWheel.id { settings.currentWheelID = settings.knownWheels.first?.id }
            settings.demoMode = false
            SharedStore.defaults.set(true, forKey: "gyra.cleanup.v1")
        }
        // Les Nosfet (« NF… ») étaient enregistrées comme Leaperkim.
        for i in settings.knownWheels.indices where WheelCatalog.guess(name: settings.knownWheels[i].name).brand == .nosfet {
            settings.knownWheels[i].brand = .nosfet
        }
        if let legacy = settings.workshop.manualCells {
            var updated = settings
            if let i = updated.knownWheels.firstIndex(where: { $0.id == updated.currentWheelID }),
               updated.knownWheels[i].workshopSeries == nil {
                updated.knownWheels[i].workshopSeries = legacy
            }
            updated.workshop.manualCells = nil
            settings = updated
            SettingsStore.save(updated)
        }
        WheelLocks.migrate(settings.knownWheels, limit: settings.workshop.maxSpeed)
        WheelLocks.demoteUnofficial()
        GyraIntentBridge.handler = self
        wire()
        // Restore pending Core Bluetooth connections even before the first SwiftUI task.
        wheel.updateGarage(settings.knownWheels)
        if !settings.demoMode && !settings.knownWheels.isEmpty { wheel.start(demo: false) }
    }

    // MARK: Démarrage

    func start() {
        Notifier.requestAuthorization()
        location.requestAndStart()
        voice.enabled = settings.voiceOn
        roadInfo.start()
        sound.setEngine(on: settings.engineSound, style: settings.engineStyle)
        battery.reset(capacityWh: currentWheel.capacityWh, seed: currentWheel.learnedWhPerKm)
        applyCells()
        wheel.start(demo: settings.demoMode)
        if settings.fallDetection { fall.start() }
        if !settings.onboardingDone { overlay = .onboarding }
        // Mains libres laissé actif : l’intercom se rallume tout seul, prêt à transmettre dès que tu parles.
        if intercom.handsFree { intercom.setOpenMic(true) }
        syncAccount()
        assist.stateProvider = { [weak self] box in self?.assistState(blackbox: box) }
        assist.onLock = { [weak self] limit, workshop in self?.lockCurrentWheel(by: workshop, limit: limit) }
        startTracking()
        checkForUpdate()
        Task { await account.refresh(); syncAccount() }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                await self?.refreshCountry()
                try? await Task.sleep(for: .seconds(1800))
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForUpdate() }
        }
        Task { await refreshWeather() }
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshWeather() }
        }
    }

    private func wire() {
        wheel.onMetadata = { [weak self] t in
            guard let self else { return }
            self.telemetry = self.displaySample(t)
            self.identifyPack(t)
        }
        wheel.onTelemetry = { [weak self] t in self?.ingest(t) }
        wheel.onConnected = { [weak self] d, brand in self?.connected(d, brand: brand) }
        wheel.onDisconnected = { [weak self] reason, stats in self?.disconnected(reason, stats: stats) }
        wheel.onSilence = { [weak self] date in
            guard let self, self.diagnostics.silence(at: date, stats: self.wheel.stats) else { return }
            self.helmetPolicy = HelmetAlertPolicy()
            self.linkNotice("Mesures de la roue interrompues")
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appWillTerminate() }
        }

        limiter.onSend = { [weak self] k in self?.wheel.send(.setSpeedLimit(k)) }
        limiter.onTamper = { [weak self] attempted in
            guard let self else { return }
            toast(.crit, "lock.open.fill", L("b.unlockT", ["v": nf(attempted)]), L("b.unlockB"))
        }
        limiter.onRestored = { [weak self] attempted, restored in
            guard let self else { return }
            modelContext?.insert(UnlockEvent(source: "external", attemptedLimit: attempted, restoredLimit: restored))
            let msg = L("b.relockT", ["v": nf(restored)])
            toast(.ok, "lock.fill", msg, L("b.relockB"))
            voice.say(msg, speed: telemetry.speed, urgent: true)
            Notifier.post(msg, L("b.relockB"))
        }
        limiter.onZoneChange = { [weak self] zone, applied in
            guard let self else { return }
            if let zone {
                let key = zone.kind == .pedestrian ? "zone.walkT" : zone.kind == .shared ? "zone.meetT" : "ws.zLim"
                if !applied {
                    toast(.cyan, "figure.walk", L(key, ["v": nf(zone.limit)]), L("zone.walkB", ["v": nf(zone.limit)]))
                    voice.say(L(key, ["v": nf(zone.limit)]), speed: telemetry.speed, urgent: true)
                }
                zoneLabel = L(zone.kind == .pedestrian ? "zone.walkShort" : zone.kind == .shared ? "zone.meetShort" : "br.zonesGps")
            } else {
                zoneLabel = nil
                toast(.ok, "gauge.with.dots.needle.67percent", L("zone.exitT"), L("zone.exitB"))
                voice.say(L("zone.exitT"), speed: telemetry.speed)
            }
        }
        recorder.onRecordingEnded = { [weak self] in
            guard let self else { return }
            liveActivity.end()
            isRiding = false
            location.setRiding(false)
            recordingWheel = nil
        }
        recorder.onTripFinished = { [weak self] trip in
            guard let self else { return }
            // Étiquettes utilisées par les trophées (météo, groupe).
            if let w = weatherReport {
                if w.temperature <= 3 { trip.tags.append("cold") }
                if w.temperature >= 30 { trip.tags.append("hot") }
                if rainSoon || (w.hourlyRain.first?.probability ?? 0) >= 70 { trip.tags.append("rain") }
            }
            if !intercom.peers.isEmpty { trip.tags.append("club") }
            modelContext?.insert(trip)
            try? modelContext?.save()
            if recordingWheel == settings.currentWheelID { recordBatteryHealth() }
            publishStats()
            Task { await self.territory.claim(trip: trip, account: self.account) }
            // Sauvegarde automatique après un trajet (une fois par heure au plus).
            if Date().timeIntervalSince(SharedStore.defaults.object(forKey: "gyra.backupAt") as? Date ?? .distantPast) > 3600 {
                Task { await self.backupNow(silent: true) }
            }
        }
        recorder.onIncident = { [weak self] incident in
            self?.modelContext?.insert(incident)
            try? self?.modelContext?.save()
        }
        fall.onFall = { [weak self] g in
            guard let self, settings.fallDetection else { return }
            if let overlay = self.overlay { guard case .handlebar = overlay else { return } }
            recorder.markIncident(cause: recorder.probableCause(t: telemetry, cells: wheel.cells, lostLink: false),
                                  speed: lastTelemetry?.1 ?? 0, pwm: telemetry.pwm, g: g, location: location.location)
            overlay = .fall(.now)
        }
    }

    // MARK: Télémétrie (10 Hz)

    func startTripManually() {
        guard isConnected, !recorder.isRecording, !wheel.physicalConnection || (wheel.hasSample && !wheel.stale) else { return }
        recorder.manualStart(telemetry)
        syncRecording(currentWheel)
    }

    func endTripManually() {
        recorder.finish(wheelName: recordingName, manual: true)
    }

    private func syncRecording(_ w: KnownWheel) {
        if recorder.isRecording && !isRiding {
            recordingWheel = w.id
            recordingName = w.displayName
            isRiding = true
            location.setRiding(true)
            liveActivity.start(wheelName: w.model, state: activityState)
        }
    }

    private func identifyPack(_ t: Telemetry) {
        let model = wheel.legacySettings?.model ?? t.controllerModel ?? (wheel.p6Settings != nil ? "P6" : nil)
        if let model, model != lastPackIdentity, wheel.deviceID == currentWheel.id, !settings.demoMode {
            lastPackIdentity = model
            if let pack = BatteryProfile.find(currentWheel.brand, model) {
                installPack(pack)
            }
        }
    }

    /// Les trames Gotway expriment une tension normalisée, qui ne décrit
    /// pas la batterie physique tant que la série est inconnue.
    private func displaySample(_ source: Telemetry) -> Telemetry {
        guard wheel.profile == .gotway, !currentWheel.seriesKnown else { return source }
        var copy = source
        copy.voltage = 0
        copy.bms = [:]
        copy.cellVoltages = []
        copy.cellDates = [:]
        return copy
    }

    private func ingest(_ source: Telemetry) {
        let t = displaySample(source)
        telemetry = t
        identifyPack(t)
        if wheel.physicalConnection, diagnostics.sample(t, stats: wheel.stats, signal: wheel.recentSignal(at: .now)) {
            linkNotice("Mesures de la roue rétablies")
        }
        var w = currentWheel
        w.cells = wheel.cells
        rideEnergy.update(t, currentAvailable: t.hasCurrent(wheel.profile),
                          marginAvailable: t.hasPWM(wheel.profile) && wheel.profile != .inMotionV1)
        if rangeWatch != nil {
            routeEnergy.update(t, currentAvailable: t.hasCurrent(wheel.profile) && !t.currentEstimated,
                               marginAvailable: false)
        }
        location.tick(wheelSpeed: t.speed)
        checkGPS(t)
        battery.ingest(t, wheel: w, measured: t.hasCurrent(wheel.profile) && !t.currentEstimated && rangeConfigured)
        if t.currentEstimated && rangeConfigured { battery.projectEstimatedCurrent(rideEnergy) }
        if t.totalDistance > w.odometerKm + 1, wheel.state == .connected,
           let i = settings.knownWheels.firstIndex(where: { $0.id == w.id }) {
            settings.knownWheels[i].odometerKm = t.totalDistance
        }
        if let reported = t.reportedBatteryPercent, (0...100).contains(reported) {
            truePercent = Double(reported)
        } else { truePercent = battery.truePercent }
        if wheel.physicalConnection, wheel.deviceID == w.id {
            let charging = livePercent != nil && t.isCharging && !t.currentEstimated && t.hasCurrent(wheel.profile)
            monitor.ingest(wheel: w.id, at: t.timestamp, percent: truePercent, chargingWatts: charging ? -t.power : 0, price: settings.electricityPrice)
            if monitor.moved(w.id, speed: t.speed, at: t.timestamp) {
                announceThreshold("Mouvement détecté", w.displayName + " · La roue tourne. Surveillance désarmée.")
                sound.beep(frequency: 1250, duration: 0.6)
            }
        }
        rangeKm = rangeConfigured ? battery.rangeKm(temperature: weatherReport?.temperature ?? 15, extraKg: settings.carriedWeightKg, rain: rainSoon) : 0
        if wheel.physicalConnection, wheel.deviceID == w.id {
            journal.sample(t, wheel: w, profile: wheel.profile,
                           percent: seriesConfirmed || t.reportedBatteryPercent != nil ? truePercent : nil,
                           range: rangeConfigured ? rangeKm : nil, series: seriesConfirmed ? wheel.cells : nil)
        }
        refreshHelmet()
        if wheel.physicalConnection && settings.workshop.allowHelmetUnlock {
            let previous = helmetPolicy
            let warn = helmetPolicy.update(source, connected: helmetConnected, now: .now)
            if helmetPolicy.pending && !previous.pending && !helmetConnected {
                announceThreshold("X1 Plus absent", "Alerte à 25 km/h au prochain arrêt. Vérifie le seuil de la roue.")
            } else if previous.normal != helmetPolicy.normal {
                announceThreshold(helmetPolicy.normal ? "Alertes habituelles" : "Alerte à 25 km/h", "Le seuil de la roue est affiché séparément.")
            }
            if warn { announceThreshold("25 km/h · X1 Plus absent", "Ralentis. Le relevage ne garantit pas une vitesse maximale.") }
        } else { helmetPolicy = HelmetAlertPolicy() }
        helmetReference = nil
        if settings.workshop.allowHelmetUnlock, wheel.physicalConnection,
           !wheel.stale, source.speed == 0, source.errorCode == nil, source.voltage > 0,
           (0...1).contains(Date.now.timeIntervalSince(source.timestamp)),
           let reading = wheel.tiltbackMonitor.confirmed, let key = wheel.tiltbackMonitor.referenceKey,
           (0...15).contains(Date.now.timeIntervalSince(reading.received)) {
            let storage = UserDefaults.standard
            if storage.object(forKey: key) == nil, helmetConnected, helmetPolicy.normal, !helmetPolicy.pending,
               let helmetSince, reading.received >= helmetSince {
                storage.set(reading.speed, forKey: key)
            }
            let saved = storage.double(forKey: key)
            if saved > 0 && saved < 200 { helmetReference = saved }
        }

        // Bridage
        let zone = zones.zone(at: location.location, config: settings.workshop)
        if helmetAutomation, settings.workshop.allowHelmetUnlock, helmetUID != nil,
           !isLocked, personalLimit == nil, zone == nil, wheel.physicalConnection {
            let previous = wheel.helmetTilt.phase
            wheel.applyHelmetTilt(helmet: helmetConnected, stable: !helmetPolicy.pending && helmetPolicy.normal == helmetConnected)
            if previous != wheel.helmetTilt.phase {
                switch wheel.helmetTilt.phase {
                case .failed: announceThreshold("Relevage non confirmé", "Vérifie le réglage constructeur à l’arrêt.")
                case .reduced: toast(.cyan, "headphones", "Relevage à 25 km/h", "Seuil relu sur la roue.")
                case .idle:
                    if case .waiting = previous { toast(.cyan, "headphones", "Seuil rétabli", "Valeur initiale relue sur la roue.") }
                case .waiting: break
                }
            }
        } else { wheel.resetHelmetTilt() }
        if isLocked && wheel.state == .demo {
            limiter.update(t: t, config: settings.workshop, reportsLimit: wheel.reportsLimit, zone: zone)
            limit = limiter.effectiveLimit
        } else {
            // Roue non bridée : aucune limite (0), sauf si le propriétaire s’en est fixé une lui-même.
            limit = currentLock?.limit ?? personalLimit ?? 0
        }

        // Trajet, boîte noire, chute
        recorder.ingest(t, location: location.location, wheelName: w.displayName, accelG: fall.lastG,
                        battery: seriesConfirmed || t.reportedBatteryPercent != nil ? truePercent : nil, pwmKnown: t.hasPWM(wheel.profile), estimated: wheel.profile == .inMotionV1,
                        currentKnown: t.voltage > 0 && t.hasCurrent(wheel.profile) && !t.currentEstimated, wheelID: w.id)
        checkHazards()
        if let l = location.location, l.speed >= 0, -l.timestamp.timeIntervalSinceNow < 5 { fall.gps(l.speed * 3.6) }
        fall.update(t, previous: lastTelemetry)
        if t.hasPWM(wheel.profile), wheel.profile != .inMotionV1, t.pwm > 90 { recorder.markIncident(cause: .overload, speed: t.speed, pwm: t.pwm, g: fall.lastG, location: location.location) }
        lastTelemetry = (t.timestamp, t.speed)

        syncRecording(w)
        if isRiding { liveActivity.update(activityState) }

        sound.updateEngine(speed: t.speed)
        alarms(t)
        checkPhone(t)
        autoLight()
        proximityLock()
        if pendingSoftPedals, t.speed < 1 { pendingSoftPedals = false; setPedals(.soft) }
        trackingTick(t)
        if Date() > nextWidgetUpdate { nextWidgetUpdate = Date().addingTimeInterval(30); widgets.publish(snapshot) }
    }

    var activityState: GyraActivityAttributes.ContentState {
        var s = GyraActivityAttributes.ContentState(speed: displaySpeed, battery: truePercent, margin: telemetry.margin, limit: limit,
                                                    charging: telemetry.isCharging)
        s.pwmKnown = telemetry.hasPWM(wheel.profile)
        s.pwmEstimated = wheel.profile == .inMotionV1
        s.rangeKm = rangeKm
        s.temperature = telemetry.temperature
        if let r = activeRoute {
            s.routeLeftKm = r.distanceKm * (1 - routeProgress)
            s.routeProgress = routeProgress
            s.offRoute = offRoute
        }
        if let lead = tracking.live.first(where: { $0.leader && !$0.isMe }), let c = lead.coordinate, let me = location.location {
            s.leaderName = lead.name
            s.leaderDistance = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        }
        return s
    }

    var snapshot: WidgetSnapshot {
        let w = currentWheel
        return WidgetSnapshot(model: w.model, brand: w.brand.displayName, battery: truePercent, rangeKm: rangeKm, weekKm: weekKm,
                              limit: personalLimit ?? 0, charging: telemetry.isCharging,
                              garage: settings.knownWheels.map { .init(model: $0.model, battery: $0.id == w.id ? truePercent : $0.lastBattery, charging: $0.id == w.id && telemetry.isCharging) },
                              updated: .now)
    }

    var weekKm: Double {
        guard let ctx = modelContext else { return 0 }
        let since = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
        let trips = (try? ctx.fetch(FetchDescriptor<Trip>(predicate: #Predicate { $0.start > since }))) ?? []
        return trips.filter { !$0.tags.contains("edited") }.reduce(0) { $0 + $1.distanceKm } + (recorder.isRecording ? recorder.distanceKm : 0)
    }

    // MARK: Alarmes, annonces, bips

    var homeEstimate: String {
        guard let home = settings.home, let fix = location.location, abs(fix.timestamp.timeIntervalSinceNow) < 30 else {
            let origin = battery.provisionalConsumption ? "estimé" : (battery.hasObservedConsumption ? "trajet" : (currentWheel.learnedWhPerKm == nil ? "initial" : "historique"))
            return "\(nf(battery.whPerKm, 1)) Wh/km · \(origin)"
        }
        let km = fix.distance(from: CLLocation(latitude: home.lat, longitude: home.lon)) * 0.0013
        return "Retour ≈ \(nf(km, 1)) km"
    }

    var defaultWarnings: WheelWarnings {
        let defaults = WheelWarnings(speed: settings.alarms.speed, pwm: settings.alarms.pwm)
        return defaults.valid ? defaults : WheelWarnings(speed: 24, pwm: 80)
    }

    var connectedWarnings: WheelWarnings? {
        guard wheel.physicalConnection, let id = wheel.deviceID,
              let wheelInfo = settings.knownWheels.first(where: { $0.id == id }),
              let saved = wheelInfo.profileWarnings?[settings.profile.rawValue] ?? wheelInfo.warnings,
              saved.valid else { return nil }
        return saved
    }

    func saveControllerReference(_ reference: ControllerReference?, for id: UUID) {
        guard wheel.physicalConnection, wheel.deviceID == id,
              let index = settings.knownWheels.firstIndex(where: { $0.id == id }) else { return }
        if reference != nil {
            guard wheel.hasSample, !wheel.stale, wheel.telemetry.speed == 0 else { return }
        }
        settings.knownWheels[index].controllerReference = reference
    }

    func saveWarnings(_ value: WheelWarnings?, for id: UUID) {
        guard wheel.physicalConnection, wheel.deviceID == id, value?.valid != false,
              let index = settings.knownWheels.firstIndex(where: { $0.id == id }) else { return }
        var wheelInfo = settings.knownWheels[index]
        var profiles = wheelInfo.profileWarnings ?? [:]
        if let legacy = wheelInfo.warnings {
            for mode in RideProfile.allCases where profiles[mode.rawValue] == nil { profiles[mode.rawValue] = legacy }
            wheelInfo.warnings = nil
        }
        profiles[settings.profile.rawValue] = value
        wheelInfo.profileWarnings = profiles
        wheelInfo.lastProfile = settings.profile.rawValue
        settings.knownWheels[index] = wheelInfo
        warnedPWM = false
        speedWarning = SpeedWarning()
    }

    var effectiveSpeedWarning: Double {
        let speed = (connectedWarnings ?? defaultWarnings).speed
        let id = wheel.physicalConnection ? (wheel.deviceID ?? currentWheel.id) : currentWheel.id
        _ = locksVersion
        let personal = WheelLocks.get(id)?.isOfficial == true ? nil : PersonalLimits.get(id)
        return SpeedWarning.threshold(configured: speed, personal: personal)
    }

    var effectivePWMWarning: Double {
        let winter = settings.winterMode && telemetry.temperature < 5
        return (connectedWarnings ?? defaultWarnings).effectivePWM(winter: winter, rain: settings.profile == .rain)
    }

    private func announceThreshold(_ title: String, _ detail: String) {
        pulse("threshold")
        toast(.warn, "exclamationmark.triangle", title, detail)
        Notifier.post(title, detail, critical: true)
        if settings.voiceOn { voice.say(title, speed: telemetry.speed, urgent: true) }
    }

    @ObservationIgnored private var advisories = RideAdvisories()

    func setRideLimits(_ limits: RideLimits) {
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].rideLimits = limits
        advisories = RideAdvisories()
    }

    private func phonePercent() -> Int? {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled {
            device.isBatteryMonitoringEnabled = true
            enabledPhoneMonitor = true
        }
        let level = device.batteryLevel
        return level >= 0 ? Int((level * 100).rounded()) : nil
    }

    @ObservationIgnored private var gpsNotices = GPSNoticeState()

    private func checkGPS(_ t: Telemetry) {
        guard wheel.physicalConnection, location.authorized else { return }
        let valid = location.location.map {
            (0...50).contains($0.horizontalAccuracy) && abs($0.timestamp.timeIntervalSince(t.timestamp)) < 8
        } ?? false
        guard let event = gpsNotices.update(at: t.timestamp, moving: t.speed > 5, valid: valid),
              UserDefaults.standard.bool(forKey: "ride.gpsNotices") else { return }
        let message = event == .lost ? "Signal GPS perdu" : "Signal GPS rétabli"
        toast(event == .lost ? .warn : .ok, "location", message)
        if settings.voiceOn { voice.say(message, speed: t.speed) }
    }

    private func checkPhone(_ t: Telemetry) {
        guard wheel.physicalConnection, t.timestamp >= nextPhoneCheck else { return }
        nextPhoneCheck = t.timestamp.addingTimeInterval(30)
        let threshold = UserDefaults.standard.integer(forKey: "ride.phoneThreshold")
        guard threshold > 0 else { phoneWarned = false; return }
        guard let level = phonePercent() else { return }
        if level >= threshold + 5 { phoneWarned = false }
        if level <= threshold, !phoneWarned, UIDevice.current.batteryState == .unplugged {
            phoneWarned = true
            let title = "Batterie de l’iPhone · \(level) %"
            toast(.warn, "iphone", title, "Pense à recharger ton téléphone.")
            Notifier.post(title, "Pense à recharger ton téléphone.")
            if settings.voiceOn { voice.say(title, speed: t.speed, urgent: true) }
        }
    }

    private func announceRide(_ t: Telemetry, prefs: UserDefaults) {
        var parts: [String] = []
        if settings.voiceSpeed { parts.append(L("say.speed", ["v": nf(t.speed)])) }
        if settings.voiceBattery, seriesConfirmed || t.reportedBatteryPercent != nil { parts.append(L("say.bat", ["v": nf(truePercent)])) }
        if prefs.bool(forKey: "ride.voiceDistance") { parts.append("\(nf(rideEnergy.km, 1)) kilomètres parcourus") }
        if prefs.bool(forKey: "ride.voiceAverage") { parts.append("Moyenne en mouvement, \(nf(rideEnergy.average, 1)) kilomètres heure") }
        if prefs.bool(forKey: "ride.voiceEnergy"), let avg = rideEnergy.consumption, rideEnergy.coverage >= 90 {
            parts.append("Environ \(nf(avg, 1)) wattheures par kilomètre")
        }
        if prefs.bool(forKey: "ride.voiceRange"), rangeConfigured {
            parts.append("Autonomie estimée, \(nf(rangeKm)) kilomètres")
        }
        if prefs.bool(forKey: "ride.voiceTime") {
            parts.append("\(Int(rideEnergy.rolling / 60)) minutes en mouvement")
        }
        if prefs.bool(forKey: "ride.voiceVolts"), t.voltage > 0, currentWheel.brand != .gotway || seriesConfirmed {
            parts.append("\(nf(t.voltage, 1)) volts")
        }
        if prefs.bool(forKey: "ride.voicePower"), t.voltage > 0, t.hasCurrent(wheel.profile), !t.currentEstimated {
            parts.append("\(nf(t.power)) watts")
        }
        if prefs.bool(forKey: "ride.voiceMargin"), t.hasPWM(wheel.profile), wheel.profile != .inMotionV1 {
            parts.append("Marge \(nf(t.margin)) pour cent")
        }
        if prefs.bool(forKey: "ride.voiceBMS"), let hot = t.packTemperatures.values.flatMap({ $0 }).max() {
            parts.append("Batterie \(nf(hot)) degrés")
        }
        if prefs.bool(forKey: "ride.voicePhone"), let level = phonePercent() {
            parts.append("iPhone \(level) pour cent")
        }
        if prefs.bool(forKey: "ride.voiceClock") { parts.append("Il est " + clockString(.now)) }
        if prefs.bool(forKey: "ride.voiceTop") { parts.append("Pointe \(nf(rideEnergy.maxSpeed)) kilomètres heure") }
        if prefs.bool(forKey: "ride.voiceController"), t.temperature != 0 {
            parts.append("Contrôleur \(nf(t.temperature)) degrés")
        }
        if prefs.bool(forKey: "ride.voiceCurrent"), t.hasCurrent(wheel.profile), !t.currentEstimated {
            parts.append("\(nf(t.current, 1)) ampères")
        }
        if prefs.bool(forKey: "ride.voiceNet"), rideEnergy.coveredKm > 0, rideEnergy.coverage >= 90 {
            parts.append("Bilan net estimé \(nf(rideEnergy.net)) wattheures")
        }
        if prefs.bool(forKey: "ride.voiceWeather"), let weather = weatherReport {
            parts.append("Extérieur \(nf(weather.temperature)) degrés")
        }
        if prefs.bool(forKey: "ride.voiceArrival"), let arrival = rangeArrival, rangeConfigured {
            parts.append("À destination environ \(nf(max(0, arrival))) pour cent")
        }
        if prefs.bool(forKey: "ride.voiceRecording") {
            if journal.active != nil { parts.append("Journal de roue actif") }
            parts.append(recorder.paused ? "Trajet en pause" : (recorder.isRecording ? "Trajet en cours" : "Trajet non enregistré"))
        }
        if !parts.isEmpty { voice.say(parts.joined(separator: ". "), speed: t.speed) }
    }

    private func alarms(_ t: Telemetry) {
        if let limits = currentWheel.rideLimits {
            let measured = t.hasCurrent(wheel.profile) && !t.currentEstimated
            let pct: Double? = (seriesConfirmed && t.voltage > 0) || t.reportedBatteryPercent != nil ? truePercent : nil
            let events = advisories.update(limits, at: t.timestamp, percent: pct, speed: t.speed,
                                           amps: measured ? t.current : nil, voltage: currentWheel.brand == .gotway && !seriesConfirmed ? nil : t.voltage)
            for event in events {
                switch event {
                case .voltageLow: announceThreshold("Tension basse · \(nf(t.voltage, 1)) V", "Seuil Gyra atteint pendant 2 s.")
                case .voltageHigh: announceThreshold("Tension haute · \(nf(t.voltage, 1)) V", "Seuil Gyra atteint pendant 2 s.")
                case .band(let limit): announceThreshold("Vitesse · \(limit) km/h", "Batterie à \(nf(truePercent)) %")
                case .low: announceThreshold("Batterie faible · \(nf(truePercent)) %", "Seuil Gyra de \(limits.lowPercent) %")
                case .speed: announceThreshold("Vitesse sur batterie faible", "Seuil Gyra de \(limits.lowSpeed) km/h")
                case .current: announceThreshold("Courant prolongé", "Au moins \(limits.sustainedAmps) A pendant \(limits.duration) s")
                }
            }
        }
        if speedWarning.crossed(speed: displaySpeed, threshold: effectiveSpeedWarning) {
            let title = "Alerte vitesse · \(nf(displaySpeed)) km/h"
            let detail = "Seuil Gyra de \(nf(effectiveSpeedWarning)) km/h atteint."
            pulse("speed")
            if settings.voiceOn { voice.say(title, speed: displaySpeed, urgent: true) }
            toast(.warn, "speedometer", title, detail)
            Notifier.post(title, detail, critical: false)
        }
        let heat = settings.alarms.temperature
        let amps = settings.alarms.current
        if t.temperature >= heat && !warnedHeat {
            warnedHeat = true
            announceThreshold("Température · \(nf(t.temperature)) °C", "Seuil réglé à \(nf(heat)) °C")
        } else if t.temperature < heat - 3 { warnedHeat = false }
        let current = abs(t.current)
        if t.hasCurrent(wheel.profile), current >= amps, !warnedAmps {
            warnedAmps = true
            let label = t.currentEstimated ? "Courant estimé" : "Courant"
            announceThreshold("\(label) · \(nf(current)) A", "Seuil réglé à \(nf(amps)) A")
        } else if current < amps - 5 { warnedAmps = false }
        if rangeConfigured && t.isCharging && !t.currentEstimated && t.hasCurrent(wheel.profile) {
            if chargeStart == nil { chargeStart = t.timestamp }
            let remaining = max(0, settings.chargeTarget - truePercent)
            chargeETA = remaining > 0 && t.power < -10 ? remaining / 100 * battery.capacityWh / abs(t.power) * 3600 : nil
            if !warnedCharge, remaining == 0, let start = chargeStart, t.timestamp.timeIntervalSince(start) >= 20 {
                warnedCharge = true
                Notifier.post("Objectif de charge atteint", "\(currentWheel.displayName) · \(nf(truePercent)) %")
                toast(.ok, "battery.100", "Objectif de charge atteint", "\(nf(truePercent)) %")
            }
        } else { chargeStart = nil; chargeETA = nil }
        if truePercent < settings.chargeTarget - 3 { warnedCharge = false }
        let pwmLimit = effectivePWMWarning
        let pwmAvailable = t.hasPWM(wheel.profile) && wheel.profile != .inMotionV1
        let margin = t.margin

        if pwmAvailable, settings.marginBeeps, margin < 100 - pwmLimit + 10, Date() > beepTimer {
            sound.beep(frequency: margin < 15 ? 1320 : 990, duration: 0.07)
            beepTimer = Date().addingTimeInterval(margin < 15 ? 0.22 : margin < 22 ? 0.45 : 0.9)
        }
        if pwmAvailable, margin <= 100 - pwmLimit, !warnedPWM {
            pulse("pwm")
            warnedPWM = true
            toast(.crit, "exclamationmark.triangle.fill", L("pwm.warnT", ["m": nf(margin)]), L("pwm.warnB"))
            if settings.voicePWM { voice.say(L("pwm.say", ["m": nf(margin)]), speed: t.speed, urgent: true) }
            Notifier.post(L("pwm.warnT", ["m": nf(margin)]), L("pwm.warnB"), critical: true)
        }
        if pwmAvailable, margin >= 100 - pwmLimit + 15 { warnedPWM = false }

        let km = Int(rideEnergy.km)
        let minute = Int(rideEnergy.rolling / 60)
        if km > lastSpokenKm || minute > lastSpokenMinute {
            let prefs = UserDefaults.standard
            let timed = prefs.bool(forKey: "ride.voiceTimed")
            let interval = max(1, prefs.integer(forKey: timed ? "ride.voiceMinutes" : "ride.voiceInterval"))
            let due = timed ? minute > lastSpokenMinute && minute % interval == 0 : km > lastSpokenKm && km % interval == 0
            lastSpokenMinute = minute
            lastSpokenKm = km
            if settings.voiceOn && due { announceRide(t, prefs: prefs) }
        }

        // « Tu ne pourras pas rentrer »
        if let home = settings.home, let loc = location.location, isRiding {
            let km = loc.distance(from: CLLocation(latitude: home.lat, longitude: home.lon)) / 1000 * 1.3
            if rangeConfigured, km > rangeKm, !warnedHome {
                warnedHome = true
                toast(.crit, "battery.25percent", L("lb.t"), L("lb.b"))
                voice.say(L("lb.t"), speed: t.speed, urgent: true)
            }
        }
    }

    private func autoLight() {
        guard settings.light == .auto, wheel.state == .demo else { return }
        let want = (settings.sunsetLight && location.isNight()) || (settings.tunnelLight && location.gpsLost) || settings.profile == .night
        if want != lightOn { setLight(want) }
    }

    private func proximityLock() {
        guard wheel.state == .demo, settings.proximityLock, currentWheel.brand == .inmotion, telemetry.speed < 0.5 else { return }
        if wheel.rssi < -88 {
            if proximityFar == nil { proximityFar = .now }
            if let f = proximityFar, Date().timeIntervalSince(f) > 10 { wheel.send(.lock(true)); proximityFar = .distantFuture }
        } else if wheel.rssi > -70, proximityFar != nil {
            proximityFar = nil
            wheel.send(.lock(false))
        }
    }

    // MARK: Commandes

    func honk() {
        if settings.hornTarget != .wheel { sound.horn() }
        if settings.hornTarget != .phone { wheel.send(.horn) }
    }

    func setLight(_ on: Bool) {
        guard wheel.state == .demo else { return }
        lightOn = on
        wheel.send(.light(on))
    }

    func toggleLight() {
        switch settings.light {
        case .auto: settings.light = .on; setLight(true)
        case .on: settings.light = .off; setLight(false)
        case .off: settings.light = .auto
        }
    }

    func setPedals(_ m: PedalMode) {
        guard wheel.state == .demo else { return }
        settings.pedals = m
        wheel.send(.pedals(m))
    }

    func applyProfile(_ p: RideProfile) {
        settings.profile = p
        if let id = wheel.deviceID, let i = settings.knownWheels.firstIndex(where: { $0.id == id }) {
            settings.knownWheels[i].lastProfile = p.rawValue
        }
        if wheel.state == .demo {
            setPedals(p == .sport ? .hard : (p == .rain || p == .trail ? .soft : .medium))
            if p == .night { setLight(true) }
        }
        warnedPWM = false
        toast(.cyan, "slider.horizontal.3", p.title, "Profil d’alertes Gyra. Réglages du moteur inchangés.")
    }

    func setEngine(_ on: Bool) {
        settings.engineSound = on
        sound.setEngine(on: on, style: settings.engineStyle)
    }

    func setDashboardFields(_ raw: String?) {
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].dashboardFields = raw
    }

    func setAutomaticConnection(_ enabled: Bool, for id: UUID) {
        guard let index = settings.knownWheels.firstIndex(where: { $0.id == id }) else { return }
        settings.knownWheels[index].automaticConnection = enabled
    }

    func switchWheel(_ id: UUID) {
        guard !wheel.physicalConnection || wheel.deviceID == id else {
            showWheelPicker = true
            return
        }
        if currentWheel.id != id { stopRangeWatch() }
        settings.currentWheelID = id
        battery.reset(capacityWh: currentWheel.capacityWh, seed: currentWheel.learnedWhPerKm)
        applyCells()
    }

    @ObservationIgnored private var lastPackIdentity: String?

    var seriesConfirmed: Bool {
        let w = currentWheel
        guard settings.demoMode || w.seriesKnown else { return false }
        let v = wheel.deviceID == w.id ? telemetry.voltage : 0
        return v <= 0 || (2.5...4.35).contains(v / Double(wheel.cells))
    }

    var livePercent: Double? {
        guard isConnected, !wheel.physicalConnection || (wheel.hasSample && !wheel.stale && wheel.deviceID == currentWheel.id) else { return nil }
        if let reported = telemetry.reportedBatteryPercent, (0...100).contains(reported) { return Double(reported) }
        guard seriesConfirmed, telemetry.voltage > 0, battery.anchored else { return nil }
        return truePercent
    }

    var liveRangeAvailable: Bool { rangeConfigured && livePercent != nil && battery.anchored }

    var planningPercent: Double? {
        guard rangeConfigured else { return nil }
        return isConnected ? livePercent : currentWheel.savedPercent
    }

    var rangeConfigured: Bool {
        seriesConfirmed && (settings.demoMode || (currentWheel.energyKnown &&
            (currentWheel.capacityChosen == true || wheel.cells == currentWheel.cells)))
    }

    private func installPack(_ pack: BatteryProfile) {
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        var w = currentWheel
        w.applyPack(pack)
        guard w != currentWheel else { return }
        settings.knownWheels[i] = w
        applyCells()
        battery.reset(capacityWh: w.capacityWh, seed: w.learnedWhPerKm)
    }

    private func applyCells() {
        wheel.cells = currentWheel.effectiveSeries
    }

    func setWorkshopCells(_ value: Int?) {
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        if let value, currentWheel.brand == .gotway, !WheelCatalog.begodePacks.contains(value) { return }
        var w = currentWheel
        w.workshopSeries = value
        w.packChangedAt = .now
        w.learnedWhPerKm = nil
        settings.knownWheels[i] = w
        applyCells()
        battery.reset(capacityWh: currentWheel.capacityWh)
    }

    func chooseBatteryProfile(_ profile: BatteryProfile) {
        guard profile.brand == currentWheel.brand,
              let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        var w = currentWheel
        w.cells = profile.series
        w.cellsChosen = true
        if let wh = profile.wh {
            w.capacityWh = wh
            w.capacityChosen = true
        } else {
            w.capacityChosen = false
            w.capacityWh = 2400
        }
        w.manualPackName = profile.model
        w.manualCapacityOverride = false
        w.packChangedAt = .now
        w.learnedWhPerKm = nil
        w.workshopSeries = nil
        settings.knownWheels[i] = w
        applyCells()
        battery.reset(capacityWh: w.capacityWh)
    }

    func setComparison(empty: Int, full: Int) {
        guard (300...370).contains(empty), (390...420).contains(full),
              let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].gaugeEmptyCV = empty
        settings.knownWheels[i].gaugeFullCV = full
    }

    func setReserve(_ percent: Int) {
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].rangeReserve = min(30, max(0, percent))
    }

    func useCatalogCapacity() {
        guard let pack = currentWheel.detectedPack, pack.wh != nil,
              let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].capacityChosen = false
        settings.knownWheels[i].manualCapacityOverride = false
        settings.knownWheels[i].manualPackName = nil
        installPack(pack)
    }

    func setCells(_ cells: Int?) {
        voltageAsk = false
        guard let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        var w = currentWheel
        if cells == nil, w.manualPackName != nil, w.manualCapacityOverride != true {
            w.capacityChosen = false
            w.capacityWh = 2400
        }
        w.manualPackName = nil
        w.cellsChosen = cells != nil
        if let cells, cells != w.cells {
            w.cells = cells
            w.learnedWhPerKm = nil
            w.packChangedAt = .now
        }
        if let pack = w.detectedPack ?? BatteryProfile.find(w.brand, w.name) { w.applyPack(pack) }
        w.workshopSeries = nil
        settings.knownWheels[i] = w
        applyCells()
        battery.reset(capacityWh: w.capacityWh, seed: w.learnedWhPerKm)
        guard let cells else { return }
        toast(.ok, "battery.100percent", L("bv.saved", ["v": nf(Double(cells) * 4.2, 1), "c": cells]))
    }

    // MARK: Sécurité

    func fallConfirmedOK() {
        overlay = nil
        morse.stop()
        toast(.ok, "checkmark", L("fall.okT"), L("fall.okB"))
    }

    func sendEmergency(kind: String) {
        raiseAlert(kind == "panic" ? "help" : "fall")
        let contacts = settings.contacts
        let loc = location.location.flatMap { fix in
            fix.horizontalAccuracy >= 0 && abs(fix.timestamp.timeIntervalSinceNow) < 60 ? fix : nil
        }
        let msg = L(kind == "panic" ? "assist.panicRequest" : "assist.fallRequest")
        Task {
            let status = await emergency.alert(contacts: contacts, title: kind == "panic" ? L("pan.title") : L("fall.title"), message: msg, location: loc)
            if status.attempted > 0 {
                toast(status.accepted == status.attempted ? .cyan : .warn, "bell", "SOS · serveur \(status.accepted)/\(status.attempted)", "Réception par les contacts non confirmée.")
            } else if !MessageComposer.canSend || !contacts.contains(where: { !$0.phone.isEmpty }) {
                toast(.warn, "exclamationmark.triangle", "SOS", "Aucun canal direct disponible pour les contacts.")
            }
        }
        let phones = contacts.map(\.phone).filter { !$0.isEmpty }
        if !phones.isEmpty, MessageComposer.canSend { smsDraft = SMSDraft(recipients: phones, body: emergency.smsBody(message: msg, location: loc)) }
        if kind == "fall", settings.sosLight, location.isNight() { morse.start { [weak self] on in self?.wheel.send(.light(on)) } }
    }

    func startPanic() {
        overlay = .panic
        sound.siren(true)
        voice.say(L("pan.say"), urgent: true)
        sendEmergency(kind: "panic")
    }

    func stopPanic() {
        overlay = nil
        sound.siren(false)
        morse.stop()
        toast(.ok, "checkmark", L("pan.stopped"))
    }

    /// Bouton guidon / montre : 1 klaxon, 2 phare, 3 intercom, 4 alerte panique.
    func toggleIntercom() {
        intercom.toggleOpenMic()
        let msg = intercom.openMic ? L("ic.openOn") : L("ic.openOff")
        voice.say(msg, speed: telemetry.speed, urgent: true)
        toast(.violet, intercom.openMic ? "mic.fill" : "mic.slash.fill", msg,
              intercom.openMic ? L("ic.openOnB", ["n": intercom.peers.count]) : "")
    }

    func reportHazard(_ kind: HazardKind = .reported) {
        guard let c = location.location?.coordinate else { return }
        // Réservé aux membres connectés (contre le spam) ; le serveur limite aussi le nombre de signalements.
        guard account.isSignedIn else { toast(.warn, "person.crop.circle.badge.plus", L("chat.needT"), L("hz.needAccount")); return }
        Task {
            if let err = await tracking.shareHazard(c, kind: kind.rawValue) {
                toast(.warn, "exclamationmark.triangle", err)
            } else {
                modelContext?.insert(HazardReport(latitude: c.latitude, longitude: c.longitude, kind: kind.rawValue))
                toast(.warn, kind.icon, L("hzk.sent", ["k": kind.label]))
            }
        }
    }

    /// Signalements à l’approche (contrôle ou barrage de police, accident…) : bip, voix si activée, bandeau.
    private func checkHazards() {
        guard let l = location.location else { return }
        for (k, d) in hazardWatcher.check(l, hazards: tracking.hazards) {
            let line = k.spoken(meters: d)
            toast(.warn, k.icon, line)
            if k.alwaysSound || settings.voiceOn {
                sound.beep(frequency: 880, duration: 0.18, volume: 0.35)
                Task {
                    try? await Task.sleep(for: .milliseconds(260))
                    sound.beep(frequency: 1320, duration: 0.25, volume: 0.35)
                }
            }
            voice.say(line, speed: displaySpeed, urgent: k.alwaysSound)
        }
    }

    // MARK: Connexion

    private func connected(_ d: WheelManager.Discovered, brand: WheelBrand) {
        helmetPolicy = HelmetAlertPolicy()
        if currentWheel.id != d.id { stopRangeWatch() }
        tripCloser?.cancel(); tripCloser = nil
        if recorder.isRecording, recordingWheel != d.id || (lostAt.map { Date().timeIntervalSince($0) >= 90 } ?? false) {
            recorder.finish(wheelName: recordingName)
        }
        lostAt = nil
        fall.reset()
        lastTelemetry = nil
        resetRideEnergy()
        gpsNotices = GPSNoticeState()
        advisories = RideAdvisories()
        warnedHome = false
        if let i = settings.knownWheels.firstIndex(where: { $0.id == d.id }) {
            settings.knownWheels[i].lastSeen = .now
            // Roue enregistrée avant la détection Nosfet : on corrige sa marque.
            if settings.knownWheels[i].brand != brand { settings.knownWheels[i].brand = brand }
            settings.currentWheelID = d.id
        } else if !settings.demoMode {
            let guess = WheelCatalog.guess(name: d.name)
            // Roue retrouvée dans une sauvegarde (nouveau téléphone) : on reprend son nom et sa capacité.
            let restored = (SharedStore.defaults.dictionary(forKey: "gyra.restoredWheels") as? [String: [String: Any]])?[d.name]
            let w = KnownWheel(id: d.id, name: d.name, brand: brand, model: restored?["model"] as? String ?? guess.model, cells: BatteryProfile.find(brand, d.name)?.series ?? 36,
                               capacityWh: restored?["capacityWh"] as? Double ?? 2400,
                               serial: d.name, odometerKm: 0, lastBattery: 0, lastSeen: .now, kmhPerVolt: 0.6)
            settings.knownWheels.append(w)
            settings.currentWheelID = d.id
        }
        if let saved = currentWheel.lastProfile, let preset = RideProfile(rawValue: saved) {
            settings.profile = preset
        } else { settings.profile = .city }
        if !settings.demoMode {
            journal.connected(d.id)
            diagnostics.begin(d.id, profile: wheel.profile)
        }
        lastPackIdentity = nil
        if !settings.demoMode, currentWheel.detectedPack == nil,
           let pack = BatteryProfile.find(brand, d.name) ?? (brand == .inmotion && WheelManualAction.matches(d.name) ? BatteryProfile.find(brand, "P6") : nil) {
            installPack(pack)
        }
        let nominal = currentWheel.capacityWh
        let learned = currentWheel.batteryHistory?.last.flatMap { $0.date >= (currentWheel.packChangedAt ?? .distantPast) ? $0.capacityWh : nil } ?? nominal
        battery.reset(capacityWh: learned > nominal * 0.6 && learned < nominal * 1.4 ? learned : nominal, seed: currentWheel.learnedWhPerKm)
        truePercent = 0
        rangeKm = 0
        applyCells()
        toast(.ok, "dot.radiowaves.left.and.right", L("wh.connectedT", ["m": currentWheel.model]),
              L("wh.connectedB", ["p": brand.protocolName, "c": wheel.cells]))
        if !isLocked, personalLimit == nil, !settings.demoMode,
           !UserDefaults.standard.bool(forKey: "gyra.limitAsked." + d.id.uuidString) {
            askLock = true
            UserDefaults.standard.set(true, forKey: "gyra.limitAsked." + d.id.uuidString)
        }
        wheel.send(.requestSettings)
    }

    private func linkNotice(_ message: String) {
        guard UserDefaults.standard.bool(forKey: "gyra.linkNotices") else { return }
        toast(.warn, "antenna.radiowaves.left.and.right", message, currentWheel.displayName)
        if settings.voiceOn { voice.say(message, speed: telemetry.speed, urgent: true) }
        if UIApplication.shared.applicationState != .active { Notifier.post(message, currentWheel.displayName) }
    }

    private func disconnected(_ reason: LinkEnd, stats: DecoderStats) {
        helmetPolicy = HelmetAlertPolicy()
        if diagnostics.end(reason, stats: stats) { linkNotice("Connexion à la roue perdue") }
        nextPhoneCheck = .distantPast
        if enabledPhoneMonitor {
            UIDevice.current.isBatteryMonitoringEnabled = false
            enabledPhoneMonitor = false
        }
        journal.stop()
        if rangeConfigured, battery.hasObservedConsumption,
           let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) {
            settings.knownWheels[i].learnedWhPerKm = battery.whPerKm
        }
        monitor.finish()
        fall.reset()
        if monitor.armed != nil {
            monitor.arm(nil)
            Notifier.post("Surveillance interrompue", "La liaison Bluetooth est perdue.", critical: false)
        }
        speedWarning = SpeedWarning()
        warnedPWM = false
        warnedHeat = false
        warnedAmps = false
        warnedCharge = false
        chargeStart = nil
        chargeETA = nil
        lostAt = .now
        tracking.stopSharing()
        location.setRiding(false)
        defer {
            telemetry = Telemetry()
            isRiding = false
            liveActivity.end()
        }
        if let i = settings.knownWheels.firstIndex(where: { $0.id == settings.currentWheelID }) {
            if (seriesConfirmed && telemetry.voltage > 0 && battery.anchored) || telemetry.reportedBatteryPercent != nil {
                settings.knownWheels[i].lastBattery = truePercent
                settings.knownWheels[i].lastBatteryAt = telemetry.timestamp
            }
            settings.knownWheels[i].lastLatitude = location.location?.coordinate.latitude
            settings.knownWheels[i].lastLongitude = location.location?.coordinate.longitude
        }
        if recorder.isRecording, recordingWheel == settings.currentWheelID { recordBatteryHealth(atDisconnect: true) }
        if reason.unexpected, recorder.isRecording, telemetry.speed > 5 {
            recorder.markIncident(cause: .signalLoss, speed: telemetry.speed, pwm: telemetry.pwm, g: fall.lastG, location: location.location)
        }
        recorder.interrupt()
        // Roue éteinte à l’arrivée : le trajet est enregistré si elle ne revient pas dans les 90 s
        // (une simple coupure Bluetooth en roulant ne coupe donc pas le trajet en deux).
        if recorder.isRecording {
            let name = recordingName
            tripCloser?.cancel()
            tripCloser = Task { [weak self] in
                try? await Task.sleep(for: .seconds(90))
                guard !Task.isCancelled, let self, !self.isConnected else { return }
                self.recorder.finish(wheelName: name)
            }
        }
    }

    /// L’app va être fermée : on enregistre le trajet en cours plutôt que de le perdre.
    func appWillTerminate() {
        journal.stop()
        monitor.finish()
        tripCloser?.cancel()
        recorder.interrupt()
        recorder.finish(wheelName: recordingName)
        try? modelContext?.save()
    }

    /// Limite réellement envoyée à la roue pour la vitesse max (calibrage GPS compris).
    var limiterWheelLimit: Int {
        limiter.wheelLimit(for: settings.workshop.maxSpeed, calibration: settings.workshop.gpsCalibration)
    }

    // MARK: Bridage définitif

    /// Bridage définitif de l’atelier (certificat + protection anti-débridage).
    var currentLock: WheelLock? {
        _ = locksVersion
        return WheelLocks.get(currentWheel.id).flatMap { $0.isOfficial ? $0 : nil }
    }
    var isLocked: Bool { currentLock != nil }
    /// Pays du bridage (drapeau et loi du certificat).
    var lockCountry: String { currentLock?.countryCode ?? currentCountry }

    /// Pays où se trouve l’iPhone (France ou Belgique), d’après le GPS ; sinon la région de l’iPhone.
    var currentCountry: String {
        if let c = SharedStore.defaults.string(forKey: "gyra.country") { return c }
        return Locale.current.region?.identifier == "FR" ? "FR" : "BE"
    }

    /// Met à jour le pays à partir de la position (au plus toutes les 30 min).
    func refreshCountry() async {
        let key = "gyra.countryAt"
        guard let loc = location.location,
              Date().timeIntervalSince1970 - SharedStore.defaults.double(forKey: key) > 1800 else { return }
        guard let pm = try? await CLGeocoder().reverseGeocodeLocation(loc).first, let iso = pm.isoCountryCode else { return }
        SharedStore.defaults.set(iso == "FR" ? "FR" : "BE", forKey: "gyra.country")
        SharedStore.defaults.set(Date().timeIntervalSince1970, forKey: key)
    }
    /// Limite personnelle (sans protection ni certificat).
    var personalLimit: Double? {
        _ = locksVersion
        return PersonalLimits.get(currentWheel.id)
    }

    /// Seuil personnel local. Le simulateur peut aussi appliquer une limite.
    func setPersonalLimit(_ v: Double?) {
        let w = currentWheel
        guard w.id != Self.noWheel.id else { return }
        PersonalLimits.set(w.id, v)
        locksVersion += 1
        if let v {
            if wheel.state == .demo { wheel.send(.setSpeedLimit(Int(v))) }
            toast(.ok, "gauge.with.dots.needle.33percent", "Seuil Gyra enregistré à \(nf(v)) km/h", "La vitesse maximale du contrôleur reste inchangée.")
        } else {
            toast(.ok, "gauge.with.dots.needle.67percent", L("plim.removed"))
        }
    }

    /// No current physical profile has a verified write + controller readback for this operation.
    func lockCurrentWheel(by: String? = nil, limit: Double? = nil) {
        toast(.warn, "exclamationmark.triangle", "Bridage non confirmé",
              "Aucune écriture validée pour ce contrôleur. Aucun certificat créé.")
    }

    var controllerLimitText: String {
        guard wheel.physicalConnection, wheel.hasSample, !wheel.stale,
              let value = telemetry.reportedLimit else { return "Limite du contrôleur inconnue" }
        return "Limite lue · " + nf(value, 1) + " km/h"
    }

    /// Menu caché uniquement.
    func unlockWheel(_ id: UUID) {
        let serial = WheelLocks.get(id)?.serial
        WheelLocks.set(id, nil)
        locksVersion += 1
        if let serial { Task { await account.removeLock(serial: serial) } }
        toast(.warn, "lock.open.fill", L("lock.removed"))
    }

    // MARK: Assistance à distance

    /// État de la roue envoyé à l’atelier (chiffré pour lui seul), avec la boîte noire si elle est demandée.
    func assistState(blackbox: Bool) -> AssistState {
        let w = currentWheel, t = telemetry
        var fd = FetchDescriptor<Incident>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        fd.fetchLimit = 20
        let incidents = (try? modelContext?.fetch(fd)) ?? []
        let list: [AssistIncident] = incidents.enumerated().map { i, inc in
            let win: [[Double]]? = blackbox && i < 5 ? stride(from: 0, to: inc.window.count, by: 5).map { inc.window[$0] } : nil
            return AssistIncident(date: inc.date, cause: inc.causeRaw, speed: inc.speed, pwm: inc.pwm, g: inc.shockG, window: win)
        }
        let attempts: Int = modelContext.flatMap { try? $0.fetchCount(FetchDescriptor<UnlockEvent>()) } ?? 0
        let lock = currentLock
        return AssistState(date: .now, name: account.user?.display ?? intercom.riderName, wheel: w.displayName, serial: w.serial,
                           brand: w.brand.displayName, connected: isConnected, battery: truePercent, voltage: t.voltage, cells: wheel.cells,
                           cellMin: t.cellVoltages.min(), cellMax: t.cellVoltages.max(), temperature: t.temperature,
                           odometer: t.totalDistance > 0 ? t.totalDistance : w.odometerKm,
                           healthPct: battery.capacityWh / max(1, w.capacityWh) * 100, resistance: battery.internalResistance,
                           errorCode: t.errorCode, locked: lock != nil, lockLimit: lock?.limit, lockDate: lock?.date,
                           reportedLimit: t.reportedLimit, unlockAttempts: attempts, incidents: list, appBuild: updates.installedBuild)
    }

    // MARK: Batterie

    /// Capacité saisie par le propriétaire (Wh) : sert au vrai pourcentage, à l’autonomie et à la santé.
    func setCapacity(_ wh: Double) {
        guard wh >= 100, wh <= 20_000, let i = settings.knownWheels.firstIndex(where: { $0.id == currentWheel.id }) else { return }
        settings.knownWheels[i].capacityChosen = true
        settings.knownWheels[i].manualCapacityOverride = true
        settings.knownWheels[i].packChangedAt = .now
        settings.knownWheels[i].capacityWh = wh
        battery.reset(capacityWh: wh)
        toast(.ok, "battery.100percent", L("bat.capSaved", ["v": nf(wh)]))
    }

    // MARK: Compte

    /// Le pseudo et la photo du compte servent partout (intercom, groupe, sorties, classement).
    func syncAccount() {
        if let u = account.user {
            if intercom.riderName != u.display { intercom.riderName = u.display }
            tracking.account = (u.id, u.avatarVer)
            // Nouveau téléphone : aucun trajet ici mais une sauvegarde en ligne → on la récupère toute seule.
            Task { [weak self] in
                guard let self else { return }
                await self.clubs.refresh()
                await self.refreshBackupInfo()
                if self.backupInfo?.date != nil, (try? self.modelContext?.fetchCount(FetchDescriptor<Trip>())) == 0 {
                    await self.restoreBackup()
                }
            }
        } else {
            tracking.account = nil
        }
    }

    // MARK: Annonces vocales du groupe

    /// « Karim est à 400 mètres », « Sarah a 12 % de batterie » : dans le casque, sans regarder l’écran.
    private func announceGroup() {
        guard groupVoice, isRiding, let me = location.location else { return }
        let now = Date()
        for m in tracking.live where !m.isMe {
            guard let c = m.coordinate, let up = m.updated, now.timeIntervalSince(up) < 60, m.alert == nil else { continue }
            let d = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
            let last = groupSaid[m.id]
            // Distance : au-delà de 300 m, puis à chaque écart supplémentaire de 200 m (au plus toutes les 2 min).
            if d > 300, last == nil || (d > (last?.dist ?? 0) + 200 && now.timeIntervalSince(last!.date) > 120) {
                voice.say(L("gv.far", ["n": m.name, "d": d < 1000 ? "\(nf((d / 50).rounded() * 50)) \(L("gv.m"))" : "\(nf(d / 1000, 1)) \(L("gv.km"))"]), speed: telemetry.speed)
                groupSaid[m.id] = (d, now)
            } else if d < 150, last != nil {
                groupSaid[m.id] = nil                       // de nouveau ensemble
            }
            if m.battery > 0, m.battery < 15, !lowBatSaid.contains(m.id) {
                lowBatSaid.insert(m.id)
                voice.say(L("gv.lowBat", ["n": m.name, "b": nf(m.battery)]), speed: telemetry.speed)
            }
        }
    }

    // MARK: Parcours suivi

    private(set) var localTrace: TraceDrawing?
    private(set) var turnInstruction: String?
    @ObservationIgnored private var turns: [LocalGuide.Turn] = []
    @ObservationIgnored private var turnIndex = 0
    @ObservationIgnored private var announcedTurn = -1
    @ObservationIgnored private var guidePath: RidePath?

    func startRoute(_ r: CommunityService.RouteDetail, turns: [LocalGuide.Turn] = []) {
        let points = r.coordinates
        guard points.count > 1, points.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) else {
            toast(.warn, "map", "Tracé inutilisable")
            return
        }
        let path = RidePath(points)
        guard path.km > 0 else { toast(.warn, "map", "Tracé sans distance"); return }
        guidePath = path
        self.turns = turns
        turnIndex = 0; announcedTurn = -1; turnInstruction = nil
        localTrace = r.id.hasPrefix("offline-") ? TraceDrawing(points.map { Optional($0) }) : nil
        activeRoute = r
        routeIndex = 0; routeProgress = 0; routeAnnounced = []; offRoute = false
        voice.say(L("rt.startSay", ["n": r.name, "d": nf(r.distanceKm, 1)]), urgent: true)
        routeLoop?.cancel()
        routeLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.routeTick()
            }
        }
    }

    func stopRoute() {
        routeLoop?.cancel(); routeLoop = nil
        activeRoute = nil
        turns = []; guidePath = nil; turnInstruction = nil; localTrace = nil
        offRoute = false
    }

    private func routeTick() {
        guard let r = activeRoute, let path = guidePath, let loc = location.location,
              (0...60).contains(loc.horizontalAccuracy), abs(loc.timestamp.timeIntervalSinceNow) < 12,
              let match = path.position(loc.coordinate, previous: routeProgress * path.km, near: routeIndex) else {
            turnInstruction = nil
            return
        }
        let pts = path.points
        let bestD = match.offset * 1000
        if bestD <= 60 {
            routeIndex = max(routeIndex, match.index)
            routeProgress = max(routeProgress, min(1, match.along / path.km))
        }
        if bestD <= 35 && !turns.isEmpty {
            let meters = routeProgress * r.distanceKm * 1000
            while turnIndex < turns.count && turns[turnIndex].meters < meters - 18 { turnIndex += 1 }
            if turnIndex < turns.count {
                let cue = turns[turnIndex]
                let ahead = max(0, cue.meters - meters)
                turnInstruction = (ahead > 15 ? nf(ahead) + " m · " : "") + cue.text
                if announcedTurn != turnIndex, ahead < max(45, displaySpeed * 2.5), settings.voiceOn {
                    announcedTurn = turnIndex
                    voice.say(ahead > 15 ? "Dans " + nf(ahead) + " mètres, " + cue.text : cue.text, speed: displaySpeed)
                }
            } else { turnInstruction = nil }
        } else { turnInstruction = nil }
        let wasOff = offRoute
        offRoute = bestD > 60
        if offRoute, Date().timeIntervalSince(lastOffRouteSay) > 60 {
            lastOffRouteSay = .now
            voice.say(L("rt.offSay", ["d": nf((bestD / 10).rounded() * 10)]), urgent: true)
        } else if wasOff, !offRoute {
            voice.say(L("rt.backSay"))
        }
        for q in [25, 50, 75] where Int(routeProgress * 100) >= q && !routeAnnounced.contains(q) {
            routeAnnounced.insert(q)
            voice.say(L("rt.progressSay", ["p": q, "d": nf(r.distanceKm * (1 - routeProgress), 1)]))
        }
        if routeProgress > 0.97, let end = pts.last,
           loc.distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude)) < 60 {
            voice.say(L("rt.doneSay"), urgent: true)
            toast(.ok, "flag.checkered", L("rt.doneT", ["n": r.name]))
            let id = r.id
            if !id.hasPrefix("offline-") { Task { await community.rodeRoute(id) } }
            stopRoute()
        }
    }

    // MARK: Alerte de groupe

    static let alertKinds = ["breakdown", "flat", "battery", "fall", "help"]

    /// Problème en sortie : les membres du groupe le voient tout de suite (carte en rouge, notification, voix).
    func raiseAlert(_ kind: String) {
        myAlert = kind
        tracking.myAlert = kind
        tracking.publishNow(location: location.location, name: intercom.riderName, speed: telemetry.speed, battery: truePercent, rangeKm: rangeKm)
        toast(.crit, "exclamationmark.triangle.fill", L("alert.sentT"), L("alert.sentB", ["k": L("alert.\(kind)")]))
        alertLoop?.cancel()
        // Même roue éteinte (panne) : la position continue de partir toutes les 5 s.
        alertLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.myAlert != nil else { return }
                self.tracking.tick(location: self.location.location, name: self.intercom.riderName, speed: self.telemetry.speed,
                                   battery: self.truePercent, rangeKm: self.rangeKm, share: true)
            }
        }
    }

    func clearAlert() {
        guard myAlert != nil else { return }
        myAlert = nil
        tracking.myAlert = nil
        alertLoop?.cancel(); alertLoop = nil
        tracking.publishNow(location: location.location, name: intercom.riderName, speed: telemetry.speed, battery: truePercent, rangeKm: rangeKm)
        if !(settings.shareLocationWhenConnected && isConnected) { tracking.stopSharing() }
        toast(.ok, "checkmark.circle.fill", L("alert.cleared"))
    }

    func distanceText(to m: ClubMember) -> String {
        guard let me = location.location, let c = m.coordinate else { return "" }
        let d = me.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        return d < 1000 ? "\(nf((d / 10).rounded() * 10)) m" : "\(nf(d / 1000, 1)) km"
    }

    /// Itinéraire vers un membre (Plans).
    func directions(to m: ClubMember) {
        guard let c = m.coordinate else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = m.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    // MARK: Mise à jour

    /// Au lancement et au retour dans l’appli (au plus toutes les 6 h) : prévient s’il existe une nouvelle version.
    func checkForUpdate() {
        if let last = updates.lastCheck, Date().timeIntervalSince(last) < 15 * 60 { return }
        Task {
            guard await updates.check(), let r = updates.latest else { return }
            let key = "gyra.updateNotified"
            guard SharedStore.defaults.integer(forKey: key) != r.build else { return }
            SharedStore.defaults.set(r.build, forKey: key)
            toast(.cyan, "arrow.down.app.fill", L("up.available", ["b": r.build]), L("up.tap"))
            Notifier.post(L("up.available", ["b": r.build]), L("up.tap"))
            showUpdate = true
        }
    }

    // MARK: Suivi (MQTT)

    private func startTracking() {
        tracking.start(channel: intercom.channel)
        tracking.onGroupAlert = { [weak self] m in
            guard let self, let a = m.alert else { return }
            let dist = distanceText(to: m)
            let msg = L("alert.from", ["n": m.name, "k": L("alert.\(a)"), "d": dist])
            toast(.crit, "exclamationmark.triangle.fill", msg, L("alert.tap"))
            Notifier.post(L("alert.groupT"), msg, critical: true)
            voice.say(msg, urgent: true)
            sound.beep(frequency: 1320, duration: 0.25, volume: 0.4)
        }
        chat.account = account
        community.account = account
        profiles.account = account
        clubs.account = account
        Task { [weak self] in
            await self?.clubs.refresh()
            await self?.refreshBackupInfo()
            // Sauvegarde automatique : une fois par jour au plus.
            if let self, self.account.isSignedIn,
               Date().timeIntervalSince(SharedStore.defaults.object(forKey: "gyra.backupAt") as? Date ?? .distantPast) > 86_400 {
                await self.backupNow(silent: true)
            }
        }
        guide.say = { [weak self] text in self?.voice.say(text, speed: self?.telemetry.speed ?? 0, urgent: true) }
        // Suis-moi : on recalcule toutes les 2 s.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.guide.isOn else { continue }
                self.guide.tick(me: self.location.location, live: self.tracking.live)
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.profiles.refreshDuels()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        Task { await community.loadPlaces() }
        // Annonces vocales du groupe : toutes les 20 s pendant qu’on roule.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                self?.announceGroup()
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.chat.pollUnread()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        tracking.onSighting = { [weak self] s in
            guard let self else { return }
            let msg = L("at.seenB", ["h": clockString(s.date)])
            toast(.warn, "shield.fill", L("at.seenT"), msg)
            if settings.instantTheftAlert { Notifier.post(L("at.seenT"), msg, critical: true) }
        }
        if stolen { tracking.resumeTheft(wheelName: currentWheel.name, stolen: true) }
        // Repérage des roues volées : toutes les roues qui passent à portée Bluetooth.
        wheel.onSeen = { [weak self] name, rssi in
            guard let self else { return }
            tracking.wheelSeen(name: name, rssi: rssi, at: location.location)
        }
        Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.tracking.stolenTags.isEmpty else { return }
                self.wheel.sweep()
            }
        }
        publishStats()
    }

    // MARK: Sauvegarde du compte

    func refreshBackupInfo() async {
        struct I: Decodable { var size: Int; var updated: Double }
        guard account.isSignedIn, let r = await account.request("GET", "me/backup/info"), r.1 == 200,
              let i = try? JSONDecoder().decode(I.self, from: r.0) else { backupInfo = nil; return }
        backupInfo = (i.size, i.updated > 0 ? Date(timeIntervalSince1970: i.updated) : nil)
    }

    /// Trajets, roues et réglages envoyés sur le serveur (format commun avec Android).
    func backupNow(silent: Bool = false) async {
        guard account.isSignedIn, let ctx = modelContext, let trips = try? ctx.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.start)])) else { return }
        guard let data = BackupCodec.encode(trips: Array(trips.filter { !$0.tags.contains("edited") }.suffix(1500)), wheels: settings.knownWheels, contacts: settings.contacts,
                                            channel: intercom.channel, rider: intercom.riderName) else { return }
        var req = URLRequest(url: URL(string: "https://gyrocare.be/api/gyra/me/backup")!, timeoutInterval: 60)
        req.httpMethod = "PUT"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("iPhone", forHTTPHeaderField: "X-Gyra-Device")
        if let t = Keychain.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data
        let ok = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode == 200
        if ok { SharedStore.defaults.set(Date(), forKey: "gyra.backupAt") }
        await refreshBackupInfo()
        if !silent { toast(ok ? .ok : .warn, ok ? "icloud.and.arrow.up" : "exclamationmark.icloud", ok ? L("bk.saved") : L("bk.fail")) }
    }

    /// Récupère la sauvegarde : trajets manquants, noms et capacités des roues, contacts d’urgence, canal.
    func restoreBackup() async {
        guard account.isSignedIn, let ctx = modelContext else { return }
        var req = URLRequest(url: URL(string: "https://gyrocare.be/api/gyra/me/backup")!, timeoutInterval: 60)
        if let t = Keychain.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let root = BackupCodec.decode(d) else { toast(.warn, "exclamationmark.icloud", L("bk.none")); return }
        let have = Set(((try? ctx.fetch(FetchDescriptor<Trip>())) ?? []).map { Int($0.start.timeIntervalSince1970) })
        var added = 0
        for t in root["trips"] as? [[String: Any]] ?? [] {
            guard let s = (t["start"] as? NSNumber)?.doubleValue, let e = (t["end"] as? NSNumber)?.doubleValue,
                  !have.contains(Int(s / 1000)) else { continue }
            let pts: [TripSample] = (t["pts"] as? [[Any]] ?? []).compactMap { p in
                guard p.count >= 5 else { return nil }
                return TripSample(t: (p[0] as? NSNumber)?.doubleValue ?? 0, speed: (p[1] as? NSNumber)?.doubleValue ?? 0,
                                  pwm: (p[2] as? NSNumber)?.doubleValue ?? 0, voltage: 0, current: 0,
                                  lat: (p[3] as? NSNumber)?.doubleValue, lon: (p[4] as? NSNumber)?.doubleValue, surface: nil)
            }
            let start = Date(timeIntervalSince1970: s / 1000)
            let num: (String) -> Double = { (t[$0] as? NSNumber)?.doubleValue ?? 0 }
            let trip = Trip(start: start, end: Date(timeIntervalSince1970: e / 1000), name: L("trip.auto", ["h": clockString(start)]),
                            wheelName: t["wheel"] as? String ?? "", distanceKm: num("km"), avgSpeed: num("avg"),
                            maxSpeed: num("max"), whPerKm: num("wh"), score: Int(num("score")),
                            tips: [], tags: t["tags"] as? [String] ?? [], samples: pts)
            ctx.insert(trip); added += 1
        }
        try? ctx.save()
        var map: [String: [String: Any]] = [:]
        for w in root["wheels"] as? [[String: Any]] ?? [] {
            guard let name = w["name"] as? String else { continue }
            let model = w["model"] as? String ?? ""
            map[name] = ["model": model, "capacityWh": (w["capacityWh"] as? NSNumber)?.doubleValue ?? 2400]
            if let i = settings.knownWheels.firstIndex(where: { $0.name == name }), !model.isEmpty {
                settings.knownWheels[i].model = model
            }
        }
        SharedStore.defaults.set(map, forKey: "gyra.restoredWheels")
        if let st = root["settings"] as? [String: Any] {
            if settings.contacts.isEmpty, let cs = st["contacts"] as? [[String: Any]] {
                settings.contacts = cs.compactMap { c in
                    guard let n = c["name"] as? String, let p = c["phone"] as? String else { return nil }
                    let nt = c["ntfy"] as? String ?? ""
                    return EmergencyContact(name: n, phone: p, ntfyTopic: nt.isEmpty ? nil : nt, primary: false)
                }
            }
            if let ch = st["channel"] as? String, !ch.isEmpty, intercom.channel == "gyrocare" { intercom.channel = ch }
        }
        publishStats()
        toast(.ok, "icloud.and.arrow.down", L("bk.restored", ["n": added]))
    }

    // MARK: Tracé GPX reçu (Komoot › Télécharger › Ouvrir avec Gyra)

    /// Le tracé est gardé sur le téléphone, les fenêtres ouvertes sont fermées, et il s’affiche tout de suite sur la carte.
    func receiveGPX(_ gpx: IncomingGPX) {
        let stored = LocalRoutes.add(name: gpx.name, points: gpx.points)
        showUpdate = false
        showWheelPicker = false
        smsDraft = nil
        importedRoute = stored
        selectedTab = 1
        startRoute(stored.detail)
        toast(.ok, "point.bottomleft.forward.to.point.topright.scurvepath", L("gin.done", ["n": gpx.name]),
              L("gin.doneB", ["k": nf(stored.km, 1)]))
    }

    // MARK: Balade (tracé Komoot ou partagé, suivi ensemble)

    /// Rejoindre la balade : on suit le tracé et on passe dans le groupe de la balade
    /// (même canal pour tous ses participants : positions, vitesse, batterie et intercom en direct).
    /// Rejoindre une sortie en direct (aussi en retard) : groupe de la balade (positions, vitesse, batterie, intercom)
    /// et, s’il y en a un, son tracé. Renvoie un message d’erreur, ou « nil » si c’est bon ; « needsPassword » si protégée.
    @discardableResult
    func joinBalade(_ r: GroupRide, password: String? = nil) async -> (error: String?, needsPassword: Bool) {
        let res = await tracking.joinLive(r.id, name: intercom.riderName, battery: truePercent, rangeKm: rangeKm, password: password)
        guard let key = res.key else { return (res.error, res.needsPassword) }
        if SharedStore.defaults.string(forKey: "gyra.prevChannel") == nil {
            SharedStore.defaults.set(intercom.channel, forKey: "gyra.prevChannel")
        }
        intercom.channel = "b-" + String(key.prefix(30))
        tracking.setChannel(intercom.channel)
        balade = (r.id.uuidString, r.title)
        if let rid = r.routeID, let detail = await community.route(rid) { startRoute(detail) }
        selectedTab = 1
        if settings.shareLocationWhenConnected && isConnected {
            tracking.publishNow(location: location.location, name: intercom.riderName, speed: telemetry.speed, battery: truePercent, rangeKm: rangeKm)
        }
        toast(.violet, "person.3.fill", L("bl.joinedT", ["n": r.title]), L("bl.joinedB"))
        return (nil, false)
    }

    func leaveBalade() {
        stopRoute()
        if let prev = SharedStore.defaults.string(forKey: "gyra.prevChannel") {
            intercom.channel = prev
            tracking.setChannel(intercom.channel)
            SharedStore.defaults.removeObject(forKey: "gyra.prevChannel")
        }
        balade = nil
    }

    /// Position de chaque membre du groupe le long du tracé (km parcourus), pour la vue « Sur le tracé ».
    func routeStandings() -> [(member: ClubMember, km: Double)] {
        guard let r = activeRoute else { return [] }
        let pts = r.coordinates
        guard pts.count > 1 else { return [] }
        var cum: [Double] = [0]
        for (a, b) in zip(pts, pts.dropFirst()) { cum.append(cum.last! + RangePlanner.dist(a, b)) }
        return tracking.live.compactMap { m in
            guard let c = m.coordinate else { return nil }
            var best = (i: 0, d: Double.infinity)
            for (i, p) in pts.enumerated() { let d = RangePlanner.dist(c, p); if d < best.d { best = (i, d) } }
            return best.d < 0.5 ? (m, cum[best.i]) : (m, -1)
        }
        .sorted { $0.km > $1.km }
    }

    // MARK: Autonomie en roulant

    func startRangeWatch(_ plan: RangePlan) {
        guard planningPercent != nil else { return }
        rangeArrival = nil
        rangeAlong = 0
        rangeRemaining = nil
        routeEnergy = RideEnergy()
        rangeRate = nil
        rangeWatch = plan
        rangeSaid = nil
        rangeLoop?.cancel()
        rangeLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let p = self.rangeWatch else { return }
                if let fix = self.location.location, abs(fix.timestamp.timeIntervalSinceNow) < 30,
                   fix.horizontalAccuracy >= 0, fix.horizontalAccuracy < 100,
                   let pct = self.livePercent, self.liveRangeAvailable,
                   let progress = p.path.position(fix.coordinate, previous: self.rangeAlong) {
                    self.rangeAlong = progress.along
                    let left = progress.remaining + progress.offset * 1.25
                    self.rangeRemaining = left
                    if left < 0.15 && RangePlanner.dist(fix.coordinate, p.destination) < 0.15 {
                        self.voice.say(L("rg.arrived"), speed: self.telemetry.speed)
                        self.stopRangeWatch(); return
                    }
                    let rate = self.routeEnergy.routeRate(planned: p.whPerKm)
                    self.rangeRate = rate
                    let arrival = min(100, pct - left * rate / max(1, self.battery.capacityWh) * 100)
                    self.rangeArrival = arrival
                    // Annonce au départ, puis à chaque palier de 10 %.
                    let bucket = arrival <= 0 ? -2 : (arrival < p.warningPercent ? -1 : Int((arrival / 10).rounded(.down)))
                    if bucket != self.rangeSaid {
                        self.rangeSaid = bucket
                        let msg = arrival > 0 ? L("rg.say", ["p": nf(max(0, arrival))]) : L("rg.sayShort")
                        self.voice.say(msg + (arrival < p.warningPercent && (p.chargerAlong ?? -1) >= self.rangeAlong ? " " + (p.charger.map { L("rg.sayCharge", ["n": $0.name]) } ?? "") : ""),
                                       speed: self.telemetry.speed)
                    }
                } else {
                    self.rangeRate = nil
                    self.rangeArrival = nil
                    self.rangeRemaining = nil
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stopRangeWatch() {
        rangeLoop?.cancel(); rangeLoop = nil
        routeEnergy = RideEnergy()
        rangeRate = nil
        rangeWatch = nil; rangeArrival = nil; rangeRemaining = nil; rangeAlong = 0
    }

    // MARK: Nom de la roue

    /// Le membre donne le modèle exact (ou un surnom) : il remplace le modèle deviné et le nom Bluetooth partout dans l’appli,
    /// et sur son profil public. Ses anciens trajets suivent le nouveau nom.
    func renameWheel(_ id: UUID, to raw: String) {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, let i = settings.knownWheels.firstIndex(where: { $0.id == id }) else { return }
        let old = settings.knownWheels[i].displayName
        settings.knownWheels[i].model = name
        let new = settings.knownWheels[i].displayName
        if let ctx = modelContext, let trips = try? ctx.fetch(FetchDescriptor<Trip>()) {
            for t in trips where t.wheelName == old { t.wheelName = new }
            try? ctx.save()
        }
        toast(.ok, "pencil", L("wn.done", ["n": new]))
        publishStats()
    }

    // MARK: Vraie vitesse

    /// Vitesse affichée : celle de la roue corrigée par le calibrage GPS (si l’option est active).
    var displaySpeed: Double { telemetry.speed * (TrueSpeed.enabled ? settings.workshop.gpsCalibration : 1) }

    // MARK: Suis-moi

    func startGuide(_ m: ClubMember) { guide.start(m); guidingName = m.name }

    /// Meneur du groupe : visible en évidence par les autres, qui peuvent le suivre (guidage vocal).
    private(set) var leading = false
    func setLeading(_ on: Bool) {
        guard !on || settings.shareLocationWhenConnected else {
            toast(.warn, "location.slash", "Partage de position désactivé", "Active le partage dans le groupe pour guider les autres.")
            return
        }
        leading = on
        tracking.iLead = on
        guard settings.shareLocationWhenConnected && isConnected else { return }
        tracking.publishNow(location: location.location, name: intercom.riderName, speed: telemetry.speed, battery: truePercent, rangeKm: rangeKm)
        toast(.warn, "crown.fill", on ? L("ld.onT") : L("ld.offT"), on ? L("ld.onB") : "")
    }
    func stopGuide() { guide.stop(); guidingName = nil }

    // MARK: Santé de la batterie dans le temps

    /// Un point par semaine au plus : capacité estimée, résistance interne, consommation.
    func recordBatteryHealth(atDisconnect: Bool = false) {
        guard (atDisconnect || wheel.state == .connected), telemetry.voltage > 0,
              let i = settings.knownWheels.firstIndex(where: { $0.id == settings.currentWheelID }) else { return }
        if telemetry.totalDistance > settings.knownWheels[i].odometerKm {
            settings.knownWheels[i].odometerKm = telemetry.totalDistance
        }
        guard rangeConfigured, battery.internalResistance > 0, battery.whPerKm > 0 else { return }
        var history = settings.knownWheels[i].batteryHistory ?? []
        if let last = history.last, Date().timeIntervalSince(last.date) < 7 * 86400 { return }
        history.append(PackSnapshot(date: .now, internalResistance: battery.internalResistance,
                                    whPerKmAt20: battery.whPerKm, capacityWh: battery.capacityWh))
        settings.knownWheels[i].batteryHistory = Array(history.suffix(156))
    }

    // MARK: Profil public

    /// Km total, km par roue et trophées gagnés : visibles sur ton profil par les autres membres.
    func publishProfile(trips: [Trip]) {
        guard account.isSignedIn, let ctx = modelContext else { return }
        let total = trips.reduce(0) { $0 + $1.distanceKm }
        var perWheel: [String: Double] = [:]
        for t in trips { perWheel[t.wheelName, default: 0] += t.distanceKm }
        for w in settings.knownWheels where perWheel[w.displayName] == nil { perWheel[w.displayName] = 0 }
        let wheels = perWheel.sorted { $0.value > $1.value }.map { ProfileService.WheelKm(model: $0.key, brand: "", km: $0.value) }
        let hazards = (try? ctx.fetch(FetchDescriptor<HazardReport>())) ?? []
        let maint = (try? ctx.fetch(FetchDescriptor<MaintenanceRecord>())) ?? []
        let incidents = (try? ctx.fetchCount(FetchDescriptor<Incident>())) ?? 0
        var won = TrophyCatalog.build(trips: trips, hazards: hazards, maintenance: maint, incidents: incidents,
                                      hasContact: !settings.contacts.isEmpty).filter(\.unlocked).map(\.id)
        won += SeasonTrophy.earned(trips).map(\.id)
        Task { await profiles.upload(totalKm: total, wheels: wheels, trophies: won) }
    }

    /// Classement du club et comparaison au modèle : km du mois, série, consommation.
    func publishStats() {
        guard let ctx = modelContext, let records = try? ctx.fetch(FetchDescriptor<Trip>()) else { return }
        let trips = records.filter { !$0.tags.contains("edited") }
        let cal = Calendar.current
        let month = trips.filter { cal.isDate($0.start, equalTo: .now, toGranularity: .month) }
        let days = Set(trips.map { cal.startOfDay(for: $0.start) })
        var streak = 0
        var day = cal.startOfDay(for: .now)
        if !days.contains(day) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        while days.contains(day) { streak += 1; day = cal.date(byAdding: .day, value: -1, to: day)! }
        let model = trips.filter { $0.whPerKm > 0 && $0.distanceKm > 1 }
        let wh = model.isEmpty ? nil : model.reduce(0) { $0 + $1.whPerKm * $1.distanceKm } / model.reduce(0) { $0 + $1.distanceKm }
        let km = month.reduce(0) { $0 + $1.distanceKm }
        let medals = Challenges.medals(trips)
        publishProfile(trips: trips)
        tracking.publishStats(name: intercom.riderName, monthKm: km, streak: streak,
                              trips: month.count, model: currentWheel.model, whPerKm: wh)
        // Classement durable en ligne : par le compte si connecté, sinon de façon anonyme (signée par l’iPhone).
        let monthKey = TrackingHub.monthKey(.now), wheelModel = currentWheel.model, n = month.count, name = intercom.riderName, id = tracking.myID
        if account.isSignedIn {
            Task { await account.postStats(month: monthKey, km: km, trips: n, streak: streak, model: wheelModel, whPerKm: wh, medals: medals) }
        } else {
            Task { _ = await GyraAPI.postStats(id: id, name: name, month: monthKey, km: km, trips: n, streak: streak, model: wheelModel, whPerKm: wh) }
        }
    }

    private func trackingTick(_ t: Telemetry) {
        let w = currentWheel
        tracking.tick(location: location.location, name: intercom.riderName, speed: t.speed, battery: truePercent, rangeKm: rangeKm,
                      share: (settings.shareLocationWhenConnected && isConnected) || myAlert != nil)
        if fleetSharing, isConnected, tracking.fleetDue {
            let attempts: Int = modelContext.flatMap { try? $0.fetchCount(FetchDescriptor<UnlockEvent>()) } ?? 0
            tracking.publishFleet(customer: intercom.riderName, wheel: w.displayName, battery: truePercent, limit: limit,
                                  odometer: t.totalDistance > 0 ? t.totalDistance : w.odometerKm, unlockAttempts: attempts, enabled: true)
        }
        goingHomeTick()
    }

    /// « Je rentre » : quand tu te rapproches de chez toi, ton contact reçoit l’heure d’arrivée, puis « bien arrivé ».
    private func goingHomeTick() {
        guard settings.goingHomeAuto, let h = settings.home, let loc = location.location,
              let contact = settings.contacts.first(where: \.primary) ?? settings.contacts.first,
              contact.ntfyTopic?.isEmpty == false else { return }
        let km = loc.distance(from: CLLocation(latitude: h.lat, longitude: h.lon)) / 1000
        switch home.update(km: km, riding: recorder.isRecording) {
        case .leaving(let eta):
            let msg = L("home.sent", ["h": clockString(eta)])
            Task { await emergency.alert(contacts: [contact], title: L("home.title"), message: msg, location: nil, priority: 3) }
            toast(.ok, "house.fill", L("home.title"), L("home.toast", ["n": contact.name, "h": clockString(eta)]))
        case .arrived:
            Task { await emergency.alert(contacts: [contact], title: L("home.title"), message: L("home.arrived"), location: nil, priority: 3) }
        case .none: break
        }
    }

    // MARK: Météo

    func refreshWeather() async {
        await weather.refresh(at: location.location)
        weatherReport = weather.report
        if let mins = weather.report?.rainInMinutes, mins <= 15, !rainSoon {
            rainSoon = true
            toast(.cyan, "cloud.rain.fill", L("wx.rainSoon"), L("wx.rainSoonB"))
            Notifier.post(L("wx.rainSoon"), L("wx.rainSoonB"))
            if settings.rainAuto {
                settings.profile = .rain
                pendingSoftPedals = true
                toast(.cyan, "drop.fill", L("rm.t"), L("rm.b"))
            }
        } else if weather.report?.rainInMinutes == nil { rainSoon = false }
    }

    // MARK: Toasts

    func toast(_ tone: Tone, _ icon: String, _ title: String, _ body: String = "") {
        let t = Toast(tone: tone, icon: icon, title: title, body: body)
        withAnimation(.snappy) { toasts.insert(t, at: 0); if toasts.count > 3 { toasts.removeLast() } }
        Task {
            try? await Task.sleep(nanoseconds: 5_200_000_000)
            withAnimation(.snappy) { toasts.removeAll { $0.id == t.id } }
        }
    }

    // MARK: Siri / Raccourcis / Centre de contrôle

    func perform(_ action: GyraAction) async -> String {
        switch action {
        case .lightToggle: setLight(!lightOn); return lightOn ? L("ctl.lightOn") : L("ctl.lightOff")
        case .battery: return L("siri.battery", ["p": nf(truePercent), "r": nf(rangeKm)])
        case .hazard: reportHazard(); return L("hz.done")
        case .panic: startPanic(); return L("pan.say")
        case .limitStatus: return L("siri.limit", ["v": nf(limit)])
        case .shareLocation: settings.shareLocationWhenConnected.toggle(); return L("grp.share")
        case .intercom: toggleIntercom(); return intercom.openMic ? L("ic.openOn") : L("ic.openOff")
        case .groupAlert:
            if myAlert != nil { clearAlert(); return L("watch.alertOff") }
            raiseAlert("help"); return L("watch.alertOn")
        }
    }
}

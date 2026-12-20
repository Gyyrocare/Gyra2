import CoreLocation
import CoreMotion
import Foundation
import MessageUI
import SwiftUI

/// Détection de chute fiabilisée.
///
/// Une alerte n’est proposée que si l’on ROULAIT vraiment juste avant :
/// - au moins 4 s d’affilée au-dessus de 8 km/h, dont la dernière seconde il y a moins de 2 s
///   (avant : « a dépassé 8 km/h » restait vrai jusqu’à l’alerte suivante, même roue rangée depuis longtemps) ;
/// - si le GPS est disponible, il doit confirmer le déplacement : une roue soulevée qui tourne dans le vide
///   (pour la poser contre un mur ou sur sa béquille) affiche une vitesse alors que le téléphone ne bouge pas.
/// Puis il faut l’un des deux signes de chute : choc sur le téléphone (> 2,5 g) suivi de l’arrêt, ou arrêt brutal
/// de la roue (> 10 km/h perdus en moins d’1 s). Enfin, 3 s de confirmation : si la roue repart, ce n’était pas
/// une chute. Le compte à rebours de 30 s reste là pour annuler.
@MainActor
final class FallDetector {
    private let motion = CMMotionManager()
    private(set) var lastG: Double = 0
    private var peakAt: Date?
    private var fastSince: Date?
    private var lastFast: Date?
    private var gpsFixAt: Date?
    private var gpsFastAt: Date?
    private var candidate: (at: Date, g: Double)?
    private var resumedAt: Date?
    var onFall: ((Double) -> Void)?

    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / 50
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let a = m?.userAcceleration else { return }
            let g = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            self.lastG = g
            if g > 2.5 { self.peakAt = .now }
        }
    }

    func reset() {
        candidate = nil; resumedAt = nil; peakAt = nil
        fastSince = nil; lastFast = nil; gpsFixAt = nil; gpsFastAt = nil; lastG = 0
    }

    func stop() { motion.stopDeviceMotionUpdates(); reset() }

    /// Vitesse GPS récente (km/h), nil si le GPS n’a pas de vitesse fiable.
    func gps(_ kmh: Double?) {
        guard let kmh else { return }
        gpsFixAt = .now
        if kmh > 6 { gpsFastAt = .now }
    }

    private func wasRiding(_ now: Date) -> Bool {
        guard let s = fastSince, let f = lastFast, f.timeIntervalSince(s) >= 4, now.timeIntervalSince(f) < 2 else { return false }
        if let fix = gpsFixAt, now.timeIntervalSince(fix) < 5 {
            guard let fast = gpsFastAt else { return false }
            return now.timeIntervalSince(fast) < 6
        }
        return true                                    // pas de GPS (tunnel, intérieur) : on se fie à la roue
    }

    /// Appelé à chaque trame de la roue.
    func update(_ t: Telemetry, previous: (Date, Double)?) {
        let now = Date()
        if let previous, t.timestamp.timeIntervalSince(previous.0) > 2 { reset() }
        // Confirmation d’une chute possible : la roue ne doit pas repartir pendant 3 s.
        if let c = candidate {
            if t.speed > 6 { resumedAt = resumedAt ?? now } else { resumedAt = nil }
            if let r = resumedAt, now.timeIntervalSince(r) >= 1 { candidate = nil; resumedAt = nil }
            else if resumedAt == nil && now.timeIntervalSince(c.at) >= 3 { candidate = nil; resumedAt = nil; onFall?(c.g) }
            return
        }
        if t.speed > 8 {
            if fastSince == nil { fastSince = now }
            lastFast = now
        } else if let f = lastFast, now.timeIntervalSince(f) > 2 {
            fastSince = nil
        }
        guard wasRiding(now) else { return }
        var g: Double?
        if let p = peakAt, now.timeIntervalSince(p) < 2, t.speed < 1.5 { g = max(lastG, 2.5) }
        if let prev = previous {
            let (d, v) = prev
            let dt = t.timestamp.timeIntervalSince(d)
            if dt > 0, dt < 1, v - t.speed > 10, t.speed < 2, t.pwm < 60 { g = g ?? lastG }
        }
        if let g {
            candidate = (now, g)
            peakAt = nil; fastSince = nil; lastFast = nil
        }
    }
}

/// Alertes aux proches : ntfy (notification instantanée) + SMS pré-rempli (iOS exige un appui pour l’envoyer).
@MainActor
final class EmergencyService {
    static let ntfyServer = URL(string: "https://ntfy.sh")!

    func mapsLink(_ loc: CLLocation?) -> String {
        guard let c = loc?.coordinate else { return "" }
        return "https://maps.apple.com/?ll=\(c.latitude),\(c.longitude)&q=Gyra"
    }

    @discardableResult
    func alert(contacts: [EmergencyContact], title: String, message: String, location: CLLocation?, priority: Int = 5) async -> (accepted: Int, attempted: Int) {
        var accepted = 0, attempted = 0
        let body = message + (location != nil ? "\n" + mapsLink(location) : "")
        for c in contacts {
            guard let topic = c.ntfyTopic, !topic.isEmpty else { continue }
            var req = URLRequest(url: Self.ntfyServer.appendingPathComponent(topic))
            req.httpMethod = "POST"
            req.httpBody = body.data(using: .utf8)
            req.setValue(title, forHTTPHeaderField: "Title")
            req.setValue("\(priority)", forHTTPHeaderField: "Priority")
            req.setValue("rotating_light", forHTTPHeaderField: "Tags")
            req.timeoutInterval = 10
            attempted += 1
            if let (_, response) = try? await URLSession.shared.data(for: req),
               let status = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(status) { accepted += 1 }
        }
        return (accepted, attempted)
    }

    func smsBody(message: String, location: CLLocation?) -> String {
        message + (location != nil ? " " + mapsLink(location) : "")
    }
}

/// Fenêtre SMS pré-remplie (le pilote ou un passant appuie sur Envoyer).
struct MessageComposer: UIViewControllerRepresentable {
    var recipients: [String]
    var body: String
    var onDone: () -> Void

    static var canSend: Bool { MFMessageComposeViewController.canSendText() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.recipients = recipients
        vc.body = body
        vc.messageComposeDelegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: MFMessageComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            controller.dismiss(animated: true)
            onDone()
        }
    }
}

/// SOS lumineux : le phare clignote « · · · — — — · · · » la nuit après une chute.
@MainActor
final class MorseSOS {
    private var task: Task<Void, Never>?
    func start(send: @escaping (Bool) -> Void) {
        stop()
        task = Task {
            let unit: UInt64 = 250_000_000
            let pattern: [(Bool, UInt64)] = [(true, 1), (false, 1), (true, 1), (false, 1), (true, 1), (false, 3),
                                              (true, 3), (false, 1), (true, 3), (false, 1), (true, 3), (false, 3),
                                              (true, 1), (false, 1), (true, 1), (false, 1), (true, 1), (false, 7)]
            while !Task.isCancelled {
                for (on, u) in pattern {
                    send(on)
                    try? await Task.sleep(nanoseconds: unit * u)
                    if Task.isCancelled { return }
                }
            }
        }
    }
    func stop() { task?.cancel(); task = nil }
}

/// Suivi du retour à la maison : on prévient une fois quand le trajet se rapproche nettement de chez toi,
/// puis une fois à l’arrivée.
struct GoingHome {
    enum Event { case leaving(Date), arrived }
    private var startKm: Double?
    private var minKm = Double.infinity
    private var sent = false
    private var since: Date?

    mutating func update(km: Double, riding: Bool) -> Event? {
        if sent, km < 0.15 {
            sent = false; startKm = nil; minKm = .infinity; since = nil
            return .arrived
        }
        guard riding else { if !sent { startKm = nil; minKm = .infinity; since = nil }; return nil }
        if startKm == nil { startKm = km; since = .now }
        minKm = min(minKm, km)
        guard !sent, let s = startKm, let t = since, km > 0.8, km < 40,
              Date().timeIntervalSince(t) > 120, s - km > 0.5, km <= minKm + 0.05 else { return nil }
        sent = true
        let eta = Date().addingTimeInterval(km * 1.3 / 18 * 3600)       // détours ×1,3 à 18 km/h de moyenne
        return .leaving(eta)
    }
}

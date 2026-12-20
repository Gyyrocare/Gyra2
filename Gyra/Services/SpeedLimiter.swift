import Foundation

/// Bridage belge : garde la roue à 25 km/h (vitesse maximale des EDM sur la voie publique).
///
/// Règles reprises de LynxDash :
/// - si la limite renvoyée par la roue dépasse la cible (DarknessBot, appli officielle, roue elle-même),
///   Gyra la remet dès que la vitesse passe sous 23 km/h, puis prévient et journalise ;
/// - InMotion P6 ne renvoie pas sa limite : elle est réaffirmée toutes les 15 s ;
/// - débridage seulement avec le casque X1 Plus connecté ET l’option atelier activée ;
/// - calibrage GPS : la limite envoyée vise 25 km/h réels, jamais au-dessus de 25 ;
/// - zones piétonnes / de rencontre et zones atelier : appliquées seulement quand on roule déjà assez lentement.
@MainActor
final class SpeedLimiter {
    struct Zone: Equatable {
        enum Kind: String { case pedestrian, shared, workshop }
        var kind: Kind
        var limit: Double
        var name: String?
    }

    private(set) var target: Double = 25
    private(set) var pendingZone: Zone?
    private(set) var activeZone: Zone?
    private(set) var tamperPending: Double?
    private var lastSent: Date = .distantPast
    private var lastSentLimit: Int?

    var onSend: ((Int) -> Void)?
    var onTamper: ((Double) -> Void)?
    var onRestored: ((Double, Double) -> Void)?          // (tentée, remise)
    var onZoneChange: ((Zone?, Bool) -> Void)?           // (zone, appliquée)

    /// Limite visible par le pilote (celle de la zone si elle est appliquée).
    var effectiveLimit: Double { min(target, activeZone?.limit ?? target) }

    func update(t: Telemetry, config: WorkshopConfig, helmetConnected: Bool, reportsLimit: Bool, zone: Zone?) {
        target = min(25, config.maxSpeed)

        // Zones : annonce immédiate, bridage seulement une fois assez lent.
        if zone != activeZone && zone != pendingZone {
            if let zone { pendingZone = zone; onZoneChange?(zone, false) }
            else if activeZone != nil { activeZone = nil; pendingZone = nil; onZoneChange?(nil, true); forceSend() }
        }
        if let z = pendingZone, t.speed <= z.limit + 2 {
            activeZone = z; pendingZone = nil; onZoneChange?(z, true); forceSend()
        }

        let wanted = wheelLimit(for: effectiveLimit, calibration: config.gpsCalibration)

        // Débridage atelier : uniquement casque connecté + option activée.
        if config.allowHelmetUnlock && helmetConnected { return }

        if reportsLimit {
            // La roue met quelques instants à renvoyer une limite qu’on vient de lui envoyer.
            let settling = Date().timeIntervalSince(lastSent) < 5
            if let reported = t.reportedLimit {
                if !settling, reported > Double(wanted) + 0.5 {
                    // Débridage : au-dessus de 25 km/h, ou au-dessus de ce que Gyra avait déjà réglé.
                    // (Quand Gyra baisse lui-même la limite — calibrage, zone piétonne — ce n’est pas un débridage.)
                    if reported > 25.5 || lastSentLimit == wanted {
                        if tamperPending == nil { tamperPending = reported; onTamper?(reported) }
                    }
                    if t.speed < 23 { send(wanted) }
                } else {
                    if let attempted = tamperPending, reported <= Double(wanted) + 0.5 {
                        tamperPending = nil
                        onRestored?(attempted, reported)
                    }
                    // Limite plus basse que voulue (sortie de zone, calibrage relevé) : on la remonte.
                    if !settling, reported < Double(wanted) - 0.5 { send(wanted) }
                }
            } else if lastSentLimit != wanted, t.speed < 23, Date().timeIntervalSince(lastSent) > 3 {
                send(wanted)
            }
        } else if Date().timeIntervalSince(lastSent) > 15 {
            send(wanted)                                                 // InMotion P6
        }
    }

    /// Limite à envoyer pour obtenir `kmh` réels au GPS, jamais au-dessus de 25.
    func wheelLimit(for kmh: Double, calibration: Double) -> Int {
        let raw = kmh / max(0.5, calibration)
        return Int(min(25, min(kmh, raw).rounded(.down)))
    }

    private func forceSend() { lastSent = .distantPast; lastSentLimit = nil }

    private func send(_ limit: Int) {
        lastSent = .now
        lastSentLimit = limit
        onSend?(limit)
    }
}

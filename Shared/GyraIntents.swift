import AppIntents
import Foundation

/// Actions exposées à Siri, aux Raccourcis et au Centre de contrôle.
/// Les intents sont des LiveActivityIntent : le système les exécute dans le processus de l’appli,
/// qui seul tient la connexion Bluetooth à la roue.
enum GyraAction: String {
    case lightToggle, battery, hazard, panic, limitStatus, shareLocation, intercom, groupAlert
}

@MainActor
protocol GyraIntentHandling: AnyObject {
    func perform(_ action: GyraAction) async -> String
}

@MainActor
enum GyraIntentBridge {
    static weak var handler: GyraIntentHandling?
    static func run(_ action: GyraAction) async -> String {
        guard let handler else { return L("intent.openApp") }
        return await handler.perform(action)
    }
}

struct ToggleLightIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Allumer ou éteindre le phare"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.lightToggle)))
    }
}

struct BatteryIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Batterie de ma roue"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.battery)))
    }
}

struct ReportHazardIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Signaler un danger"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.hazard)))
    }
}

struct PanicIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Alerte panique"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.panic)))
    }
}

struct LimitStatusIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "État du bridage"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.limitStatus)))
    }
}

struct ShareLocationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Partager ma position"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.shareLocation)))
    }
}

struct IntercomIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Intercom de groupe"
    static var description = IntentDescription("Ouvre ou coupe ton micro pour parler au groupe.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.intercom)))
    }
}

struct GroupAlertIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Alerte au groupe"
    static var description = IntentDescription("Prévient le groupe que tu as besoin d’aide, avec ta position.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: await GyraIntentBridge.run(.groupAlert)))
    }
}

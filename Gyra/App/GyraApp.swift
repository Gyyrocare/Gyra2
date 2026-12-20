import SwiftData
import SwiftUI

@main
struct GyraApp: App {
    @State private var app = AppState()
    let container = StoreOpener.open()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(.dark)
                .tint(Theme.red)
                .environment(\.locale, app.language.locale)
                .id(app.language)                 // recharge les textes quand la langue change
                // Fichier GPX partagé depuis Komoot (ou Fichiers, Mail…) : « Ouvrir avec Gyra ».
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    if let gpx = GPXOpen.read(url) { app.receiveGPX(gpx) }
                    else { app.toast(.warn, "exclamationmark.triangle", L("gpx.bad")) }
                }
                .task {
                    if let problem = StoreOpener.problem { app.toast(.warn, "exclamationmark.triangle", L(problem)) }
                    app.modelContext = container.mainContext
                    DemoCleanup.run(container.mainContext)
                    app.start()
                }
        }
        .modelContainer(container)
    }
}

/// Ouverture de la base des trajets. Si elle ne s’ouvre pas (fichier abîmé, mise à jour ratée),
/// elle est mise de côté (jamais effacée) et une base neuve est créée sur le téléphone ; l’utilisateur est prévenu.
enum StoreOpener {
    /// Clé du message à afficher au démarrage, s’il y a eu un souci.
    nonisolated(unsafe) static var problem: String?

    static func open() -> ModelContainer {
        let schema = Schema([Trip.self, Incident.self, UnlockEvent.self, HazardReport.self, MaintenanceRecord.self, BatteryHealthPoint.self])
        let config = ModelConfiguration(schema: schema)
        if let c = try? ModelContainer(for: schema, configurations: config) { return c }
        // Mise de côté des fichiers de la base (avec ses journaux -wal / -shm).
        let url = config.url
        let stamp = Int(Date.now.timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let f = URL(fileURLWithPath: url.path + suffix)
            let backup = URL(fileURLWithPath: url.path + ".abime-\(stamp)" + suffix)
            try? FileManager.default.moveItem(at: f, to: backup)
        }
        if let c = try? ModelContainer(for: schema, configurations: config) {
            problem = "db.reset"
            return c
        }
        // Dernier recours : l’appli fonctionne, mais rien n’est gardé – on le dit clairement.
        problem = "db.memory"
        do {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        } catch {
            fatalError("Base de données impossible à créer : \(error)")
        }
    }
}

/// Les premières versions ajoutaient des trajets, incidents et entretiens d’exemple : on les efface une fois.
enum DemoCleanup {
    @MainActor
    static func run(_ ctx: ModelContext) {
        let key = "gyra.cleanup.records.v1"
        guard !SharedStore.defaults.bool(forKey: key) else { return }
        if let trips = try? ctx.fetch(FetchDescriptor<Trip>()) {
            for t in trips where t.tags.contains("demo") { ctx.delete(t) }
        }
        try? ctx.delete(model: Incident.self)
        try? ctx.delete(model: UnlockEvent.self)
        try? ctx.delete(model: MaintenanceRecord.self)
        try? ctx.delete(model: BatteryHealthPoint.self)
        try? ctx.save()
        SharedStore.defaults.set(true, forKey: key)
    }
}

import MapKit
import SwiftUI

/// Tracé reçu d’une autre appli (Komoot › Partager › Gyra, Fichiers, Mail…) : aperçu, puis le suivre,
/// l’enregistrer comme parcours, ou proposer une sortie de groupe avec ce tracé.
struct IncomingGPX: Identifiable {
    var id = UUID()
    var name: String
    var points: [CLLocationCoordinate2D]
}

enum GPXOpen {
    /// Lit un fichier ouvert « dans Gyra » (accès temporaire au fichier, copie dans la boîte de réception, etc.).
    static func read(_ url: URL) -> IncomingGPX? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var data: Data?
        // Fichier encore dans iCloud ou fourni par une autre appli : lecture coordonnée (télécharge si besoin).
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in data = try? Data(contentsOf: u) }
        if data == nil { data = try? Data(contentsOf: url) }
        let fallback = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? "Balade"
        guard let data, let r = RouteFile.parse(data, fallbackName: fallback) else { return nil }
        return IncomingGPX(name: r.name.isEmpty ? fallback : r.name, points: r.points)
    }
}

struct IncomingGPXSheet: View {
    let gpx: IncomingGPX
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var msg: String?
    @State private var proposeWith: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("gin.title")).font(.title2.bold())
                    Map(initialPosition: .rect(RouteDetailView.rect(gpx.points))) {
                        MapPolyline(coordinates: gpx.points).stroke(Theme.cyan, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        if let s = gpx.points.first { Annotation("", coordinate: s) { MapBadge(icon: "flag.fill", color: Theme.ok) } }
                    }
                    .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 22))
                    Text(L("gin.stats", ["k": nf(GPXImport.km(gpx.points), 1), "n": gpx.points.count])).font(.subheadline).foregroundStyle(Theme.fg2)
                    TextField(L("rp2.name"), text: $name)
                        .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
                    Button {
                        app.startRoute(CommunityService.RouteDetail(id: "gpx", userID: app.account.user?.id ?? "", author: "GPX", name: title,
                                                                    description: "", difficulty: 1, distanceKm: GPXImport.km(gpx.points),
                                                                    durationMin: GPXImport.km(gpx.points) / 18 * 60, whPerKm: nil, rides: 0,
                                                                    points: gpx.points.map { [$0.latitude, $0.longitude] }))
                        app.selectedTab = 1
                        dismiss()
                    } label: { Label(L("rt.follow"), systemImage: "location.north.line.fill") }
                    .buttonStyle(.gyraPrimary)
                    if app.account.isSignedIn {
                        Button { Task { _ = await save() } } label: { Label(busy ? L("gpx.busy") : L("rx.save"), systemImage: "square.and.arrow.down") }
                            .buttonStyle(.gyraSecondary).disabled(busy)
                        Button {
                            Task { if let id = await save() { proposeWith = id } }
                        } label: { Label(L("gin.ride"), systemImage: "person.3.fill") }
                        .buttonStyle(.gyraSecondary).disabled(busy)
                    } else {
                        Text(L("gin.needAccount")).font(.caption).foregroundStyle(Theme.fg3)
                    }
                    if let msg { Text(msg).font(.caption).foregroundStyle(Theme.fg2) }
                }
                .padding(20)
            }
            .background(Theme.ink2)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("cancel")) { dismiss() } } }
        }
        .onAppear { name = gpx.name }
        .sheet(item: Binding(get: { proposeWith.map { RouteRef(id: $0) } }, set: { proposeWith = $0?.id })) { ref in
            ProposeRideSheet(presetRoute: (ref.id, title)) { t, date, place, here, routeID in
                Task {
                    if let e = await app.tracking.proposeRide(title: t, date: date, meetingPoint: place,
                                                              at: here ? app.location.location?.coordinate : nil, routeID: routeID, password: ProposeRideSheet.takePassword()) {
                        app.toast(.warn, "exclamationmark.triangle", e)
                    } else {
                        app.toast(.ok, "calendar.badge.checkmark", L("grp.created"))
                        dismiss()
                    }
                }
            }
            .presentationDetents([.large])
        }
    }

    private struct RouteRef: Identifiable { var id: String }

    private var title: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? gpx.name : name }

    private func save() async -> String? {
        busy = true
        let r = await app.community.uploadRoute(name: title, points: gpx.points)
        msg = r.error ?? L("rx.saved")
        busy = false
        return r.id
    }
}

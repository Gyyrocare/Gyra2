import SwiftUI
import MapKit
import SQLite3
import UniformTypeIdentifiers

private enum RasterArchive {
    static var file: URL { URL.applicationSupportDirectory.appending(path: "local-map.mbtiles") }

    static func read(_ url: URL, path: MKTileOverlayPath? = nil) -> (Data, Int, Int, Int)? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8_000_000)
        let sql = "SELECT tile_data, zoom_level, tile_column, tile_row FROM tiles " +
            (path == nil ? "ORDER BY zoom_level" : "WHERE zoom_level=? AND tile_column=? AND tile_row=?") + " LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        if let path {
            guard (0...23).contains(path.z) else { return nil }
            let width = 1 << path.z
            guard (0..<width).contains(path.y), (0..<width).contains(path.x) else { return nil }
            sqlite3_bind_int64(statement, 1, Int64(path.z))
            sqlite3_bind_int64(statement, 2, Int64(path.x))
            sqlite3_bind_int64(statement, 3, Int64(width - 1 - path.y))
        }
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, 0))
        guard (1...8_000_000).contains(count) else { return nil }
        let z = Int(sqlite3_column_int64(statement, 1))
        let x = Int(sqlite3_column_int64(statement, 2))
        let y = Int(sqlite3_column_int64(statement, 3))
        guard (0...23).contains(z), (0..<(1 << z)).contains(x), (0..<(1 << z)).contains(y) else { return nil }
        return (Data(bytes: bytes, count: count), z, x, y)
    }

    static func install(_ source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: UUID().uuidString + ".mbtiles")
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: source, to: temp)
        guard let sample = read(temp), let image = UIImage(data: sample.0),
              image.size.width == 256 && image.size.height == 256 else { throw CocoaError(.fileReadCorruptFile) }
        if fm.fileExists(atPath: file.path) { _ = try fm.replaceItemAt(file, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: file) }
    }
}

private final class RasterTiles: MKTileOverlay, @unchecked Sendable {
    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            result(RasterArchive.read(RasterArchive.file, path: path)?.0, nil)
        }
    }
}

private struct RasterView: UIViewRepresentable {
    let center: CLLocationCoordinate2D?
    let route: [CLLocationCoordinate2D]
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tiles) }
            if let line = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = .systemPink
                renderer.lineWidth = 5
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        let tiles = RasterTiles(urlTemplate: nil)
        tiles.canReplaceMapContent = true
        map.addOverlay(tiles, level: .aboveLabels)
        if route.count > 1 {
            let line = MKPolyline(coordinates: route, count: route.count)
            map.addOverlay(line, level: .aboveLabels)
            map.setVisibleMapRect(line.boundingMapRect, edgePadding: .init(top: 32, left: 32, bottom: 32, right: 32), animated: false)
        } else if let center {
            map.setRegion(.init(center: center, latitudinalMeters: 2000, longitudinalMeters: 2000), animated: false)
        } else if let (_,z,x,y) = RasterArchive.read(RasterArchive.file) {
            let size = MKMapRect.world.size.width / Double(1 << z)
            map.setVisibleMapRect(.init(x: Double(x)*size, y: Double((1 << z) - 1 - y)*size, width: size, height: size), animated: false)
        }
        return map
    }
    func updateUIView(_ map: MKMapView, context: Context) {}
}

struct OfflineTiles: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var installed = FileManager.default.fileExists(atPath: RasterArchive.file.path)
    @State private var choosing = false
    @State private var removing = false
    @State private var busy = false
    @State private var message = ""
    var body: some View {
        NavigationStack {
            VStack {
                if busy { ProgressView() }
                else if installed {
                    RasterView(center: app.location.location?.coordinate, route: app.activeRoute?.coordinates ?? [])
                    if let cue = app.turnInstruction, !app.offRoute { Text(cue).font(.headline) }
                    Button("Supprimer cette carte", role: .destructive) { removing = true }
                } else {
                    ContentUnavailableView("Carte locale", systemImage: "map", description: Text("Importe un fichier MBTiles raster de confiance, en tuiles de 256 pixels. La carte reste disponible sans réseau dans les zones et aux niveaux de zoom fournis."))
                    Button("Importer depuis Fichiers") { choosing = true }.buttonStyle(.gyraPrimary)
                }
                if !message.isEmpty { Text(message).font(.caption) }
            }
            .padding()
            .navigationTitle(L("ridePlus.offline"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L("ridePlus.finish")) { dismiss() } }
            .confirmationDialog("Retirer la copie enregistrée dans Gyra ?", isPresented: $removing, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    do { try FileManager.default.removeItem(at: RasterArchive.file); installed = false; message = "" }
                    catch { message = error.localizedDescription }
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                guard url.pathExtension.lowercased() == "mbtiles" else { message = "Fichier .mbtiles attendu."; return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await Task.detached(priority: .userInitiated) { try RasterArchive.install(url) }.value
                        installed = true; message = ""
                    } catch { message = "Import impossible. Vérifie le format raster, le fichier et l’espace disponible." }
                }
            }
        }
    }
}

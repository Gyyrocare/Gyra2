import CoreLocation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lecture tolérante d’un fichier de tracé : GPX (Komoot, Strava, Garmin…), KML, TCX ou GeoJSON.
/// Si le fichier est atypique, on retrouve quand même les coordonnées qu’il contient.
enum RouteFile {
    static func parse(_ data: Data, fallbackName: String) -> (name: String, points: [CLLocationCoordinate2D])? {
        // 1. GPX propre : lecture XML habituelle.
        if let g = GPXImport.parse(data) { return (g.name ?? fallbackName, g.points) }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        let name = firstMatch(#"<name>\s*(?:<!\[CDATA\[)?([^<\]]{1,80})"#, in: text) ?? fallbackName
        // 2. GPX abîmé ou mal déclaré : attributs lat / lon (dans n’importe quel ordre).
        var pts: [CLLocationCoordinate2D] = []
        for m in matches(#"<(?:\w+:)?(?:trkpt|rtept)\b[^>]*>"#, in: text) {
            if let la = firstMatch(#"lat\s*=\s*["']([-\d.]+)"#, in: m).flatMap(Double.init),
               let lo = firstMatch(#"lon\s*=\s*["']([-\d.]+)"#, in: m).flatMap(Double.init) { pts.append(.init(latitude: la, longitude: lo)) }
        }
        // 3. TCX (Garmin) : <LatitudeDegrees> / <LongitudeDegrees>.
        if pts.count < 5 {
            let la = matches(#"<LatitudeDegrees>([-\d.]+)</LatitudeDegrees>"#, in: text, group: 1).compactMap(Double.init)
            let lo = matches(#"<LongitudeDegrees>([-\d.]+)</LongitudeDegrees>"#, in: text, group: 1).compactMap(Double.init)
            pts = zip(la, lo).map { .init(latitude: $0, longitude: $1) }
        }
        // 4. KML (Google Earth, My Maps) : <coordinates>lon,lat[,alt] …</coordinates>
        if pts.count < 5 {
            pts = matches(#"<coordinates>([^<]+)</coordinates>"#, in: text, group: 1).flatMap { block in
                block.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).compactMap { t -> CLLocationCoordinate2D? in
                    let p = t.split(separator: ",").compactMap { Double($0) }
                    return p.count >= 2 ? .init(latitude: p[1], longitude: p[0]) : nil
                }
            }
        }
        // 5. GeoJSON : LineString / MultiLineString ([lon, lat]).
        if pts.count < 5, let obj = try? JSONSerialization.jsonObject(with: data) {
            var found: [CLLocationCoordinate2D] = []
            func walk(_ v: Any) {
                if let a = v as? [Any], a.count >= 2, let lo = (a[0] as? NSNumber)?.doubleValue, let la = (a[1] as? NSNumber)?.doubleValue,
                   !(a[0] is [Any]) { found.append(.init(latitude: la, longitude: lo)); return }
                if let a = v as? [Any] { a.forEach(walk) }
                if let d = v as? [String: Any] {
                    if let g = d["geometry"] { walk(g) }
                    if let f = d["features"] { walk(f) }
                    if let c = d["coordinates"] { walk(c) }
                }
            }
            walk(obj)
            pts = found
        }
        pts = pts.filter { abs($0.latitude) <= 90 && abs($0.longitude) <= 180 && !($0.latitude == 0 && $0.longitude == 0) }
        return pts.count >= 5 ? (name.trimmingCharacters(in: .whitespacesAndNewlines), pts) : nil
    }

    private static func matches(_ pattern: String, in s: String, group: Int = 0) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range(at: group), in: s).map { String(s[$0]) }
        }
    }

    private static func firstMatch(_ pattern: String, in s: String) -> String? { matches(pattern, in: s, group: 1).first }
}

/// Sélecteur de fichiers iOS classique, en mode « copie » : iOS télécharge d’abord le fichier (iCloud Drive…)
/// puis en donne une copie à Gyra. Plus fiable que le sélecteur SwiftUI, qui pouvait rester ouvert sans rien renvoyer.
struct RouteFilePicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    var onCancel: () -> Void = {}

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [UTType(filenameExtension: "gpx"), UTType(filenameExtension: "kml"), UTType(filenameExtension: "tcx"),
                               UTType(filenameExtension: "geojson"), .xml, .json, .plainText, .data, .item].compactMap { $0 }
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        p.allowsMultipleSelection = false
        p.shouldShowFileExtensions = true
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: RouteFilePicker
        init(_ p: RouteFilePicker) { parent = p }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let u = urls.first { parent.onPick(u) } else { parent.onCancel() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.onCancel() }
    }
}

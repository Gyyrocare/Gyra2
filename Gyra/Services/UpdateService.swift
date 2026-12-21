import Foundation
import CryptoKit
import Observation
import SwiftUI
import UIKit

/// Mises à jour : les versions de test sont publiées sur Gyyrocare/Gyra2 avec un fichier
/// version.json. Gyra le lit, compare au numéro de build installé, et télécharge l’IPA directement sur l’iPhone.
/// iOS interdit à une appli de s’installer elle-même : l’IPA téléchargée s’ouvre ensuite dans SideStore,
/// AltStore ou Fichiers (pour Sideloadly).
@MainActor
@Observable
final class UpdateService: NSObject {
    struct Release: Codable, Equatable {
        var build: Int
        var version: String
        var url: URL
        var notes: String
        var date: String?
        var sha256: String
        var valid: Bool {
            build > 0 && url.absoluteString == "https://github.com/Gyyrocare/Gyra2/releases/download/gyra-\(build)/Gyra.ipa" &&
            sha256.count == 64 && sha256.allSatisfy { $0.isHexDigit }
        }
        func verifies(_ file: URL) -> Bool {
            guard valid, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256.lowercased()
        }
    }

    enum Phase: Equatable { case idle, checking, upToDate, available, downloading(Double), downloaded(URL), failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var latest: Release?
    private(set) var lastCheck: Date?

    static let feed = URL(string: "https://github.com/Gyyrocare/Gyra2/releases/latest/download/version.json")!

    var installedBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0 }
    var installedVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    var isAvailable: Bool { (latest?.build ?? 0) > installedBuild }

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var task: URLSessionDownloadTask?

    /// Vérifie s’il existe une version plus récente. Renvoie vrai si une mise à jour est disponible.
    @discardableResult
    func check() async -> Bool {
        if case .downloading = phase { return false }
        if case .checking = phase { return false }
        phase = .checking
        var req = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { phase = .failed(L("up.noFeed")); return false }
            let r = try JSONDecoder().decode(Release.self, from: data)
            guard r.valid else { phase = .failed(L("up.noFeed")); return false }
            latest = r
            lastCheck = .now
            if r.build > installedBuild {
                if let file = downloadedFile(for: r) { phase = .downloaded(file) } else { phase = .available }
                return true
            }
            phase = .upToDate
            return false
        } catch {
            phase = .failed(L("up.offline"))
            return false
        }
    }

    /// Télécharge l’IPA dans Documents (visible aussi dans l’appli Fichiers › Sur mon iPhone › Gyra).
    func download() {
        guard let r = latest else { return }
        if let file = downloadedFile(for: r) { phase = .downloaded(file); return }
        phase = .downloading(0)
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session = s
        task = s.downloadTask(with: r.url)
        task?.resume()
    }

    func cancel() {
        task?.cancel(); task = nil
        phase = isAvailable ? .available : .idle
    }

    private static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private func fileURL(for r: Release) -> URL { Self.folder.appendingPathComponent("Gyra-build-\(r.build).ipa") }

    private func downloadedFile(for r: Release) -> URL? {
        let f = fileURL(for: r)
        return r.verifies(f) ? f : nil
    }

    fileprivate func finished(at temp: URL) {
        guard let r = latest else { return }
        let dest = fileURL(for: r)
        guard r.verifies(temp) else {
            phase = .failed("Fichier incomplet ou modifié. Télécharge à nouveau la version.")
            return
        }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: dest)
            }
            phase = .downloaded(dest)
        } catch {
            phase = .failed(L("up.saveFail"))
        }
    }

    /// Installation directe sur l’iPhone par SideStore ou AltStore (s’ils sont installés).
    func openInstaller(_ scheme: String) {
        guard let r = latest,
              let enc = r.url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "\(scheme)://install?url=\(enc)") else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok { Task { @MainActor in self?.phase = .failed(L("up.noInstaller", ["a": scheme == "sidestore" ? "SideStore" : "AltStore"])) } }
        }
    }
}

extension UpdateService: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Le fichier temporaire est effacé au retour de cette méthode : on le déplace tout de suite.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
        try? FileManager.default.moveItem(at: location, to: keep)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        MainActor.assumeIsolated {
            defer { try? FileManager.default.removeItem(at: keep) }
            guard task === downloadTask else { return }
            if status == 200 { finished(at: keep) } else { phase = .failed(L("up.dlFail")) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { if task === downloadTask { phase = .downloading(p) } }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        MainActor.assumeIsolated { if self.task === task { phase = .failed(L("up.dlFail")) } }
    }
}

// MARK: - Écran

struct UpdateView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let up = app.updates
        ScreenScroll {
            LargeTitle(title: L("up.title"), subtitle: L("up.installed", ["v": up.installedVersion, "b": up.installedBuild]))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    IconTile(icon: up.isAvailable ? "arrow.down.app.fill" : "checkmark.seal.fill", tone: up.isAvailable ? .cyan : .ok)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(headline(up)).font(.headline)
                        if let c = up.lastCheck { Text(L("up.checked", ["h": clockString(c)])).font(.caption).foregroundStyle(Theme.fg3) }
                    }
                    Spacer()
                }

                switch up.phase {
                case .checking:
                    ProgressView().frame(maxWidth: .infinity)
                case .available:
                    Button { up.download() } label: { Label(L("up.download"), systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(.gyraPrimary)
                case .downloading(let p):
                    VStack(alignment: .leading, spacing: 6) {
                        Meter(value: p, color: Theme.cyan)
                        HStack {
                            Text(L("up.downloading", ["p": nf(p * 100)])).font(.caption).foregroundStyle(Theme.fg2)
                            Spacer()
                            Button(L("cancel")) { up.cancel() }.font(.caption.bold())
                        }
                    }
                case .downloaded(let file):
                    // L’IPA est sur l’iPhone : partage vers l’installeur ou Fichiers.
                    ShareLink(item: file) { Label(L("up.open"), systemImage: "square.and.arrow.up") }
                        .buttonStyle(.gyraPrimary)
                    HStack {
                        Button("SideStore") { up.openInstaller("sidestore") }.buttonStyle(.gyraSecondary)
                        Button("AltStore") { up.openInstaller("altstore") }.buttonStyle(.gyraSecondary)
                    }
                    Text(L("up.howTo")).font(.caption).foregroundStyle(Theme.fg2)
                case .failed(let msg):
                    Text(msg).font(.subheadline).foregroundStyle(Theme.warn)
                    Button(L("up.retry")) { Task { await up.check() } }.buttonStyle(.gyraSecondary)
                case .idle, .upToDate:
                    Button(L("up.check")) { Task { await up.check() } }.buttonStyle(.gyraSecondary)
                }
            }
            .padding(16).pane()

            if let r = up.latest, up.isAvailable, !r.notes.isEmpty {
                SectionHeader(title: L("up.notes", ["b": r.build]))
                Text(r.notes).font(.subheadline).foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16).pane()
            }
        }
        .task { if up.phase == .idle || up.lastCheck.map({ Date().timeIntervalSince($0) > 60 }) ?? true { await up.check() } }
    }

    private func headline(_ up: UpdateService) -> String {
        if up.isAvailable, let r = up.latest { return L("up.available", ["b": r.build]) }
        if up.phase == .upToDate { return L("up.upToDate") }
        return L("up.title")
    }
}

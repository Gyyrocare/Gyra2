import ActivityKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
import Security
import SwiftUI
import UserNotifications
import WidgetKit

// MARK: - Live Activity et Dynamic Island

@MainActor
final class LiveActivityService {
    private var activity: Activity<GyraActivityAttributes>?
    private var lastUpdate = Date.distantPast

    func start(wheelName: String, state: GyraActivityAttributes.ContentState) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: GyraActivityAttributes(wheelName: wheelName),
                                         content: .init(state: state, staleDate: nil))
    }

    func update(_ state: GyraActivityAttributes.ContentState) {
        guard let activity, Date().timeIntervalSince(lastUpdate) > 1 else { return }
        lastUpdate = .now
        Task { await activity.update(.init(state: state, staleDate: Date().addingTimeInterval(60))) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .after(.now + 300)) }
    }
}

// MARK: - Widgets

@MainActor
final class WidgetPublisher {
    private var last = Date.distantPast
    func publish(_ snap: WidgetSnapshot, force: Bool = false) {
        SharedStore.save(snap)
        guard force || Date().timeIntervalSince(last) > 900 else { return }
        last = .now
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// MARK: - Notifications locales (appli en arrière-plan, montre jumelée)

enum Notifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .timeSensitive]) { _, _ in }
    }
    static func post(_ title: String, _ body: String, critical: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.interruptionLevel = critical ? .timeSensitive : .active
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    static func schedule(_ title: String, _ body: String, at date: Date, id: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c,
                                                                     trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
    }
}

// MARK: - Code atelier (haché dans le trousseau)

enum WorkshopLock {
    private static let account = "be.gyrocare.gyra.workshop"
    /// Code de démonstration au premier lancement : à changer depuis le menu atelier.
    static let demoCode = "1987"

    private static func hash(_ code: String) -> Data { Data(SHA256.hash(data: Data(("gyra:" + code).utf8))) }

    static func verify(_ code: String) -> Bool {
        let stored = read() ?? hash(demoCode)
        return stored == hash(code)
    }

    static func change(to code: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = hash(code)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func read() -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
}

// MARK: - QR codes et PDF

enum Documents {
    static func qrImage(_ text: String, size: CGFloat = 240) -> UIImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return UIImage() }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: size / out.extent.width, y: size / out.extent.height))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return UIImage() }
        return UIImage(cgImage: cg)
    }

    /// Rend une vue SwiftUI au format A4 dans un fichier PDF temporaire (pour le partage).
    @MainActor
    static func pdf<V: View>(_ view: V, name: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).pdf")
        let renderer = ImageRenderer(content: view.frame(width: 595, height: 842))
        var ok = false
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            ok = true
        }
        return ok ? url : nil
    }

    /// Image (carte postale, story) rendue à partir d’une vue.
    @MainActor
    static func image<V: View>(_ view: V, scale: CGFloat = 3) -> UIImage? {
        let r = ImageRenderer(content: view)
        r.scale = scale
        return r.uiImage
    }
}

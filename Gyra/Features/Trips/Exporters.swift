import AVFoundation
import CoreLocation
import SwiftUI
import UIKit

/// Exports d’un trajet : GPX (Strava, Komoot…), CSV (toutes les mesures).
enum Exporters {
    static func gpx(_ trip: Trip) -> URL? {
        let iso = ISO8601DateFormatter()
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Gyra" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(escape(trip.name))</name><trkseg>

        """
        var gap = false, started = false
        var previous: Double?
        for p in SharedRoutePrivacy.filtered(trip.samples, home: SettingsStore.load().home) {
            guard let la = p.lat, let lo = p.lon else { gap = started; continue }
            if started && (gap || p.segmentStart == true || p.t - (previous ?? p.t) > 3) { s += "</trkseg><trkseg>"; gap = false }
            previous = p.t
            started = true
            s += "<trkpt lat=\"\(la)\" lon=\"\(lo)\"><time>\(iso.string(from: trip.start.addingTimeInterval(p.t)))</time></trkpt>\n"
        }
        s += "</trkseg></trk></gpx>\n"
        return write(s, name: "\(fileName(trip)).gpx")
    }

    static func csv(_ trip: Trip, locationFree: Bool = false) -> URL? {
        var s = "t_s,speed_kmh,pwm_pct,voltage_v,current_a,lat,lon,battery_pct,temperature_C,altitude_m,gps_kmh,power_w,margin_pct,cell_gap_mv,pack_max_C,segment_start\n"
        for p in SharedRoutePrivacy.filtered(trip.samples, home: SettingsStore.load().home) {
            let geo = !locationFree && p.lat != nil && p.lon != nil
            var fields: [Double?] = [p.t, p.speed, p.measuredPWM == true ? p.pwm : nil, p.voltage > 0 ? p.voltage : nil,
                                      p.currentKnown == true ? p.current : nil]
            fields += [geo ? p.lat : nil, geo ? p.lon : nil, p.battery, p.temperature, geo ? p.altitude : nil]
            fields += [geo ? p.gpsSpeed : nil, p.measuredPower, p.measuredPWM == true ? 100 - p.pwm : nil,
                       p.cellGap, p.packTemperature, p.segmentStart == true ? 1.0 : 0.0]
            s += fields.map { value in value.map { String($0) } ?? "" }.joined(separator: ",") + "\n"
        }
        let name = locationFree ? "Gyra_telemetry_\(UUID().uuidString)" : fileName(trip)
        return write(s, name: name + ".csv")
    }

    static func charges(_ rows: [ChargeEntry]) -> URL? {
        var text = "start_utc,end_utc,start_pct,end_pct,energy_wh,peak_w,eur_kwh,cost_eur\n"
        let iso = ISO8601DateFormatter()
        for row in rows {
            let numbers = [row.initial, row.final, row.energy, row.peak, row.price, row.cost].map { String($0) }
            text += ([iso.string(from: row.start), iso.string(from: row.end)] + numbers).joined(separator: ",") + "\n"
        }
        return write(text, name: "Gyra_charges_\(UUID().uuidString).csv")
    }

    private static func fileName(_ trip: Trip) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm"
        return "Gyra_masked_\(f.string(from: trip.start))_\(UUID().uuidString)"
    }

    private static func write(_ s: String, name: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try Data(s.utf8).write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { return nil }
        return url
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Vidéo de télémétrie à incruster : compteur sur fond transparent (HEVC avec alpha), 10 images/s.
/// À poser au-dessus de la vidéo GoPro dans iMovie, CapCut ou Final Cut.
enum TelemetryVideo {
    @MainActor
    static func export(trip: Trip) async -> URL? {
        let samples = trip.samples
        guard let last = samples.last, last.t.isFinite, last.t >= 0, last.t <= 86400 else { return nil }
        let safe = SharedRoutePrivacy.filtered(samples, home: SettingsStore.load().home)
        let drawing = TraceDrawing(safe.indices.map { index in
            let gap = index > 0 && safe[index].t - safe[index - 1].t > 3
            return gap || safe[index].segmentStart == true ? nil : safe[index].fix?.coordinate
        })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Gyra_telemetrie_\(UUID().uuidString).mov")
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: url) } }
        let size = CGSize(width: 640, height: 640)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
            AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 10
        let frames = Int(ceil(last.t * Double(fps)))
        var i = 0
        for f in 0...frames {
            if Task.isCancelled { writer.cancelWriting(); return nil }
            let time = Double(f) / Double(fps)
            while i + 1 < samples.count && samples[i+1].t <= time { i += 1 }
            let j = min(samples.count - 1, i + 1)
            let a = samples[i], b = samples[j]
            let dt = b.t - a.t
            let k = b.segmentStart != true && dt > 0 && dt <= 3 ? min(1, max(0, (time - a.t) / dt)) : 0
            let speed = a.speed + (b.speed - a.speed) * k
            let pwm = a.pwm + (b.pwm - a.pwm) * k
            let live = time >= a.t && (dt <= 3 || time - a.t < 1)
            let view = ZStack(alignment: .bottomTrailing) {
                if live {
                    SpeedGauge(speed: speed, gpsSpeed: nil, limit: 0, margin: 100 - pwm, isRiding: true, marginAvailable: a.measuredPWM == true && b.measuredPWM == true)
                        .frame(width: 320, height: 320).scaleEffect(1.45).frame(width: 640, height: 640)
                } else {
                    Text("Données indisponibles").foregroundStyle(.white).frame(width: 640, height: 640)
                }
                if !drawing.path.isEmpty { drawing.image(at: live ? i : nil).padding(10) }
            }.frame(width: size.width, height: size.height)
            let r = ImageRenderer(content: view)
            r.scale = 1
            r.isOpaque = false
            guard let cg = r.cgImage, let buf = pixelBuffer(from: cg, size: size, pool: adaptor.pixelBufferPool) else { writer.cancelWriting(); return nil }
            let deadline = Date().addingTimeInterval(15)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline, !Task.isCancelled else { writer.cancelWriting(); return nil }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            guard adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps)) else { writer.cancelWriting(); return nil }
            if f % 50 == 0 { await Task.yield() }
        }
        input.markAsFinished()
        await writer.finishWriting()
        completed = writer.status == .completed
        return completed ? url : nil
    }

    private static func pixelBuffer(from image: CGImage, size: CGSize, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.clear(CGRect(origin: .zero, size: size))
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return pb
    }
}

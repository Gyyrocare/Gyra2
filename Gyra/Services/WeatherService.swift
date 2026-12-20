import CoreLocation
import Foundation

/// Météo pour les trajets (Open-Meteo, sans clé) : tenue du jour, créneau sec, pluie imminente.
struct WeatherReport: Equatable {
    var temperature: Double
    var feelsLike: Double
    var windKmh: Double
    var windDirection: String
    var hourlyRain: [(hour: Int, probability: Int)]
    var rainInMinutes: Int?
    var updated: Date

    static func == (a: WeatherReport, b: WeatherReport) -> Bool { a.updated == b.updated }

    var outfit: [String] {
        var o: [String] = []
        if feelsLike < 12 || windKmh > 20 { o.append("wx.o1") }
        if feelsLike < 8 { o.append("wx.o2") }
        if feelsLike < 4 { o.append("wx.o3") }
        if o.isEmpty { o.append("wx.oLight") }
        o.append("wx.o4")
        return o
    }

    /// Meilleur créneau sec (au moins 2 h sous 20 % de pluie).
    var dryWindow: (Int, Int)? {
        var best: (Int, Int)?
        var start: Int?
        for (h, p) in hourlyRain {
            if p < 20 { if start == nil { start = h } } else { start = nil }
            if let s = start, h - s >= 2, best.map({ h - s > $0.1 - $0.0 }) ?? true { best = (s, h + 1) }
        }
        return best
    }
}

@MainActor
final class WeatherService {
    private(set) var report: WeatherReport?
    private var lastFetch: Date = .distantPast

    func refresh(at loc: CLLocation?) async {
        guard Date().timeIntervalSince(lastFetch) > 600 else { return }
        let c = loc?.coordinate ?? LocationService.lastKnown ?? CLLocationCoordinate2D(latitude: 50.846, longitude: 4.352)   // Bruxelles en dernier recours
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            .init(name: "latitude", value: String(format: "%.3f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.3f", c.longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,wind_speed_10m,wind_direction_10m"),
            .init(name: "hourly", value: "precipitation_probability"),
            .init(name: "minutely_15", value: "precipitation"),
            .init(name: "forecast_days", value: "1"),
            .init(name: "timezone", value: "auto"),
        ]
        struct Resp: Decodable {
            struct Cur: Decodable { let temperature_2m: Double; let apparent_temperature: Double; let wind_speed_10m: Double; let wind_direction_10m: Double }
            struct Hourly: Decodable { let time: [String]; let precipitation_probability: [Int?] }
            struct M15: Decodable { let time: [String]; let precipitation: [Double?] }
            let current: Cur
            let hourly: Hourly
            let minutely_15: M15?
        }
        guard let url = comps.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(Resp.self, from: data) else { return }
        lastFetch = .now
        let hours = zip(r.hourly.time, r.hourly.precipitation_probability).compactMap { t, p -> (Int, Int)? in
            guard let h = Int(t.suffix(5).prefix(2)) else { return nil }
            return (h, p ?? 0)
        }.filter { $0.0 >= 6 && $0.0 <= 22 }
        var rainIn: Int?
        if let m = r.minutely_15 {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            for (t, p) in zip(m.time, m.precipitation) {
                guard let d = f.date(from: t), let p, p > 0.1 else { continue }
                let mins = Int(d.timeIntervalSinceNow / 60)
                if mins >= 0, mins <= 60 { rainIn = mins; break }
            }
        }
        let dirs = ["N", "NE", "E", "SE", "S", "SO", "O", "NO"]
        report = WeatherReport(temperature: r.current.temperature_2m, feelsLike: r.current.apparent_temperature,
                               windKmh: r.current.wind_speed_10m,
                               windDirection: dirs[Int((r.current.wind_direction_10m + 22.5) / 45) % 8],
                               hourlyRain: hours.map { (hour: $0.0, probability: $0.1) }, rainInMinutes: rainIn, updated: .now)
    }
}

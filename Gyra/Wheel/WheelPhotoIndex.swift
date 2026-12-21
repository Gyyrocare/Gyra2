import Foundation

struct WheelPhotoIndex {
    struct Entry: Identifiable {
        let id: String
        let url: URL
        var model: String { String(id.drop(while: { $0 != ":" }).dropFirst()) }
    }
    private struct File: Decodable {
        let images: [String: String]
        let families: [String: String]
    }
    static let shared = WheelPhotoIndex(data: Bundle.main.url(forResource: "WheelPhotos", withExtension: "json").flatMap { try? Data(contentsOf: $0) })
    private(set) var entries = [String: Entry]()
    private var lookup = [String: String]()
    private static func key(_ name: String) -> String {
        name.uppercased().components(separatedBy: CharacterSet(charactersIn: " -_()")).joined()
    }
    init(data: Data?) {
        guard let data, let catalog = try? JSONDecoder().decode(File.self, from: data) else { return }
        for (id, value) in catalog.images {
            guard let url = URL(string: value), url.scheme == "https", url.host != nil else { continue }
            entries[id] = Entry(id: id, url: url)
            lookup[Self.key(id)] = id
        }
        for (id, target) in catalog.families where entries[target] != nil {
            lookup[Self.key(id)] = target
        }
    }
    func match(_ brand: WheelBrand, _ raw: String) -> Entry? {
        let name = BatteryProfile.find(brand, raw)?.model ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var model = Self.key(name)
        let prefixes: [String]
        switch brand {
        case .gotway: prefixes = ["EXTREMEBULL","GOTWAY","BEGODE","GW"]
        case .inmotion: prefixes = ["INMOTION"]
        case .leaperkim: prefixes = ["VETERAN","LEAPERKIM","LK"]
        case .kingsong: prefixes = ["KINGSONG","KS"]
        case .nosfet: prefixes = ["NOSFET","NF"]
        case .ninebot: prefixes = ["NINEBOT"]
        case .vesc: return nil
        }
        if let prefix = prefixes.first(where: { model.hasPrefix($0) }) { model.removeFirst(prefix.count) }
        guard let id = lookup[brand.rawValue.uppercased() + ":" + model] else { return nil }
        return entries[id]
    }
    func photo(for wheel: KnownWheel) -> Entry? {
        if let choice = wheel.photoKey, let entry = entries[choice] { return entry }
        if let pack = wheel.detectedPack { return match(wheel.brand, pack.model) }
        return match(wheel.brand, wheel.name) ?? match(wheel.brand, wheel.model)
    }
}

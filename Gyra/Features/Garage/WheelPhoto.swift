import SwiftUI
import PhotosUI
import ImageIO

private actor WheelImages {
    static let shared = WheelImages()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 20
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    private func local(_ id: UUID) -> URL {
        URL.applicationSupportDirectory.appending(path: "wheel-\(id.uuidString).jpg")
    }
    private func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
    func save(_ data: Data, id: UUID) throws {
        guard let jpeg = thumbnail(data)?.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try jpeg.write(to: local(id), options: .atomic)
    }
    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: local(id)) }
    func image(_ entry: WheelPhotoIndex.Entry?, personal: UUID?) async -> UIImage? {
        if let personal {
            guard let data = try? Data(contentsOf: local(personal)) else { return nil }
            return thumbnail(data)
        }
        guard let entry else { return nil }
        let file = URL.cachesDirectory.appending(path: "wheel-v1-" + entry.id.replacingOccurrences(of: "/", with: "_"))
        if let data = try? Data(contentsOf: file), let image = thumbnail(data) { return image }
        guard !Task.isCancelled,
              let (data, response) = try? await session.data(from: entry.url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", data.count <= 3_000_000,
              let image = thumbnail(data) else { return nil }
        try? data.write(to: file, options: .atomic)
        return image
    }
}

struct WheelPhoto: View {
    let wheel: KnownWheel
    @AppStorage("gyra.webWheelPhotos") private var webPhotos = true
    @Environment(\.scenePhase) private var phase
    @State private var loaded: UIImage?
    @State private var loadedKey = ""
    var body: some View {
        let personal = wheel.photoKey?.hasPrefix("local:") == true
        let entry = personal || !webPhotos ? nil : WheelPhotoIndex.shared.photo(for: wheel)
        let key = personal ? wheel.id.uuidString + (wheel.photoKey ?? "") : entry?.id ?? ""
        ZStack {
            if let loaded, loadedKey == key {
                RoundedRectangle(cornerRadius: 13).fill(.white)
                Image(uiImage: loaded).resizable().scaledToFit().padding(2)
            } else {
                WheelArt(accent: Theme.cyan).aspectRatio(118.0 / 150, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .accessibilityHidden(true)
        .task(id: key + (phase == .active ? ":active" : ":idle")) {
            guard phase == .active, !key.isEmpty, loadedKey != key else { return }
            let image = await WheelImages.shared.image(entry, personal: personal ? wheel.id : nil)
            guard !Task.isCancelled, let image else { return }
            loaded = image
            loadedKey = key
        }
    }
}

struct WheelPhotoPicker: View {
    let id: UUID
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gyra.webWheelPhotos") private var webPhotos = true
    @State private var query = ""
    @State private var item: PhotosPickerItem?
    @State private var failed = false
    @State private var saving = false
    private func select(_ key: String?) {
        guard let i = app.settings.knownWheels.firstIndex(where: { $0.id == id }) else { return }
        app.settings.knownWheels[i].photoKey = key
        if key?.hasPrefix("local:") != true { Task { await WheelImages.shared.remove(id) } }
        dismiss()
    }
    var body: some View {
        NavigationStack {
            List {
                if let wheel = app.settings.knownWheels.first(where: { $0.id == id }) {
                    Section {
                        WheelPhoto(wheel: wheel).frame(width: 188, height: 188).frame(maxWidth: .infinity)
                        if wheel.photoKey?.hasPrefix("local:") != true, let entry = WheelPhotoIndex.shared.photo(for: wheel) {
                            Link(entry.model + " · " + (entry.url.host ?? ""), destination: entry.url)
                        }
                        Toggle("Photos Web", isOn: $webPhotos)
                        Button { select(nil) } label: { Label(L("photo.auto"), systemImage: "wand.and.stars") }
                        PhotosPicker(selection: $item, matching: .images) {
                            Label(L("photo.choose"), systemImage: "photo")
                        }
                        if failed { Text(L("photo.error")).foregroundStyle(Theme.warn) }
                    } footer: { Text(L("photo.note")) }
                    Section(wheel.brand.displayName) {
                        let models = WheelPhotoIndex.shared.entries.values.filter {
                            $0.id.hasPrefix(wheel.brand.rawValue + ":") && (query.isEmpty || $0.model.localizedStandardContains(query))
                        }.sorted { $0.model.localizedStandardCompare($1.model) == .orderedAscending }
                        ForEach(models) { entry in
                            Button { select(entry.id) } label: {
                                HStack {
                                    Text(entry.model)
                                    Spacer()
                                    if wheel.photoKey == entry.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .searchable(text: $query)
            .navigationTitle(L("photo.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("cancel")) { dismiss() }.disabled(saving) } }
            .onChange(of: item) { _, selected in
                guard let selected else { return }
                saving = true
                Task {
                    defer { saving = false; item = nil }
                    do {
                        guard let data = try await selected.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                        try await WheelImages.shared.save(data, id: id)
                        select("local:" + UUID().uuidString)
                    } catch { failed = true }
                }
            }
        }
    }
}

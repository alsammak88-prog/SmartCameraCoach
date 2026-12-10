import UIKit
import Photos
import PhotosUI
import SwiftUI

@MainActor
final class EditorStore: ObservableObject {
    @Published var items: [PhotoItem] = []
    @Published var selectedID: UUID?
    @Published var settings = BlurSettings() {
        didSet {
            guard settings != oldValue else { return }
            saveSettings()
            scheduleRender()
        }
    }
    @Published var rendered: UIImage?
    @Published var status: String?
    @Published var working = false
    @Published var drawMode = false
    @Published var showFrames = true

    let renderer = BlurRenderer()
    private var renderTask: Task<Void, Never>?
    private let settingsKey = "blurSettings.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let s = try? JSONDecoder().decode(BlurSettings.self, from: data) {
            settings = s
        }
    }

    var selectedIndex: Int? { items.firstIndex { $0.id == selectedID } }
    var selected: PhotoItem? { selectedIndex.map { items[$0] } }

    // MARK: - Loading

    func add(_ picks: [PhotosPickerItem]) async {
        working = true
        defer { working = false }
        let r = renderer
        for (i, pick) in picks.enumerated() {
            status = picks.count > 1 ? "Finding faces \(i + 1) of \(picks.count)…" : "Finding faces…"
            guard let data = try? await pick.loadTransferable(type: Data.self) else { continue }
            let item = await Task.detached(priority: .userInitiated) {
                PhotoLoader.load(data: data, renderer: r)
            }.value
            guard let item else { continue }
            items.append(item)
            if selectedID == nil { select(item.id) }
        }
        describeSelection()
    }

    func select(_ id: UUID) {
        selectedID = id
        rendered = nil
        describeSelection()
        scheduleRender()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        if selectedID == id {
            selectedID = nil
            rendered = nil
            if let first = items.first { select(first.id) }
        }
    }

    func removeAll() {
        items = []
        selectedID = nil
        rendered = nil
        status = nil
    }

    // MARK: - Editing

    func toggle(at point: CGPoint) {
        guard let i = selectedIndex else { return }
        let pad = settings.effectivePadding
        guard let j = items[i].faces.lastIndex(where: { $0.padded(pad).contains(point) }) else { return }
        items[i].faces[j].enabled.toggle()
        scheduleRender()
    }

    func addManual(_ covered: CGRect) {
        guard let i = selectedIndex, covered.width > 0.01, covered.height > 0.01 else { return }
        items[i].faces.append(FaceRegion.fromCovered(covered, padding: settings.effectivePadding))
        scheduleRender()
    }

    func enableAll() {
        guard let i = selectedIndex else { return }
        for j in items[i].faces.indices { items[i].faces[j].enabled = true }
        scheduleRender()
    }

    func clearManual() {
        guard let i = selectedIndex else { return }
        items[i].faces.removeAll { $0.manual }
        scheduleRender()
    }

    private func describeSelection() {
        guard let item = selected else { status = nil; return }
        let n = item.faces.filter { !$0.manual }.count
        let saveAs = item.sourceLabel == item.format.label ? item.format.label : "\(item.sourceLabel) → saves as \(item.format.label)"
        defer { status = (status ?? "") + "  ·  " + saveAs }
        switch n {
        case 0: status = "No faces found. Use Add Area to cover one by hand."
        case 1: status = "Found 1 face. Tap a frame to turn it off or on."
        default: status = "Found \(n) faces. Tap a frame to turn it off or on."
        }
    }

    // MARK: - Rendering

    func scheduleRender() {
        renderTask?.cancel()
        guard let item = selected else { rendered = nil; return }
        let s = settings
        let r = renderer
        renderTask = Task {
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return }
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let out = r.apply(item.preview, faces: item.faces, settings: s)
                return r.cgImage(out).map { UIImage(cgImage: $0) }
            }.value
            if !Task.isCancelled, let image { rendered = image }
        }
    }

    // MARK: - Saving

    func saveCurrent() async {
        guard let item = selected else { return }
        await save([item])
    }

    func saveAll() async {
        await save(items)
    }

    private func save(_ list: [PhotoItem]) async {
        let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard auth == .authorized || auth == .limited else {
            status = "Allow Photos access for Face Blur in Settings to save."
            return
        }
        working = true
        defer { working = false }
        let s = settings
        let r = renderer
        var saved = 0
        for (i, item) in list.enumerated() {
            status = list.count > 1 ? "Saving \(i + 1) of \(list.count)…" : "Saving…"
            let data = await Task.detached(priority: .userInitiated) {
                r.encode(r.apply(item.full, faces: item.faces, settings: s), item: item)
            }.value
            guard let data else { continue }
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "FaceBlur_\(Int(Date().timeIntervalSince1970))_\(i + 1).\(item.format.ext)"
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
                }
                saved += 1
            } catch {
                continue
            }
        }
        if saved == list.count {
            status = saved == 1 ? "Saved to Photos." : "Saved \(saved) photos to Photos."
        } else {
            status = "Saved \(saved) of \(list.count). Try again for the rest."
        }
    }

    func shareFile() async -> URL? {
        guard let item = selected else { return nil }
        working = true
        defer { working = false }
        let s = settings
        let r = renderer
        let data = await Task.detached(priority: .userInitiated) {
            r.encode(r.apply(item.full, faces: item.faces, settings: s), item: item)
        }.value
        guard let data else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FaceBlur-\(Int(Date().timeIntervalSince1970)).\(item.format.ext)")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}

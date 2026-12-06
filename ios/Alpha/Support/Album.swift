import Foundation
import UIKit

/// One photo in Alpha's album: the untouched original plus how it was edited, so it can be re-edited any time.
struct AlbumItem: Codable, Identifiable, Equatable {
    var id: String
    var date: Date
    var filterId: String
    var amount: Double
    var crop: NRect
    var why: String
    var retouch: Bool
    var source: String          // "camera" or "library"
    /// AI light strength used (nil = not used) and whether the night lift was used. Optional so older albums still load.
    var aiLight: Double? = nil
    var nightLift: Bool? = nil
}

/// Stores originals and thumbnails in the app's Documents/Album folder. Keeps the most recent 50.
final class AlbumStore {
    static let shared = AlbumStore()
    static let limit = 50

    private let dir: URL
    private(set) var items: [AlbumItem] = []

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Album", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let list = try? JSONDecoder().decode([AlbumItem].self, from: data) {
            items = list
        }
    }

    private var indexURL: URL { dir.appendingPathComponent("index.json") }
    private func originalURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).img") }
    private func thumbURL(_ id: String) -> URL { dir.appendingPathComponent("\(id)_t.jpg") }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: indexURL, options: .atomic) }
    }

    @discardableResult
    func add(original: Data, thumb: UIImage?, filterId: String, amount: Double, crop: NRect = .full,
             why: String = "", retouch: Bool = false, source: String, aiLight: Double? = nil, nightLift: Bool = false) -> AlbumItem {
        let item = AlbumItem(id: UUID().uuidString, date: Date(), filterId: filterId, amount: amount, crop: crop,
                             why: why, retouch: retouch, source: source, aiLight: aiLight, nightLift: nightLift)
        try? original.write(to: originalURL(item.id), options: .atomic)
        if let t = thumb, let j = t.jpegData(compressionQuality: 0.8) { try? j.write(to: thumbURL(item.id), options: .atomic) }
        items.insert(item, at: 0)
        while items.count > Self.limit { remove(items.removeLast().id) }
        save()
        return item
    }

    func update(_ item: AlbumItem, thumb: UIImage? = nil) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item
        if let t = thumb, let j = t.jpegData(compressionQuality: 0.8) { try? j.write(to: thumbURL(item.id), options: .atomic) }
        save()
    }

    func delete(_ id: String) {
        items.removeAll { $0.id == id }
        remove(id)
        save()
    }

    func clear() {
        for i in items { remove(i.id) }
        items = []
        save()
    }

    private func remove(_ id: String) {
        try? FileManager.default.removeItem(at: originalURL(id))
        try? FileManager.default.removeItem(at: thumbURL(id))
    }

    func original(_ item: AlbumItem) -> Data? { try? Data(contentsOf: originalURL(item.id)) }
    func thumb(_ item: AlbumItem) -> UIImage? { UIImage(contentsOfFile: thumbURL(item.id).path) }

    var sizeLabel: String {
        let total = items.reduce(0) { sum, i in
            sum + ((try? FileManager.default.attributesOfItem(atPath: originalURL(i.id).path)[.size] as? Int) ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
    }
}

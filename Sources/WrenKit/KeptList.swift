import Foundation
import WrenEngine

/// A list of things kept on this Mac in order, such as changes and messages waiting for the connection, in the
/// engine's SQLite store (engine/src/store.rs) so a list is saved all at once or not at all. A list kept before as a
/// JSON file (`legacyFile`) is moved in the first time it's read; if the store can't be written, the list is kept in
/// that file again, so nothing waiting is lost, and moved in once the store works.
public struct KeptList<Item: Codable & Identifiable>: Sendable {
    public let name: String
    public let folder: URL
    public let legacyFile: String?

    /// `name` tells this list apart from the others in `folder`'s Waiting.sqlite.
    public init(_ name: String, in folder: URL, legacyFile: String? = nil) {
        self.name = name
        self.folder = folder
        self.legacyFile = legacyFile
    }

    private var legacy: URL? { legacyFile.map { folder.appendingPathComponent($0) } }

    private func item(_ item: Item) -> QueueItem? {
        (try? JSONEncoder().encode(item)).map { QueueItem(id: String(describing: item.id), value: $0) }
    }

    public func load() -> [Item] {
        let store = Self.store(in: folder)
        // The file is newer than the store when it's there: never moved in, or written when the store couldn't be.
        if let legacy, let data = try? Data(contentsOf: legacy) {
            let items = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
            if let store, (try? store.queueSet(queue: name, items: items.compactMap(item))) != nil { try? FileManager.default.removeItem(at: legacy) }
            return items
        }
        let decoder = JSONDecoder()
        return (store?.queueAll(queue: name) ?? []).compactMap { try? decoder.decode(Item.self, from: $0.value) }
    }

    public func save(_ items: [Item]) {
        if let store = Self.store(in: folder), (try? store.queueSet(queue: name, items: items.compactMap(item))) != nil { return }
        guard let legacy else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: legacy, options: .atomic)
    }

    /// One store for each folder, opened once.
    private static func store(in folder: URL) -> Store? {
        Stores.shared.store(at: folder.appendingPathComponent("Waiting.sqlite").path)
    }
}

private final class Stores: @unchecked Sendable {
    static let shared = Stores()
    private let lock = NSLock()
    private var open: [String: Store] = [:]

    func store(at path: String) -> Store? {
        lock.lock()
        defer { lock.unlock() }
        if let store = open[path] { return store }
        let store = try? Store.open(path: path)
        open[path] = store
        return store
    }
}

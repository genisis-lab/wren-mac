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

    private func item(_ item: Item) throws -> QueueItem {
        QueueItem(id: String(describing: item.id), value: try JSONEncoder().encode(item))
    }

    public func load() -> [Item] { (try? read()) ?? [] }

    /// A damaged queue must not be silently replaced by an empty one.
    public func read() throws -> [Item] {
        let store = Self.store(in: folder)
        if let legacy, FileManager.default.fileExists(atPath: legacy.path) {
            let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: legacy))
            if let store, (try? store.queueSet(queue: name, items: items.map(item))) != nil {
                try? FileManager.default.removeItem(at: legacy)
            }
            return items
        }
        let decoder = JSONDecoder()
        if let store {
            return try store.queueAll(queue: name).map { try decoder.decode(Item.self, from: $0.value) }
        }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Waiting.sqlite").path) {
            throw CocoaError(.fileReadUnknown)
        }
        return []
    }

    /// A successful save must survive reopening. The JSON fallback takes precedence on load,
    /// so retire it on SQLite recovery or update it atomically if it can't be removed.
    @discardableResult
    public func save(_ items: [Item]) -> Bool {
        if let store = Self.store(in: folder), (try? store.queueSet(queue: name, items: items.map(item))) != nil {
            guard let legacy, FileManager.default.fileExists(atPath: legacy.path) else { return true }
            if (try? FileManager.default.removeItem(at: legacy)) != nil { return true }
        }
        guard let legacy else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: legacy, options: .atomic)
            return true
        } catch {
            return false
        }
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

import Foundation

protocol ImageTrashing: Sendable {
    func trash(_ url: URL) throws -> URL?
    func restore(_ trashedURL: URL, to originalURL: URL) throws
}

struct ImageTrash: ImageTrashing {
    func trash(_ url: URL) throws -> URL? {
        var destination: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
        return destination as URL?
    }

    func restore(_ trashedURL: URL, to originalURL: URL) throws {
        // moveItem refuses to overwrite an existing file, including a new image
        // created at the original path after deletion.
        try FileManager.default.moveItem(at: trashedURL, to: originalURL)
    }
}

struct TrashBatch: Sendable {
    struct Item: Sendable {
        let originalURL: URL
        let trashedURL: URL
    }

    var items: [Item]
    // A global selection can span folders and cannot supply a local navigation snapshot.
    let folderOrder: [URL]?

    static func perform(_ urls: [URL], using trash: any ImageTrashing) -> (removed: Set<URL>, items: [Item]) {
        var removed = Set<URL>()
        var items = [Item]()
        guard urls.allSatisfy({ OverviewFileManagement.isRegularFile($0) }) else { return ([], []) }
        for url in urls {
            do {
                if let destination = try trash.trash(url) {
                    items.append(Item(originalURL: url, trashedURL: destination))
                }
                removed.insert(url)
            } catch { break }
        }
        return (removed, items)
    }

    func restore(using trash: any ImageTrashing) -> (pending: [Item], restored: URL?, error: String?) {
        var pending = [Item]()
        var restored: URL?
        var message: String?
        for item in items {
            do {
                try trash.restore(item.trashedURL, to: item.originalURL)
                if restored == nil { restored = item.originalURL }
            } catch {
                pending.append(item)
                if message == nil { message = error.localizedDescription }
            }
        }
        return (pending, restored, message)
    }
}

import Foundation

/// A per-browsing-session override. Finder remains the authoritative default
/// and the original navigation snapshot is never reordered.
struct OverviewOrdering: Equatable, Sendable {
    enum Key: String, CaseIterable, Hashable { case finder, name, created, modified, added, size, rating }
    var key: Key = .finder
    var descending = false

    func selecting(_ newKey: Key) -> Self {
        switch newKey {
        case .finder: return Self()
        case .rating: return Self(key: .rating, descending: true)
        case .added where key != .added: return Self(key: .added, descending: true)
        default: return Self(key: newKey, descending: descending)
        }
    }

    func needsBackgroundSort(count: Int) -> Bool {
        key == .created || key == .modified || key == .added || key == .size || (key == .name && count > 500)
    }

    func sorted(_ urls: [URL], ratings: [URL: Int]) -> [URL] {
        guard key != .finder else { return urls }
        let resourceKey: URLResourceKey?
        switch key {
        case .created: resourceKey = .creationDateKey
        case .modified: resourceKey = .contentModificationDateKey
        case .added: resourceKey = .addedToDirectoryDateKey
        case .size: resourceKey = .fileSizeKey
        default: resourceKey = nil
        }
        // Read each filesystem attribute once, never decode the image.
        let entries = urls.enumerated().map { index, url -> (URL, Int, Double?) in
            let value: Double?
            if key == .rating { value = Double(ratings[url] ?? 0) }
            else if !Task.isCancelled, let resourceKey, let metadata = try? url.resourceValues(forKeys: [resourceKey]) {
                switch key {
                case .created: value = metadata.creationDate?.timeIntervalSinceReferenceDate
                case .modified: value = metadata.contentModificationDate?.timeIntervalSinceReferenceDate
                case .added: value = metadata.addedToDirectoryDate?.timeIntervalSinceReferenceDate
                case .size: value = metadata.fileSize.map(Double.init)
                default: value = nil
                }
            } else { value = nil }
            return (url, index, value)
        }
        return entries.sorted { a, b in
            if key == .name {
                let result = a.0.lastPathComponent.localizedStandardCompare(b.0.lastPathComponent)
                if result != .orderedSame { return descending ? result == .orderedDescending : result == .orderedAscending }
            } else {
                switch (a.2, b.2) {
                case let (x?, y?) where x != y: return descending ? x > y : x < y
                case (nil, .some(_)): return false
                case (.some(_), nil): return true
                default: break
                }
            }
            return a.1 < b.1 // stable Finder order for ties and missing metadata
        }.map { $0.0 }
    }

    static func matches(_ url: URL, search: String) -> Bool {
        search.isEmpty || url.lastPathComponent.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

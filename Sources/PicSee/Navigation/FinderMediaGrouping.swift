import Foundation
import UniformTypeIdentifiers

/// Reorder sections without changing the order already established inside each one.
enum FinderMediaGrouping {
    case size, kind, tags

    func partition(_ ordered: [URL], ascendingTags: Bool = true) -> [URL]? {
        switch self {
        case .size:
            return Self.sections(ordered, before: >) { url in
                guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                // Finder's smallest band is <100 bytes, followed by decimal decades.
                var value = bytes
                var band = 0
                while value >= 100 {
                    value /= 10
                    band += 1
                }
                return band
            }
        case .kind:
            return Self.sections(ordered, before: <) { url -> Int? in
                let type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
                if type?.conforms(to: .image) == true { return 0 }
                if type?.conforms(to: .movie) == true { return 1 }
                return 2 // Other, including formats without a registered type.
            }
        case .tags:
            return Self.sections(ordered, before: { (a: String, b: String) in
                if a.isEmpty || b.isEmpty { return !a.isEmpty }
                return ascendingTags ? Self.tagBefore(a, b) : Self.tagBefore(b, a)
            }) { url in
                let names = try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
                // A multi-tagged file occupies only its first section in navigation.
                return names.filter { !$0.isEmpty }.min(by: Self.tagBefore) ?? ""
            }
        }
    }

    private static func tagBefore(_ a: String, _ b: String) -> Bool {
        let comparison = a.localizedStandardCompare(b)
        return comparison == .orderedSame ? a < b : comparison == .orderedAscending
    }

    private static func sections<Key: Hashable>(_ urls: [URL], before: (Key, Key) -> Bool,
                                               key: (URL) throws -> Key?) -> [URL]? {
        var buckets: [Key: [URL]] = [:]
        for url in urls {
            guard let section = try? key(url) else { return nil }
            buckets[section, default: []].append(url)
        }
        return buckets.keys.sorted(by: before).flatMap { buckets[$0] ?? [] }
    }
}

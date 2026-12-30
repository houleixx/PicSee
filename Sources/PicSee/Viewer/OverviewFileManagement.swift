import Foundation

/// Preflight the entire batch before changing any file. Never replace an
/// existing destination; an I/O failure reports partial success explicitly.
enum OverviewFileManagement {
    struct Entry: Sendable, Equatable {
        let source: URL
        let destination: URL
    }
    enum Operation: Sendable, Equatable { case copy, move, rename }
    enum PlanError: Error { case invalidName, conflict, invalidSource }

    struct Result: Sendable {
        var completed: [Entry] = []
        var failure: String?
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            name != "." && name != ".." &&
            name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil
    }

    static func transfer(_ urls: [URL], to directory: URL) -> [Entry] {
        urls.map { Entry(source: $0, destination: directory.appendingPathComponent($0.lastPathComponent)) }
    }

    static func rename(_ urls: [URL], base: String) throws -> [Entry] {
        guard validName(base) else { throw PlanError.invalidName }
        return urls.enumerated().map { index, url in
            let stem = urls.count == 1 ? base : "\(base)-\(String(format: "%03d", index + 1))"
            let name = url.pathExtension.isEmpty ? stem : "\(stem).\(url.pathExtension)"
            return Entry(source: url, destination: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    static func validate(_ plan: [Entry], files: FileManager = .default) throws {
        var destinations = Set<String>()
        for entry in plan {
            guard entry.source.isFileURL, entry.destination.isFileURL,
                  (try? entry.source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw PlanError.invalidSource
            }
            guard entry.source.standardizedFileURL != entry.destination.standardizedFileURL,
                  !files.fileExists(atPath: entry.destination.path),
                  destinations.insert(entry.destination.standardizedFileURL.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted else {
                throw PlanError.conflict
            }
        }
    }

    static func execute(_ plan: [Entry], operation: Operation) -> Result {
        let files = FileManager.default
        var result = Result()
        do {
            try validate(plan, files: files)
            for entry in plan {
                switch operation {
                case .copy: try files.copyItem(at: entry.source, to: entry.destination)
                case .move, .rename: try files.moveItem(at: entry.source, to: entry.destination)
                }
                result.completed.append(entry)
            }
        } catch {
            result.failure = error.localizedDescription
        }
        return result
    }
}

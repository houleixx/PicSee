import Foundation

/// Preflight the entire batch before changing any file. Never replace an
/// existing destination; an I/O failure reports partial success explicitly.
enum OverviewFileManagement {
    struct Entry: Sendable, Equatable {
        let source: URL
        let destination: URL
    }
    enum Operation: Sendable, Equatable { case copy, move, rename }
    enum PlanError: Error, Equatable, Sendable { case invalidName, conflict, invalidSource }

    struct Result: Sendable {
        var completed: [Entry] = []
        var failure: String?
        var validationError: PlanError?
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

    static func isRegularFile(_ url: URL, files: FileManager = .default) -> Bool {
        // URL resource values may still describe the file from the preview.
        guard url.isFileURL else { return false }
        return (try? files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
    }

    static func issues(in plan: [Entry], files: FileManager = .default) -> [URL: PlanError] {
        var issues: [URL: PlanError] = [:]
        var destinations: [String: URL] = [:]
        for entry in plan {
            guard entry.destination.isFileURL, isRegularFile(entry.source, files: files) else {
                issues[entry.source] = .invalidSource
                continue
            }
            let key = entry.destination.standardizedFileURL.path.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if let previous = destinations[key] {
                issues[previous] = .conflict
                issues[entry.source] = .conflict
            } else {
                destinations[key] = entry.source
            }
            if entry.source.standardizedFileURL == entry.destination.standardizedFileURL ||
                files.fileExists(atPath: entry.destination.path) {
                issues[entry.source] = .conflict
            }
        }
        return issues
    }

    static func validate(_ plan: [Entry], files: FileManager = .default) throws {
        let problems = issues(in: plan, files: files)
        if let problem = plan.lazy.compactMap({ problems[$0.source] }).first { throw problem }
    }

    /// Keep every row in the preview, but skip unchanged files at commit time.
    static func changedEntries(_ plan: [Entry]) -> [Entry] {
        plan.filter { $0.source.standardizedFileURL != $0.destination.standardizedFileURL }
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
        } catch let error as PlanError {
            result.validationError = error
            result.failure = error.localizedDescription
        } catch {
            result.failure = error.localizedDescription
        }
        return result
    }
}

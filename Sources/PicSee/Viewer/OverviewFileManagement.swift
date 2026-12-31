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

    static func issues(in plan: [Entry], operation: Operation = .rename, files: FileManager = .default) -> [URL: PlanError] {
        var issues: [URL: PlanError] = [:]
        var destinations: [String: URL] = [:]
        var caseSensitivity: [URL: Bool] = [:]
        func key(_ url: URL) -> String {
            let parent = url.deletingLastPathComponent()
            let sensitive = caseSensitivity[parent] ??
                ((try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                    .volumeSupportsCaseSensitiveNames) ?? false)
            caseSensitivity[parent] = sensitive
            let path = url.standardizedFileURL.path
            return sensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        let sources = Set(plan.map { key($0.source) })
        for entry in plan {
            guard entry.destination.isFileURL, isRegularFile(entry.source, files: files) else {
                issues[entry.source] = .invalidSource
                continue
            }
            let key = key(entry.destination)
            if let previous = destinations[key] {
                issues[previous] = .conflict
                issues[entry.source] = .conflict
            } else {
                destinations[key] = entry.source
            }
            if entry.source.standardizedFileURL == entry.destination.standardizedFileURL ||
                (files.fileExists(atPath: entry.destination.path) && !(operation == .rename && sources.contains(key))) {
                issues[entry.source] = .conflict
            }
        }
        return issues
    }

    static func validate(_ plan: [Entry], operation: Operation = .rename, files: FileManager = .default) throws {
        let problems = issues(in: plan, operation: operation, files: files)
        if let problem = plan.lazy.compactMap({ problems[$0.source] }).first { throw problem }
    }

    /// Keep every row in the preview, but skip unchanged files at commit time.
    static func changedEntries(_ plan: [Entry]) -> [Entry] {
        plan.filter { $0.source.standardizedFileURL != $0.destination.standardizedFileURL }
    }

    private static func renameExclusive(_ source: URL, _ destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // Reserve intermediate names only for a batch with overlapping paths. Undo
    // successful moves in reverse order if a destination appears during commit.
    private static func renameOverlapping(_ plan: [Entry]) -> Result {
        var current = plan.map(\.source)
        var journal: [(index: Int, from: URL)] = []
        func move(_ index: Int, to url: URL) throws {
            try renameExclusive(current[index], url)
            journal.append((index, current[index]))
            current[index] = url
        }
        do {
            for i in plan.indices {
                let temporary = current[i].deletingLastPathComponent()
                    .appendingPathComponent("PicSee-rename-" + UUID().uuidString)
                    .appendingPathExtension(current[i].pathExtension)
                try move(i, to: temporary)
            }
            for i in plan.indices { try move(i, to: plan[i].destination) }
            return Result(completed: plan)
        } catch {
            for (index, from) in journal.reversed() {
                do {
                    try renameExclusive(current[index], from)
                    current[index] = from
                } catch { continue }
            }
            let remaining = plan.indices.compactMap { index -> Entry? in
                guard current[index] != plan[index].source else { return nil }
                return Entry(source: plan[index].source, destination: current[index])
            }
            return Result(completed: remaining, failure: error.localizedDescription)
        }
    }

    static func execute(_ plan: [Entry], operation: Operation) -> Result {
        let files = FileManager.default
        var result = Result()
        do {
            try validate(plan, operation: operation, files: files)
            if operation == .rename, plan.contains(where: { files.fileExists(atPath: $0.destination.path) }) {
                return renameOverlapping(plan)
            }
            for entry in plan {
                switch operation {
                case .copy: try files.copyItem(at: entry.source, to: entry.destination)
                case .rename: try renameExclusive(entry.source, entry.destination)
                case .move: try files.moveItem(at: entry.source, to: entry.destination)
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

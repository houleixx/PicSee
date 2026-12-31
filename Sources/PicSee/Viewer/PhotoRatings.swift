import Darwin
import Foundation
import SQLite3

enum RatingScope: Equatable { case folder, allRated }

enum RatingFilter: Hashable {
    case all, unrated, rated, minimum(Int), exact(Int)
    case selected(Set<Int>)

    var tags: [Self] {
        switch self {
        case .all: []
        case .selected(let values): values.sorted().map { $0 == 0 ? .unrated : .exact($0) }
        default: [self]
        }
    }

    func removingTag(_ tag: Self) -> Self {
        if tag == self { return .all }
        guard case .selected = self else { return self }
        switch tag {
        case .unrated: return setting(0, selected: false)
        case .exact(let stars): return setting(stars, selected: false)
        default: return self
        }
    }

    // Zero represents unrated media. An inactive filter starts with no checks.
    func isSelected(_ stars: Int) -> Bool {
        self != .all && matches(stars)
    }

    func setting(_ stars: Int, selected: Bool) -> Self {
        var values = Set((0...5).filter(isSelected))
        if selected { values.insert(stars) } else { values.remove(stars) }
        if values.isEmpty || values.count == 6 { return .all }
        if values.count == 1, let only = values.first {
            return only == 0 ? .unrated : .exact(only)
        }
        return .selected(values)
    }

    func matches(_ stars: Int) -> Bool {
        switch self {
        case .all: true
        case .unrated: stars == 0
        case .rated: stars > 0
        case .minimum(let value): stars >= value
        case .exact(let value): stars == value
        case .selected(let values): values.contains(stars)
        }
    }
}

/// Only explicit annotation saves replace a file. Rating edits write solely to Application Support.
actor PhotoRatings {
    static let shared = PhotoRatings(directory: URL.applicationSupportDirectory.appendingPathComponent("PicSee"))
    private let directory: URL
    private var connection: Database?

    init(directory: URL) { self.directory = directory }

    private func database() throws -> Database {
        if let connection { return connection }
        let db = try Database(directory: directory)
        connection = db
        return db
    }

    // A rename preserves the volume and file ID. Birth time distinguishes recycled IDs.
    private nonisolated func identity(_ url: URL) -> String? {
        var info = stat()
        guard url.isFileURL, stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let volume = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? String(info.st_dev)
        return "\(volume):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }

    // Only PicSee's own verified replacement may carry a rating across identities.
    // Keep the write lock confined to the final rename and key change, after encoding.
    nonisolated func replacePreservingRating(at url: URL, replace: () throws -> Void) throws {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("ratings.sqlite").path),
              let old = identity(url) else { return try replace() }
        let db = try Database(directory: directory)
        try db.transaction { db in
            try replace()
            guard let new = identity(url) else { throw CocoaError(.fileNoSuchFile) }
            try db.withStatement("UPDATE ratings SET id=?, path=? WHERE id=?") { stmt in
                try bind(new, to: stmt)
                try bind(url.standardizedFileURL.path, to: stmt, index: 2)
                try bind(old, to: stmt, index: 3)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw Database.Failure() }
            }
        }
    }

    func save(_ stars: Int, for url: URL) throws {
        guard (0...5).contains(stars), let id = identity(url) else { throw CocoaError(.fileNoSuchFile) }
        let sql = stars == 0 ? "DELETE FROM ratings WHERE id=?" :
            "INSERT OR REPLACE INTO ratings(id,stars,path) VALUES(?,?,?)"
        try database().withStatement(sql) { stmt in
            try bind(id, to: stmt)
            if stars > 0 {
                sqlite3_bind_int(stmt, 2, Int32(stars))
                try bind(url.standardizedFileURL.path, to: stmt, index: 3)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw Database.Failure() }
        }
    }

    func read(_ urls: [URL]) throws -> [URL: Int] {
        let db = try database()
        var repairs: [(String, String)] = []
        let result = try db.withStatement("SELECT stars,path FROM ratings WHERE id=?") { stmt in
            var result: [URL: Int] = [:]
            for url in urls {
                guard let id = identity(url) else { continue }
                sqlite3_reset(stmt)
                try bind(id, to: stmt)
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    result[url] = Int(sqlite3_column_int(stmt, 0))
                    let path = url.standardizedFileURL.path
                    let stored = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                    if stored != path { repairs.append((id, path)) }
                case SQLITE_DONE: result[url] = 0
                default: throw Database.Failure()
                }
            }
            return result
        }
        // Repair only an existing rating; never recreate a rating cleared by
        // another process between the read and the update.
        if !repairs.isEmpty {
            try db.transaction { db in
                try db.withStatement("UPDATE ratings SET path=? WHERE id=?") { stmt in
                    for (id, path) in repairs {
                        sqlite3_reset(stmt)
                        try bind(path, to: stmt)
                        try bind(id, to: stmt, index: 2)
                        guard sqlite3_step(stmt) == SQLITE_DONE else { throw Database.Failure() }
                    }
                }
            }
        }
        return result
    }

    /// Compute the stable path order once, off the viewer's main actor.
    nonisolated func globalSnapshot() async throws -> (ratings: [URL: Int], paths: [URL]) {
        let values = try await allRated()
        let paths = values.keys.map { ($0, $0.path) }.sorted { $0.1 < $1.1 }.map { $0.0 }
        return (values, paths)
    }

    /// Enumerate only known rated paths. Missing paths, replaced files and old
    /// rows without a path remain in the database for future browsing repairs.
    nonisolated func allRated() async throws -> [URL: Int] {
        // Release the statement and actor before touching potentially sleeping volumes.
        let rows = try await storedRows()
        var result: [URL: Int] = [:]
        for (id, stars, path) in rows {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard FolderImageNavigator.isBrowsableMedia(url), identity(url) == id else { continue }
            result[url] = stars
        }
        return result
    }

    private func storedRows() throws -> [(String, Int, String)] {
        try database().withStatement("SELECT id,stars,path FROM ratings WHERE path IS NOT NULL") { stmt in
            var result: [(String, Int, String)] = []
            while !Task.isCancelled {
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    guard let id = sqlite3_column_text(stmt, 0),
                          let path = sqlite3_column_text(stmt, 2) else { continue }
                    result.append((String(cString: id), Int(sqlite3_column_int(stmt, 1)), String(cString: path)))
                case SQLITE_DONE: return result
                default: throw Database.Failure()
                }
            }
            throw CancellationError()
        }
    }

    private nonisolated func bind(_ value: String, to stmt: OpaquePointer, index: Int32 = 1) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, index, value, -1, transient) == SQLITE_OK else { throw Database.Failure() }
    }

    private final class Database {
        struct Failure: Error {}
        private let db: OpaquePointer

        init(directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var handle: OpaquePointer?
            let file = directory.appendingPathComponent("ratings.sqlite")
            guard sqlite3_open(file.path, &handle) == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                throw Failure()
            }
            db = handle
            sqlite3_busy_timeout(db, 1000)
            let schema = """
            CREATE TABLE IF NOT EXISTS ratings (
                id TEXT PRIMARY KEY, stars INTEGER NOT NULL CHECK(stars BETWEEN 1 AND 5), path TEXT
            )
            """
            // Serialize the schema check across PicSee processes. Legacy rows
            // keep NULL paths until they are rated or encountered again.
            try transaction { _ in
                guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw Failure() }
                let hasPath = try withStatement("PRAGMA table_info(ratings)") { stmt in
                    while true {
                        switch sqlite3_step(stmt) {
                        case SQLITE_ROW:
                            if let column = sqlite3_column_text(stmt, 1), String(cString: column) == "path" { return true }
                        case SQLITE_DONE: return false
                        default: throw Failure()
                        }
                    }
                }
                if !hasPath {
                    guard sqlite3_exec(db, "ALTER TABLE ratings ADD COLUMN path TEXT", nil, nil, nil) == SQLITE_OK else { throw Failure() }
                }
            }
        }

        func transaction(_ body: (Database) throws -> Void) throws {
            guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw Failure() }
            do {
                try body(self)
                guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Failure() }
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }

        deinit { sqlite3_close(db) }

        func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure() }
            defer { sqlite3_finalize(stmt) }
            return try body(stmt)
        }
    }
}

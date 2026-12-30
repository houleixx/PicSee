import Darwin
import Foundation
import SQLite3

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

/// Ratings live only in Application Support. No original file is opened for writing.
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
    private func identity(_ url: URL) -> String? {
        var info = stat()
        guard url.isFileURL, stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let volume = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? String(info.st_dev)
        return "\(volume):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }

    func save(_ stars: Int, for url: URL) throws {
        guard (0...5).contains(stars), let id = identity(url) else { throw CocoaError(.fileNoSuchFile) }
        let sql = stars == 0 ? "DELETE FROM ratings WHERE id=?" :
            "INSERT OR REPLACE INTO ratings(id,stars) VALUES(?,?)"
        try database().withStatement(sql) { stmt in
            try bind(id, to: stmt)
            if stars > 0 { sqlite3_bind_int(stmt, 2, Int32(stars)) }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw Database.Failure() }
        }
    }

    func read(_ urls: [URL]) throws -> [URL: Int] {
        try database().withStatement("SELECT stars FROM ratings WHERE id=?") { stmt in
            var result: [URL: Int] = [:]
            for url in urls {
                guard let id = identity(url) else { continue }
                sqlite3_reset(stmt)
                try bind(id, to: stmt)
                switch sqlite3_step(stmt) {
                case SQLITE_ROW: result[url] = Int(sqlite3_column_int(stmt, 0))
                case SQLITE_DONE: result[url] = 0
                default: throw Database.Failure()
                }
            }
            return result
        }
    }

    private func bind(_ id: String, to stmt: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, id, -1, transient) == SQLITE_OK else { throw Database.Failure() }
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
                id TEXT PRIMARY KEY, stars INTEGER NOT NULL CHECK(stars BETWEEN 1 AND 5)
            )
            """
            guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw Failure() }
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

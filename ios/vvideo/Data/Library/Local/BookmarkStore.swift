import Foundation
import SQLite3

nonisolated struct Bookmark: Codable, Sendable, Equatable {
    var sort: MediaSort
    var anchor: String?
    var neighbor: String?
    var fallback: String?
    var offset: Double = 0
    var width: Double = 0
    var groupIndex: Int = 0
    var revision: Int64 = 0
    var savedAt = Date()
    enum CodingKeys: String, CodingKey {
        case sort, anchor, neighbor, fallback, offset, width, groupIndex, revision, savedAt
    }
    static func cursor(for media: Media, revision: Int64, sort: MediaSort) throws -> String {
        let date = sort.field == .mtime ? media.modifiedAt : media.effectiveAt
        let key: String
        if sort.field == .name {
            key = media.name
        } else {
            guard let millis = Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded()) else {
                throw CocoaError(.coderInvalidValue)
            }
            let (nanos, overflow) = millis.multipliedReportingOverflow(by: 1_000_000)
            guard !overflow else { throw CocoaError(.coderInvalidValue) }
            key = String(nanos)
        }
        let fields: [String: Any] = [
            "directory_id": media.directoryID, "revision": revision, "sort": sort.field.rawValue,
            "direction": sort.direction, "kind": "", "key": key, "id": media.id,
        ]
        return try JSONSerialization.data(withJSONObject: fields).base64EncodedString().replacingOccurrences(
            of: "+", with: "-"
        ).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

actor BookmarkStore {
    private let url: URL
    init(url: URL) { self.url = url }
    private struct Failure: Error { let code: Int32 }
    private nonisolated final class Database {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_close(handle) }
    }
    private var database: Database?
    private func open() throws -> Database {
        if let database { return database }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var pointer: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard let handle = pointer else { throw Failure(code: code) }
        let connection = Database(handle)
        guard code == SQLITE_OK else { throw Failure(code: code) }
        sqlite3_busy_timeout(handle, 1500)
        try execute("BEGIN IMMEDIATE", on: handle)
        do {
            var version: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &version, nil) == SQLITE_OK,
                let version
            else { throw Failure(code: sqlite3_errcode(handle)) }
            let read = sqlite3_step(version)
            let revision = sqlite3_column_int(version, 0)
            sqlite3_finalize(version)
            guard read == SQLITE_ROW else { throw Failure(code: read) }
            if revision != 0 && revision != 1 { try execute("DROP TABLE IF EXISTS bookmarks_v1", on: handle) }
            try execute(
                "CREATE TABLE IF NOT EXISTS bookmarks_v1(server TEXT,library TEXT,folder INTEGER,payload BLOB NOT NULL,PRIMARY KEY(server,library,folder)) WITHOUT ROWID",
                on: handle)
            try execute("PRAGMA user_version=1", on: handle)
            try execute("COMMIT", on: handle)
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
        database = connection
        return connection
    }
    private func execute(_ sql: String, on handle: OpaquePointer) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw Failure(code: result) }
    }
    private func statement<T>(
        _ sql: String, server: String, folder: Folder, value: Data? = nil, body: (OpaquePointer) throws -> T
    ) throws -> T {
        let handle = try open().handle
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Failure(code: sqlite3_errcode(handle))
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, server, -1, transient) == SQLITE_OK,
            sqlite3_bind_text(stmt, 2, folder.libraryID, -1, transient) == SQLITE_OK,
            sqlite3_bind_int64(stmt, 3, folder.id) == SQLITE_OK
        else { throw Failure(code: sqlite3_errcode(handle)) }
        if let value {
            let result = value.withUnsafeBytes {
                sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32($0.count), transient)
            }
            guard result == SQLITE_OK else { throw Failure(code: result) }
        }
        return try body(stmt)
    }
    func read(server: String, folder: Folder) throws -> Bookmark? {
        try statement(
            "SELECT payload FROM bookmarks_v1 WHERE server=? AND library=? AND folder=?", server: server, folder: folder
        ) { stmt in
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return nil }
            guard code == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) else { throw Failure(code: code) }
            return try JSONDecoder().decode(
                Bookmark.self, from: Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0))))
        }
    }
    func write(_ bookmark: Bookmark, server: String, folder: Folder) throws {
        try statement(
            "INSERT OR REPLACE INTO bookmarks_v1 VALUES(?,?,?,?)", server: server, folder: folder,
            value: JSONEncoder().encode(bookmark)
        ) { stmt in
            let result = sqlite3_step(stmt)
            guard result == SQLITE_DONE else { throw Failure(code: result) }
        }
    }
}

import Foundation
import MediaEngine

nonisolated struct LibraryEntry: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let directoryID: Int64
    let healthy: Bool
    let coverVersion: String?
    enum CodingKeys: String, CodingKey {
        case id, name, healthy
        case directoryID = "directory_id"
        case coverVersion = "cover_version"
    }
    var folder: Folder {
        Folder(id: directoryID, libraryID: id, parentID: nil, name: name, revision: 0, coverVersion: coverVersion)
    }
}

nonisolated struct Folder: Codable, Hashable, Identifiable, Sendable {
    let id: Int64
    let libraryID: String
    let parentID: Int64?
    let name: String
    let revision: Int64
    let coverVersion: String?
    enum CodingKeys: String, CodingKey {
        case id, name, revision
        case libraryID = "library_id"
        case parentID = "parent_id"
        case coverVersion = "cover_version"
    }
}
nonisolated struct Media: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let version: String
    let libraryID: String
    let directoryID: Int64
    let kind: MediaKind
    let width: Int
    let height: Int
    let rotation: Int?
    let durationMS: Int64?
    let sizeBytes: Int64
    let effectiveAt: Date
    let modifiedAt: Date
    let capturedSource: String?
    let capturedRaw: String?
    let status: String
    enum CodingKeys: String, CodingKey {
        case id, name, version, kind, width, height, rotation, status
        case libraryID = "library_id"
        case directoryID = "directory_id"
        case durationMS = "duration_ms"
        case sizeBytes = "size_bytes"
        case effectiveAt = "effective_at"
        case modifiedAt = "modified_at"
        case capturedSource = "captured_source"
        case capturedRaw = "captured_raw"
    }
    var ratio: CGFloat {
        guard width > 0, height > 0 else { return 1 }
        return (rotation ?? 0) % 180 == 0 ? CGFloat(width) / CGFloat(height) : CGFloat(height) / CGFloat(width)
    }
    func resource(server: String) -> MediaResource {
        .init(
            serverID: server, libraryID: libraryID, mediaID: id, version: version, size: sizeBytes,
            durationMS: durationMS ?? 0, name: name)
    }
}
nonisolated enum MediaKind: String, Decodable, Sendable {
    case video, image, unknown
    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
nonisolated struct MediaSort: Codable, Hashable, Sendable {
    enum Field: String, Codable, CaseIterable { case capture, mtime, name }
    var field: Field = .capture
    var ascending = true
    var direction: String { ascending ? "asc" : "desc" }
    enum CodingKeys: String, CodingKey { case field, ascending }
}
nonisolated struct Listing<T: Decodable & Sendable>: Decodable, Sendable {
    let items: [T]
    enum CodingKeys: String, CodingKey { case items }
}
nonisolated struct CursorPage<T: Decodable & Sendable>: Decodable, Sendable {
    let items: [T]
    let next: String?
    let previous: String?
    let directory: Folder?
    let anchor: String?
    let anchorFound: Bool?
    let healthy: Bool?
    enum CodingKeys: String, CodingKey {
        case items
        case next = "next_cursor"
        case previous = "previous_cursor"
        case directory, anchor
        case anchorFound = "anchor_found"
        case healthy
    }
}
nonisolated struct FolderSearch: Decodable, Sendable {
    let directories: [Folder]
    let items: [Media]
    let truncated: Bool
    enum CodingKeys: String, CodingKey { case directories, items, truncated }
}
nonisolated struct ServerInfo: Decodable, Sendable {
    let version: String
    let capabilities: Set<String>
    enum CodingKeys: String, CodingKey { case version, capabilities }
}
nonisolated struct LibraryAPI: Sendable {
    let connection: ServerConnection
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)
        }
        return decoder
    }
    @concurrent func get<T: Decodable & Sendable>(_ path: [String], _ query: [String: String] = [:]) async throws -> T {
        let (data, response) = try await connection.read(connection.request(path, query: query), limit: 4 * 1024 * 1024)
        do { return try Self.decoder().decode(T.self, from: data) } catch {
            throw APIResponseError(requestID: response.value(forHTTPHeaderField: "X-Request-ID") ?? "", cause: error)
        }
    }
    func mediaPage(
        folder: Int64, sort: MediaSort, kind: MediaKind?, cursor: String? = nil, previous: Bool = false,
        anchor: String? = nil, fallback: String? = nil
    ) async throws -> CursorPage<Media> {
        var query = [
            "sort": sort.field.rawValue, "direction": sort.direction, "limit": "100", "previous": String(previous),
        ]
        query["cursor"] = cursor
        query["anchor"] = anchor
        query["kind"] = kind?.rawValue
        query["fallback"] = fallback
        return try await get(["directories", String(folder), "media"], query)
    }
    func children(folder: Int64, cursor: String? = nil, previous: Bool = false) async throws -> CursorPage<Folder> {
        var query = ["previous": String(previous)]
        query["cursor"] = cursor
        return try await get(["directories", String(folder), "children"], query)
    }
    func restore(folder: Int64, bookmark: Bookmark?, sort: MediaSort, kind: MediaKind?) async throws -> CursorPage<
        Media
    > {
        let page = try await mediaPage(
            folder: folder, sort: sort, kind: kind, anchor: bookmark?.anchor, fallback: bookmark?.fallback)
        guard page.healthy == true, page.anchorFound == false, let neighbor = bookmark?.neighbor else { return page }
        return try await mediaPage(
            folder: folder, sort: sort, kind: kind, anchor: neighbor, fallback: bookmark?.fallback)
    }
}
nonisolated struct APIResponseError: Error {
    let requestID: String
    let cause: any Error
}

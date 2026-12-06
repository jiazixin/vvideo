import Foundation

enum RangeFailure: Error { case invalid, changed, invalidResponse }

struct HTTPRange: Equatable {
    let start: Int64
    let end: Int64
    var count: Int64 { end - start + 1 }
    init(header: String?, size: Int64) throws {
        guard size > 0 else { throw RangeFailure.invalid }
        guard let header else {
            start = 0
            end = size - 1
            return
        }
        guard header.hasPrefix("bytes=") else { throw RangeFailure.invalid }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) else {
            throw RangeFailure.invalid
        }
        if parts[0].isEmpty {
            guard let tail = Int64(parts[1]), tail > 0 else { throw RangeFailure.invalid }
            start = max(0, size - tail)
            end = size - 1
        } else {
            guard let first = Int64(parts[0]), first < size else { throw RangeFailure.invalid }
            guard let last = parts[1].isEmpty ? size - 1 : Int64(parts[1]), last >= first else {
                throw RangeFailure.invalid
            }
            start = first
            end = min(size - 1, last)
        }
    }
}

/// Supplies aligned source blocks to playback and prefetch through one version guard.
actor RangeSource {
    let connection: ServerConnection
    let cache: BlockCache
    init(_ connection: ServerConnection, cache: BlockCache) {
        self.connection = connection
        self.cache = cache
    }

    func checked(_ item: MediaResource, request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        do {
            let response = try await connection.read(request, limit: limit, retry: false, binary: true)
            guard response.1.value(forHTTPHeaderField: "ETag") == "\"\(item.version)\"" else {
                throw RangeFailure.changed
            }
            return response
        } catch {
            if (request.httpMethod == "HEAD" && (error as? ServiceError)?.status == 409)
                || (error as? ServiceError)?.code == "revision_changed" || error as? RangeFailure == .changed
            {
                try await cache.invalidate(item.diskKey)
                throw RangeFailure.changed
            }
            throw error
        }
    }

    func validate(_ item: MediaResource) async throws -> String {
        var request = try item.request("bytes", connection: connection)
        request.httpMethod = "HEAD"
        let (_, response) = try await checked(item, request: request, limit: 0)
        guard response.statusCode == 200, response.expectedContentLength == item.size else {
            throw RangeFailure.invalidResponse
        }
        return response.mimeType ?? "application/octet-stream"
    }

    func block(_ item: MediaResource, at offset: Int64) async throws -> Data {
        try Task.checkCancellation()
        let key = item.diskKey
        let count = min(BlockCache.blockSize, item.size - offset)
        guard offset >= 0, count > 0, offset % BlockCache.blockSize == 0 else { throw RangeFailure.invalid }
        return try await cache.obtain(key: key, offset: offset, count: count) {
            try await self.download(item, offset: offset, count: count)
        }
    }

    private func download(_ item: MediaResource, offset: Int64, count: Int64) async throws -> Data {
        let end = offset + count - 1
        var request = try item.request("bytes", connection: connection)
        request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, http) = try await checked(item, request: request, limit: Int(count))
        guard http.statusCode == 206,
            http.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(end)/\(item.size)",
            data.count == count
        else { throw RangeFailure.invalidResponse }
        try Task.checkCancellation()
        return data
    }
}

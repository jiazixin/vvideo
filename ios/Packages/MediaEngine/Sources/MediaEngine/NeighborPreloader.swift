import Foundation

struct IndexHints: Decodable {
    struct Span: Decodable {
        let offset: Int64
        let length: Int64
        enum CodingKeys: String, CodingKey {
            case offset = "offset_bytes"
            case length = "length_bytes"
        }
    }
    let version: String
    let size: Int64
    let ranges: [Span]
    enum CodingKeys: String, CodingKey {
        case version
        case size = "size_bytes"
        case ranges
    }
    func blocks(for item: MediaResource) -> [Int64] {
        guard version == item.version, size == item.size, size > 0 else { return [] }
        let step = BlockCache.blockSize
        var result: [Int64] = []
        var seen = Set<Int64>()
        func add(_ start: Int64, _ length: Int64) {
            guard start >= 0, length > 0, length <= 8 * 1024 * 1024, start <= size - length else { return }
            for index in (start / step)...((start + length - 1) / step) {
                if result.count == 32 { break }
                if seen.insert(index).inserted { result.append(index * step) }
            }
        }
        for span in ranges.prefix(4) { add(span.offset, span.length) }
        let opening = item.durationMS > 0 ? max(Double(step), Double(size) * 3000 / Double(item.durationMS)) : 1_048_576
        add(0, min(size, Int64(min(4_194_304, opening))))
        return result
    }
}

/// At most one low-priority neighbor fill is owned by the playback session.
public actor NeighborPreloader {
    private let source: RangeSource
    private var task: Task<Void, Never>?
    public init(connection: ServerConnection, cache: BlockCache) { source = RangeSource(connection, cache: cache) }

    public func select(_ item: MediaResource?, hints: Bool = true) {
        let previous = task
        previous?.cancel()
        guard let item else {
            task = nil
            return
        }
        task = Task(priority: .utility) { [source] in
            do {
                await previous?.value
                try Task.checkCancellation()
                guard try await !source.cache.lowSpace() else { return }
                var index = IndexHints(version: item.version, size: item.size, ranges: [])
                if hints {
                    do {
                        let request = try item.request("index", connection: source.connection)
                        let (data, _) = try await source.connection.read(request, limit: 65536, retry: false)
                        index = try JSONDecoder().decode(IndexHints.self, from: data)
                    } catch let error as ServiceError where error.code == "revision_changed" {
                        try await source.cache.invalidate(item.diskKey)
                        return
                    } catch {
                        // Hints are optional. A cancelled fill must not start an opening sample.
                        try Task.checkCancellation()
                    }
                }
                for offset in index.blocks(for: item) {
                    try Task.checkCancellation()
                    _ = try await source.block(item, at: offset)
                }
            } catch {
                // A speculative miss leaves normal playback available.
            }
        }
    }

    public func cancel() async {
        let old = task
        task = nil
        old?.cancel()
        await old?.value
    }
}

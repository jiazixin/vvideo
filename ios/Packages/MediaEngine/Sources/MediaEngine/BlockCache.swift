import Foundation

/// Serializes cache file access and eviction. Clients only retain owned Data after a read.
public actor BlockCache {
    static let blockSize: Int64 = 256 * 1024
    private let root: URL
    private var budget: Int64
    private let freeSpace: @Sendable (URL) throws -> Int64
    private struct Entry {
        let size: Int64
        var access: Date
    }
    private struct Block: Hashable {
        let key: String
        let offset: Int64
    }
    private struct Flight {
        let id = UUID()
        var waiters: [AsyncThrowingStream<Data, Error>.Continuation] = []
    }
    private var flights: [Block: Flight] = [:]
    private var entries: [String: Entry] = [:]
    private var bytes: Int64 = 0
    private var loaded = false
    private(set) var generation = UUID()

    public init(root: URL, budget: Int64) {
        self.root = root
        self.budget = max(0, budget)
        freeSpace = { url in
            let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return Int64(values.volumeAvailableCapacity ?? 0)
        }
    }
    init(root: URL, budget: Int64, freeSpace: @escaping @Sendable (URL) throws -> Int64) {
        self.root = root
        self.budget = max(0, budget)
        self.freeSpace = freeSpace
    }

    private func prepare() throws {
        guard !loaded else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        var index: [String: Entry] = [:]
        for file in files {
            let info = try file.resourceValues(forKeys: keys)
            if info.isRegularFile == true {
                index[file.lastPathComponent] = Entry(
                    size: Int64(info.fileSize ?? 0), access: info.contentModificationDate ?? .distantPast)
            }
        }
        entries = index
        bytes = index.values.reduce(0) { $0 + $1.size }
        loaded = true
        try trim(to: budget)
    }

    public func usage() throws -> Int64 {
        try prepare()
        return bytes
    }

    public func lowSpace() throws -> Bool {
        try prepare()
        let free = try freeSpace(root)
        guard free < 256_000_000 else { return false }
        try trim(to: max(0, bytes - (256_000_000 - max(0, free))))
        return true
    }

    public func resize(to limit: Int64) throws {
        budget = max(0, limit)
        try prepare()
        try trim(to: budget)
    }

    private func remove(_ key: String) throws {
        let url = root.appending(path: key)
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {
            // The system may purge Caches.
        }
        bytes -= entries.removeValue(forKey: key)?.size ?? 0
    }

    private func trim(to limit: Int64) throws {
        guard bytes > limit else { return }
        for (key, _) in entries.sorted(by: { $0.value.access < $1.value.access }) {
            try remove(key)
            if bytes <= limit { break }
        }
    }

    func read(key: String, offset: Int64) throws -> Data? {
        try prepare()
        let file = "\(key)-\(offset)"
        guard let entry = entries[file] else { return nil }
        let url = root.appending(path: file)
        do {
            let data = try Data(contentsOf: url)
            guard data.count == entry.size else {
                try remove(file)
                return nil
            }
            let now = Date()
            if now.timeIntervalSince(entry.access) > 10 {
                try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
            }
            entries[file]?.access = now
            return data
        } catch CocoaError.fileReadNoSuchFile {
            try remove(file)
            return nil
        }
    }

    func store(_ data: Data, key: String, offset: Int64, epoch: UUID) throws {
        try prepare()
        guard epoch == generation else { throw CancellationError() }
        guard data.count <= budget else { return }
        if try lowSpace() { return }
        let file = "\(key)-\(offset)"
        if entries[file] != nil { return }
        if bytes + Int64(data.count) > budget { try trim(to: max(0, budget - budget / 20 - Int64(data.count))) }
        try data.write(to: root.appending(path: file), options: .atomic)
        entries[file] = Entry(size: Int64(data.count), access: Date())
        bytes += Int64(data.count)
    }

    /// Coalesces overlapping playback and prefetch reads. A cancelled owner lets a live reader take over.
    func obtain(key: String, offset: Int64, count: Int64, load: @Sendable () async throws -> Data) async throws -> Data
    {
        let block = Block(key: key, offset: offset)
        let epoch = generation
        while true {
            try Task.checkCancellation()
            guard epoch == generation else { throw CancellationError() }
            if let hit = try read(key: key, offset: offset) {
                if hit.count == count { return hit }
                try remove("\(key)-\(offset)")
            }
            if flights[block] != nil {
                let (stream, waiter) = AsyncThrowingStream<Data, Error>.makeStream()
                flights[block]?.waiters.append(waiter)
                var iterator = stream.makeAsyncIterator()
                do {
                    if let data = try await iterator.next() {
                        try Task.checkCancellation()
                        return data
                    }
                } catch is CancellationError { try Task.checkCancellation() }
                continue
            }
            let flight = Flight()
            flights[block] = flight
            do {
                let data = try await load()
                try Task.checkCancellation()
                guard epoch == generation else { throw CancellationError() }
                guard flights[block]?.id == flight.id else { throw RangeFailure.changed }
                try store(data, key: key, offset: offset, epoch: epoch)
                for waiter in flights.removeValue(forKey: block)?.waiters ?? [] {
                    waiter.yield(data)
                    waiter.finish()
                }
                return data
            } catch {
                if flights[block]?.id == flight.id {
                    let failure: any Error = Task.isCancelled ? CancellationError() : error
                    for waiter in flights.removeValue(forKey: block)?.waiters ?? [] { waiter.finish(throwing: failure) }
                }
                throw error
            }
        }
    }

    func invalidate(_ key: String) throws {
        try prepare()
        for block in flights.keys.filter({ $0.key == key }) {
            for waiter in flights.removeValue(forKey: block)?.waiters ?? [] {
                waiter.finish(throwing: RangeFailure.changed)
            }
        }
        for file in entries.keys.filter({ $0.hasPrefix(key + "-") }) { try remove(file) }
    }

    public func clear() throws {
        generation = UUID()
        for flight in flights.values {
            for waiter in flight.waiters { waiter.finish(throwing: CancellationError()) }
        }
        flights.removeAll()
        try prepare()
        for file in Array(entries.keys) { try remove(file) }
    }
}

import Foundation
import MediaEngine
import Nuke
import UIKit

nonisolated struct ImageAsset: Hashable, Sendable {
    let path: [String]
    let version: String
    let library: String
    let size: Int64?
    static func cover(_ folder: Folder) -> Self? {
        guard let version = folder.coverVersion, !version.isEmpty else { return nil }
        return Self(
            path: ["directories", String(folder.id), "cover"], version: version, library: folder.libraryID, size: nil)
    }
    static func media(_ item: Media, original: Bool = false) -> Self {
        Self(
            path: ["media", item.id, original ? "bytes" : "thumbnail"], version: item.version, library: item.libraryID,
            size: original ? item.sizeBytes : nil)
    }
}

actor ImageStore {
    private let root: URL
    private var limit: Int
    private var pipeline: ImagePipeline?
    private var disk: DataCache?
    private var tasks: [UUID: ImageTask] = [:]
    private var clearing = false
    private var generation = UUID()
    private var upperBound = 0
    init(root: URL, limit: Int) {
        self.root = root
        self.limit = limit
    }

    private func prepare() throws -> ImagePipeline {
        if let pipeline { return pipeline }
        let disk = try DataCache(path: root)
        disk.sizeLimit = limit
        disk.isSweepEnabled = false
        disk.sweep()
        upperBound = disk.totalAllocatedSize
        let pipeline = ImagePipeline {
            $0.imageCache = ImageCache(costLimit: 64 * 1024 * 1024, countLimit: 256)
            $0.isProgressiveDecodingEnabled = false
        }
        self.disk = disk
        self.pipeline = pipeline
        return pipeline
    }

    func image(_ asset: ImageAsset, pixels: Int, connection: ServerConnection) async throws -> UIImage {
        guard !clearing else { throw CancellationError() }
        let pipeline = try prepare()
        let urlRequest = try connection.request(asset.path, query: ["version": asset.version])
        guard let url = urlRequest.url else { throw URLError(.badURL) }
        let key = asset.library + "|" + url.absoluteString
        let epoch = generation
        var request = ImageRequest(id: key) {
            try await self.source(for: asset, key: key, request: urlRequest, connection: connection, epoch: epoch)
        }
        request.thumbnail = .init(maxPixelSize: Float(max(1, min(pixels, 8192))))
        let id = UUID()
        let task = pipeline.imageTask(with: request)
        tasks[id] = task
        defer { tasks.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            try await task.image
        } onCancel: {
            task.cancel()
        }
    }
    private func source(
        for asset: ImageAsset, key: String, request: URLRequest, connection: ServerConnection, epoch: UUID
    ) async throws -> Data {
        guard !clearing, epoch == generation, let disk else { throw CancellationError() }
        if let file = disk.url(for: key), FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file, options: .alwaysMapped)
                var touched = file
                var values = URLResourceValues()
                values.contentAccessDate = Date()
                try touched.setResourceValues(values)
                if asset.size == nil || asset.size == Int64(data.count) { return data }
            } catch CocoaError.fileReadNoSuchFile {
                // Caches may be purged by the system.
            }
        }
        let data: Data
        if let size = asset.size {
            data = try await connection.downloadImage(request, expected: size)
        } else {
            data = try await connection.read(request, limit: 4 * 1024 * 1024, binary: true).0
        }
        try Task.checkCancellation()
        guard !clearing, epoch == generation else { throw CancellationError() }
        let charge = (data.count + 16383) / 16384 * 16384
        guard charge <= limit else { return data }
        let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        if free < 256_000_000 + charge {
            disk.sizeLimit = max(0, upperBound - 256_000_000)
            disk.sweep()
            disk.sizeLimit = limit
            upperBound = disk.totalAllocatedSize
            return data
        }
        if upperBound > limit - charge {
            disk.sizeLimit = limit - charge
            disk.sweep()
            disk.sizeLimit = limit
            upperBound = disk.totalAllocatedSize
        }
        if upperBound <= limit - charge {
            disk.storeData(data, for: key)
            disk.flush(for: key)
            upperBound += charge
        }
        return data
    }
    func resize(_ bytes: Int) throws {
        limit = bytes
        _ = try prepare()
        disk?.sizeLimit = bytes
        disk?.flush()
        disk?.sweep()
        upperBound = disk?.totalAllocatedSize ?? 0
    }
    func usage() throws -> Int {
        _ = try prepare()
        disk?.flush()
        return disk?.totalSize ?? 0
    }
    func clear() async throws {
        clearing = true
        generation = UUID()
        defer { clearing = false }
        _ = try prepare()
        let active = Array(tasks.values)
        for task in active { task.cancel() }
        for task in active {
            _ = try? await task.response
            // Cancellation is expected during cleanup.
        }
        pipeline?.invalidate()
        pipeline?.cache.removeAll()
        disk?.removeAll()
        disk?.flush()
        pipeline = nil
        disk = nil
    }
}

@MainActor final class MediaStorage {
    let video: BlockCache
    let images: ImageStore
    let player = PlaybackSession()
    private var releasing: Task<Void, Never>?
    private(set) var proxy: LoopbackProxy?
    private(set) var preloader: NeighborPreloader?
    init(root: URL, gb: Int) {
        video = BlockCache(root: root.appending(path: "VideoBlocks"), budget: Int64(gb) * 900_000_000)
        images = ImageStore(root: root.appending(path: "Images"), limit: gb * 100_000_000)
    }
    func connect(_ connection: ServerConnection) async {
        await release()
        proxy = LoopbackProxy(connection: connection, cache: video)
        preloader = NeighborPreloader(connection: connection, cache: video)
    }
    func beginRelease() {
        player.stop()
        let previous = releasing
        let neighbors = preloader
        let playbackProxy = proxy
        releasing = Task { [player] in
            await previous?.value
            async let audio: Void = player.releaseAudio()
            async let cancel: Void = neighbors?.cancel() ?? ()
            await playbackProxy?.stop()
            _ = await (audio, cancel)
        }
    }
    func waitForRelease() async { await releasing?.value }
    func release() async {
        beginRelease()
        await waitForRelease()
    }
    func resize(gb: Int) async throws {
        guard [1, 5, 10].contains(gb) else { throw URLError(.badURL) }
        await preloader?.cancel()
        try await video.resize(to: Int64(gb) * 900_000_000)
        try await images.resize(gb * 100_000_000)
    }
    func clear() async throws {
        await release()
        try await video.clear()
        try await images.clear()
    }
}

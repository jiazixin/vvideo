import Foundation
import MediaEngine
import Observation
import UIKit

@Observable final class PlaybackClock {
    var seconds: Double = 0
    var buffered: Double = 0
    var duration: Double = 0
    var paused = false
}
@Observable final class ViewerModel {
    let api: LibraryAPI
    let storage: MediaStorage
    let sort: MediaSort
    let hints: Bool
    private(set) var item: Media
    private(set) var window = PageWindow<Media>()
    var controls = true
    private weak var adjustedScreen: UIScreen?
    private var originalBrightness: CGFloat?
    func beginBrightness(on screen: UIScreen) -> CGFloat {
        if adjustedScreen !== screen {
            restoreBrightness()
            adjustedScreen = screen
            originalBrightness = screen.brightness
        }
        return screen.brightness
    }
    func setBrightness(_ value: CGFloat) { adjustedScreen?.brightness = value }
    private func restoreBrightness() {
        if let originalBrightness { adjustedScreen?.brightness = originalBrightness }
        adjustedScreen = nil
        originalBrightness = nil
    }
    var detail = false
    var message: String?
    var rate: Double = 1
    var ready = false
    var feedback: String?
    var refresh = UUID()
    let clock = PlaybackClock()
    private var seekChain = SeekChain()
    private var levelText: String?
    private var generation = UUID()
    private var stopped = false
    private var moving = false
    private var wasPaused = false
    private var direction = 1
    private var warming: Task<Void, Never>?
    private(set) var pageIDs: [String] = []
    private var queuedNeighbor: String?
    private var prefetchTask: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var paging: Task<Void, Never>?
    private var pendingSeek: Double?
    private var seekTime: TimeInterval = 0
    init(item: Media, sort: MediaSort, api: LibraryAPI, storage: MediaStorage, hints: Bool) {
        self.item = item
        self.sort = sort
        self.api = api
        self.storage = storage
        self.hints = hints
    }
    var isVideo: Bool { item.kind == .video }
    var duration: Double { clock.duration > 0 ? clock.duration : max(0, Double(item.durationMS ?? 0) / 1000) }
    func neighbor(_ delta: Int) -> Media? {
        guard let index = window.items.firstIndex(where: { $0.id == item.id }),
            window.items.indices.contains(index + delta)
        else { return nil }
        return window.items[index + delta]
    }
    func start() async {
        select(item)
        await fetchAround()
    }
    private func fetchAround() async {
        let target = item
        do {
            let page = try await api.mediaPage(
                folder: target.directoryID, sort: sort, kind: target.kind, anchor: target.id)
            try Task.checkCancellation()
            guard item.id == target.id else { return }
            window.reset(page, fromStart: false)
            pageIDs = window.items.map(\.id)
            extend()
        } catch { if !Task.isCancelled { message = Diagnostic.message(error) } }
    }
    private func extend() {
        paging?.cancel()
        let id = item.id
        paging = Task {
            guard let index = window.items.firstIndex(where: { $0.id == id }) else { return }
            for before in [true, false] {
                let cursor = before ? window.previous : window.next
                guard let cursor, before ? index < 3 : index >= window.items.count - 3 else { continue }
                do {
                    let page = try await api.mediaPage(
                        folder: item.directoryID, sort: sort, kind: item.kind, cursor: cursor, previous: before)
                    try Task.checkCancellation()
                    guard item.id == id else { return }
                    window.add(page, before: before)
                    pageIDs = window.items.map(\.id)
                } catch let error as ServiceError where error.code == "revision_changed" {
                    if item.id == id { await fetchAround() }
                    return
                } catch {
                    if !Task.isCancelled { message = Diagnostic.message(error) }
                    return
                }
            }
        }
    }
    func transition() {
        moving = true
        wasPaused = storage.player.isPaused
        warming?.cancel()
        storage.player.setPaused(true)
        prefetchTask?.cancel()
        prefetchTask = Task { await storage.preloader?.cancel() }
        queuedNeighbor = nil
    }
    func resumeTransition() {
        moving = false
        storage.player.setPaused(wasPaused)
    }
    func select(_ media: Media) {
        if let oldIndex = window.items.firstIndex(where: { $0.id == item.id }),
            let index = window.items.firstIndex(where: { $0.id == media.id }), oldIndex != index
        {
            direction = index > oldIndex ? 1 : -1
        }
        stopped = false
        warming?.cancel()
        generation = UUID()
        moving = false
        loading?.cancel()
        storage.player.stop()
        item = media
        ready = false
        message = nil
        feedback = nil
        seekChain = SeekChain()
        levelText = nil
        pendingSeek = nil
        clock.seconds = 0
        clock.buffered = 0
        clock.duration = 0
        clock.paused = false
        refresh = UUID()
        let epoch = generation
        loading = Task {
            await storage.waitForRelease()
            guard !Task.isCancelled, epoch == generation else { return }
            await storage.preloader?.cancel()
            queuedNeighbor = nil
            guard !Task.isCancelled, epoch == generation else { return }
            await storage.proxy?.stop()
            guard media.kind == .video, let proxy = storage.proxy, !Task.isCancelled else { return }
            do {
                let url = try await proxy.open(media.resource(server: api.connection.origin.absoluteString)) {
                    [weak self] changed in
                    await self?.revisionChanged(changed, epoch: epoch)
                }
                try Task.checkCancellation()
                guard epoch == generation else { return }
                await storage.player.open(url: url, name: media.name)
                guard epoch == generation, !Task.isCancelled else { return }
                storage.player.setRate(rate)
                if moving { storage.player.setPaused(true) }
            } catch { if !Task.isCancelled && epoch == generation { message = Diagnostic.message(error) } }
        }
        extend()
    }
    private func revisionChanged(_ old: MediaResource, epoch: UUID) async {
        guard epoch == generation else { return }
        do {
            let fresh: Media = try await api.get(["media", old.mediaID])
            guard epoch == generation else { return }
            if fresh.version != old.version {
                select(fresh)
            } else {
                storage.player.setPaused(true)
                message = String(localized: "原文件已变化，等待服务器更新索引")
            }
        } catch { if !Task.isCancelled && epoch == generation { message = Diagnostic.message(error) } }
    }
    func retry() async {
        let target = item
        do {
            let fresh: Media = try await api.get(["media", target.id])
            guard item.id == target.id, !Task.isCancelled else { return }
            select(fresh)
        } catch { if !Task.isCancelled { message = Diagnostic.message(error) } }
    }
    func sample() {
        guard isVideo, !moving else { return }
        let player = storage.player
        player.update()
        ready = player.ready
        clock.duration = player.duration
        if let code = player.errorCode { message = String(localized: "无法解码此视频（\(code)）") }
        clock.seconds = player.seconds
        clock.buffered = player.bufferedSeconds
        clock.paused = player.isPaused
        let now = ProcessInfo.processInfo.systemUptime
        let amount = seekChain.label(at: now)
        feedback = levelText ?? (amount == 0 ? nil : "\(amount>0 ? "+":"")\(amount) s")
        let next = ready && !player.buffering ? neighbor(direction) : nil
        if next?.id != queuedNeighbor {
            queuedNeighbor = next?.id
            warming?.cancel()
            if next != nil {
                let covers = [neighbor(direction), neighbor(2 * direction)].compactMap { $0 }
                warming = Task {
                    for media in covers {
                        guard !Task.isCancelled else { return }
                        do {
                            _ = try await storage.images.image(.media(media), pixels: 640, connection: api.connection)
                        } catch { return }  // Speculative cover loads are retried when visible.
                    }
                }
            }
            prefetchTask?.cancel()
            prefetchTask = Task {
                await storage.preloader?.select(
                    next?.resource(server: api.connection.origin.absoluteString), hints: hints)
            }
        }
    }
    func skip(forward: Bool, chain: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let step = chain ? seekChain.tap(forward: forward, time: now) : (forward ? 15 : -15)
        let start = now - seekTime <= 0.6 ? pendingSeek ?? storage.player.seconds : storage.player.seconds
        let target = min(duration, max(0, start + Double(step)))
        pendingSeek = target
        seekTime = now
        storage.player.seek(to: target)
        sample()
    }
    func showLevel(_ value: CGFloat?) {
        levelText = value.map { String(localized: "\(Int(($0*100).rounded()))%") }
        feedback = levelText
    }
    func stop() {
        restoreBrightness()
        guard !stopped else { return }
        stopped = true
        moving = true
        warming?.cancel()
        generation = UUID()
        loading?.cancel()
        paging?.cancel()
        prefetchTask?.cancel()
        storage.beginRelease()
    }
}

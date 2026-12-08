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
enum ViewerFeedback: Equatable {
    case level(brightness: Bool, percent: Int)
    case skip(Int)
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
    private(set) var rate: Double = 1
    private(set) var heldRate: Double?
    private var pausedBeforeHold = false
    private(set) var isMuted: Bool
    var ready = false
    private(set) var feedback: ViewerFeedback?
    var refresh = UUID()
    let clock = PlaybackClock()
    private var seekChain = SeekChain()
    private var levelFeedback: ViewerFeedback?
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
        isMuted = storage.player.isMuted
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
        endHold()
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
        heldRate = nil
        storage.player.stop()
        storage.player.setRate(rate)
        item = media
        ready = false
        message = nil
        feedback = nil
        seekChain = SeekChain()
        levelFeedback = nil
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
                storage.player.setRate(heldRate ?? rate)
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
        feedback = levelFeedback ?? (amount == 0 ? nil : .skip(amount))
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
        seek(to: start + Double(step))
    }
    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let target = min(duration, max(0, seconds))
        pendingSeek = target
        seekTime = ProcessInfo.processInfo.systemUptime
        storage.player.seek(to: target)
        clock.seconds = target
        sample()
    }
    func showLevel(_ value: CGFloat?, brightness: Bool) {
        levelFeedback = value.map { .level(brightness: brightness, percent: Int(($0 * 100).rounded())) }
        feedback = levelFeedback
    }
    func toggleMute() {
        storage.player.setMuted(!storage.player.isMuted)
        isMuted = storage.player.isMuted
    }
    func setRate(_ value: Double) {
        rate = value
        storage.player.setRate(heldRate ?? value)
    }
    func beginHold() {
        guard isVideo, ready, !moving, !stopped, message == nil, heldRate == nil else { return }
        pausedBeforeHold = storage.player.isPaused
        updateHold(2)
        if pausedBeforeHold { storage.player.setPaused(false) }
    }
    func updateHold(_ value: Double) {
        heldRate = value
        storage.player.setRate(value)
    }
    func endHold() {
        guard heldRate != nil else { return }
        heldRate = nil
        if pausedBeforeHold { storage.player.setPaused(true) }
        storage.player.setRate(rate)
    }
    func stop() {
        restoreBrightness()
        guard !stopped else { return }
        heldRate = nil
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

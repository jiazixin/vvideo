import AVFAudio
import MediaPlayer
import SwiftUI
import UIKit

/// Holds the outgoing page above its reusable render surface during dismissal.
final class ViewerExitSnapshot {
    weak var pager: UIPageViewController?
    private weak var frozen: UIView?
    func freeze() {
        guard frozen == nil, let view = pager?.view, let snapshot = view.snapshotView(afterScreenUpdates: false) else {
            return
        }
        snapshot.frame = view.bounds
        snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        snapshot.isUserInteractionEnabled = false
        view.addSubview(snapshot)
        frozen = snapshot
    }
}

struct ViewerPager: UIViewControllerRepresentable {
    let model: ViewerModel
    let exitSnapshot: ViewerExitSnapshot
    let refresh: UUID
    let ready: Bool
    let windowIDs: [String]
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(
            transitionStyle: .scroll, navigationOrientation: model.isVideo ? .vertical : .horizontal)
        let coordinator = context.coordinator
        exitSnapshot.pager = pager
        pager.delegate = coordinator
        pager.dataSource = coordinator
        let page = MediaPageController(model: model, item: model.item)
        pager.setViewControllers([page], direction: .forward, animated: false)
        return pager
    }
    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        if context.coordinator.windowIDs != windowIDs {
            context.coordinator.windowIDs = windowIDs
            pager.dataSource = nil
            pager.dataSource = context.coordinator
        }
        if let page = pager.viewControllers?.first as? MediaPageController, page.item.id == model.item.id {
            page.attachActive()
        }
    }
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        let model: ViewerModel
        var windowIDs: [String] = []
        init(_ model: ViewerModel) { self.model = model }
        private func page(_ controller: UIViewController, _ delta: Int) -> UIViewController? {
            guard let current = controller as? MediaPageController,
                let index = model.window.items.firstIndex(where: { $0.id == current.item.id }),
                model.window.items.indices.contains(index + delta)
            else { return nil }
            return MediaPageController(model: model, item: model.window.items[index + delta])
        }
        func pageViewController(_ pager: UIPageViewController, viewControllerBefore controller: UIViewController)
            -> UIViewController?
        { page(controller, -1) }
        func pageViewController(_ pager: UIPageViewController, viewControllerAfter controller: UIViewController)
            -> UIViewController?
        { page(controller, 1) }
        func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) {
            model.transition()
        }
        func pageViewController(
            _ pager: UIPageViewController, didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController], transitionCompleted completed: Bool
        ) {
            guard let current = pager.viewControllers?.first as? MediaPageController else { return }
            if completed { model.select(current.item) } else { model.resumeTransition() }
            current.attachActive()
        }
    }
}

final class MediaPageController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let model: ViewerModel
    let item: Media
    private let zoom = UIScrollView()
    private let photo = UIImageView()
    private let volume = MPVolumeView()
    private var load: Task<Void, Never>?
    private var loadKey = ""
    private var level: CGFloat = 0
    private var brightness = false
    private var holdOrigin: CGFloat = 0
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private var edge: UIPanGestureRecognizer?
    init(model: ViewerModel, item: Media) {
        self.model = model
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        zoom.delegate = self
        zoom.minimumZoomScale = 1
        zoom.maximumZoomScale = model.isVideo ? 1 : 5
        zoom.bouncesZoom = !model.isVideo
        zoom.showsVerticalScrollIndicator = false
        zoom.showsHorizontalScrollIndicator = false
        zoom.contentInsetAdjustmentBehavior = .never
        view.addSubview(zoom)
        zoom.addSubview(photo)
        photo.contentMode = .scaleAspectFit
        let single = StationaryTap(target: self, action: #selector(toggle))
        let double = StationaryTap(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        if model.isVideo {
            let long = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
            long.minimumPressDuration = 0.4
            let pan = UIPanGestureRecognizer(target: self, action: #selector(adjust(_:)))
            pan.require(toFail: long)
            double.require(toFail: long)
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            view.addGestureRecognizer(long)
            view.addGestureRecognizer(pan)
            edge = pan
            zoom.isScrollEnabled = false
            volume.frame = CGRect(x: -120, y: 0, width: 100, height: 40)
            volume.alpha = 0.01
            view.addSubview(volume)
        }
    }
    private var pagerScroll: UIScrollView? { parent?.view.subviews.compactMap { $0 as? UIScrollView }.first }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachActive()
    }
    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil {
            loadViewIfNeeded()
            if let edge { pagerScroll?.panGestureRecognizer.require(toFail: edge) }
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        load?.cancel()
        loadKey = ""
        pagerScroll?.isScrollEnabled = true
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        zoom.frame = view.bounds
        if zoom.zoomScale == 1 {
            photo.frame = zoom.bounds
            zoom.contentSize = zoom.bounds.size
        }
        attachActive()
    }
    func attachActive() {
        guard isViewLoaded, view.bounds.width > 0 else { return }
        let active = model.item.id == item.id
        if active && model.isVideo {
            let surface = model.storage.player.surface
            if surface.superview !== view { view.insertSubview(surface, at: 0) }
            surface.isAccessibilityElement = model.ready
            surface.accessibilityIdentifier = "viewer.frame"
            surface.accessibilityLabel = model.item.name
            surface.frame = view.bounds
            model.storage.player.layout()
        }
        zoom.isHidden = model.isVideo && active && model.ready
        let displayed = active ? model.item : item
        let pixels = Int(max(view.bounds.width, view.bounds.height) * traitCollection.displayScale)
        let key = "\(displayed.version)-\(pixels)-\(active ? model.refresh.uuidString:"")"
        if key == loadKey { return }
        loadKey = key
        load?.cancel()
        load = Task {
            do {
                let image = try await model.storage.images.image(
                    .media(displayed, original: displayed.kind == .image), pixels: pixels,
                    connection: model.api.connection)
                try Task.checkCancellation()
                photo.image = image
            } catch {
                if !Task.isCancelled && model.item.id == item.id && item.kind == .image {
                    model.message = Diagnostic.message(error)
                }
            }
        }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { item.kind == .image ? photo : nil }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { pagerScroll?.isScrollEnabled = scrollView.zoomScale <= 1.001 }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        pagerScroll?.isScrollEnabled = scale <= 1.001
    }
    @objc private func toggle() { model.controls.toggle() }
    @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) {
        if model.isVideo {
            let x = recognizer.location(in: view).x / view.bounds.width
            if x < 1.0 / 3 || x > 2.0 / 3 {
                model.skip(forward: x > 0.5, chain: true)
            } else {
                model.storage.player.setPaused(!model.storage.player.isPaused)
            }
        } else if zoom.zoomScale > 1 {
            zoom.setZoomScale(1, animated: true)
        } else {
            let point = recognizer.location(in: photo)
            let size = CGSize(width: zoom.bounds.width / 2.5, height: zoom.bounds.height / 2.5)
            zoom.zoom(
                to: CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                animated: true)
        }
    }
    @objc private func hold(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard model.item.id == item.id else { return }
            holdOrigin = recognizer.location(in: view).x
            model.beginHold()
            if model.heldRate != nil { pagerScroll?.isScrollEnabled = false }
            selectionFeedback.prepare()
        case .changed:
            guard model.item.id == item.id, let current = model.heldRate else { return }
            let rate = HoldSpeed.rate(displacement: recognizer.location(in: view).x - holdOrigin)
            if rate != current {
                model.updateHold(rate)
                selectionFeedback.selectionChanged()
                selectionFeedback.prepare()
            }
        case .ended, .failed, .cancelled:
            pagerScroll?.isScrollEnabled = true
            if model.item.id == item.id { model.endHold() }
        default: break
        }
    }
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let point = pan.location(in: view)
        let move = pan.translation(in: view)
        let start = point.x - move.x
        return abs(move.y) > abs(move.x) && (start < view.bounds.width * 0.2 || start > view.bounds.width * 0.8)
    }
    @objc private func adjust(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            brightness = pan.location(in: view).x - pan.translation(in: view).x < view.bounds.midX
            if brightness, let screen = view.window?.windowScene?.screen {
                level = model.beginBrightness(on: screen)
            } else {
                level = CGFloat(AVAudioSession.sharedInstance().outputVolume)
            }
            pan.setTranslation(.zero, in: view)
        case .changed:
            let value = SeekChain.level(start: level, dy: pan.translation(in: view).y, height: view.bounds.height)
            if brightness {
                model.setBrightness(value)
            } else if let slider = volume.subviews.compactMap({ $0 as? UISlider }).first {
                slider.setValue(Float(value), animated: false)
                slider.sendActions(for: .touchUpInside)
            }
            model.showLevel(value, brightness: brightness)
        default: model.showLevel(nil, brightness: brightness)
        }
    }
}

private final class StationaryTap: UITapGestureRecognizer {
    private var origin: CGPoint?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        origin = touches.first?.location(in: view)
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let origin, let point = touches.first?.location(in: view), hypot(point.x - origin.x, point.y - origin.y) > 10
        {
            state = .failed
        } else {
            super.touchesMoved(touches, with: event)
        }
    }
    override func reset() {
        super.reset()
        origin = nil
    }
}

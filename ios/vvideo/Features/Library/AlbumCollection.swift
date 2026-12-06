import MediaEngine
import SwiftUI
import UIKit

private struct AlbumRow: Equatable {
    let key: String
    let folders: [Folder]
    let items: [Media]
    let geometry: AlbumGeometry?
    let date: String?
}

struct AlbumCollection: UIViewControllerRepresentable {
    let model: DirectoryModel
    let images: ImageStore
    let cache: AlbumLayoutCache
    let change: UUID
    let openFolder: (Folder) -> Void
    let openMedia: (Media) -> Void
    func makeUIViewController(context: Context) -> AlbumController { AlbumController(self) }
    func updateUIViewController(_ controller: AlbumController, context: Context) { controller.update(self) }
    static func dismantleUIViewController(_ controller: AlbumController, coordinator: ()) { controller.end() }
}

final class AlbumController: UIViewController, UICollectionViewDelegateFlowLayout {
    private var input: AlbumCollection
    private let flow = UICollectionViewFlowLayout()
    private lazy var list = UICollectionView(frame: .zero, collectionViewLayout: flow)
    private var source: UICollectionViewDiffableDataSource<Int, String>?
    private var rows: [String: AlbumRow] = [:]
    private var keys: [String] = []
    private var task: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    private var version: UUID?
    private var restore: UUID?
    private var width: CGFloat = 0
    private var applying = false
    init(_ input: AlbumCollection) {
        self.input = input
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.backgroundColor = .clear
        list.accessibilityIdentifier = "album.collection"
        list.delegate = self
        list.alwaysBounceVertical = true
        list.contentInsetAdjustmentBehavior = .never
        flow.minimumLineSpacing = 10
        view.addSubview(list)
        let cell = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, key in
            guard let self, let row = self.rows[key] else { return }
            let content = AlbumRowView(
                row: row, input: self.input, width: self.width, scale: self.traitCollection.displayScale)
            cell.contentConfiguration = UIHostingConfiguration { content }.margins(.all, 0)
        }
        source = UICollectionViewDiffableDataSource(collectionView: list) { view, path, key in
            view.dequeueConfiguredReusableCell(using: cell, for: path, item: key)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        list.frame = view.bounds
        update(input)
    }
    func update(_ next: AlbumCollection) {
        input = next
        guard isViewLoaded, view.bounds.width > 24 else { return }
        let w = floor(view.bounds.width - 24)
        guard width != w || version != next.change else { return }
        width = w
        version = next.change
        let model = next.model
        let search = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let folders = search ? model.results?.directories ?? [] : model.media.atStart ? model.children.items : []
        let items = search ? model.results?.items ?? [] : model.media.items
        let screen = view.window?.windowScene?.screen.bounds.size ?? view.bounds.size
        let density = traitCollection.displayScale
        let field = search ? MediaSort.Field.name : model.sort.field
        task?.cancel()
        task = Task {
            var result: [AlbumRow] = []
            for i in stride(from: 0, to: folders.count, by: 2) {
                result.append(
                    AlbumRow(
                        key: "d" + String(folders[i].id), folders: Array(folders[i..<min(i + 2, folders.count)]),
                        items: [], geometry: nil, date: nil))
            }
            var day: Date?
            for i in stride(from: 0, to: items.count, by: 10) {
                let group = Array(items[i..<min(i + 10, items.count)])
                let geo = await next.cache.layout(
                    .init(ratios: group.map(\.ratio), width: w, screen: screen, density: density))
                guard !Task.isCancelled else { return }
                let date = field == .mtime ? items[i].modifiedAt : items[i].effectiveAt
                let current = Calendar.current.startOfDay(for: date)
                let label = field != .name && day != current ? Self.dayLabel(date) : nil
                day = current
                result.append(AlbumRow(key: "m" + items[i].id, folders: [], items: group, geometry: geo, date: label))
            }
            guard !Task.isCancelled else { return }
            let fresh = restore != model.restoreSerial
            let position = fresh ? model.restorePosition : visiblePosition()
            restore = model.restoreSerial
            applying = true
            let oldRows = rows
            rows = Dictionary(uniqueKeysWithValues: result.map { ($0.key, $0) })
            keys = result.map(\.key)
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(keys)
            snapshot.reconfigureItems(keys.filter { oldRows[$0] != nil && oldRows[$0] != rows[$0] })
            await source?.apply(snapshot, animatingDifferences: false)
            guard !Task.isCancelled else { return }
            flow.invalidateLayout()
            list.layoutIfNeeded()
            if let pos = position,
                let row = result.first(where: {
                    $0.key == pos.row || $0.items.contains(where: { "m" + $0.id == pos.row })
                }),
                let path = source?.indexPath(for: row.key), let frame = list.layoutAttributesForItem(at: path)?.frame
            {
                list.setContentOffset(
                    CGPoint(
                        x: 0,
                        y: min(
                            max(
                                0,
                                frame.minY
                                    + (pos.width == w
                                        ? pos.offset
                                        : (row.items.firstIndex(where: { "m" + $0.id == pos.row }).flatMap {
                                            row.geometry?.tiles[$0].frame.minY
                                        } ?? 0))),
                            max(0, list.contentSize.height - list.bounds.height))), animated: false)
            } else if fresh {
                list.setContentOffset(.zero, animated: false)
            }
            applying = false
        }
    }
    static func dayLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "今天") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return String(localized: "昨天")
        }
        return calendar.component(.year, from: date) == calendar.component(.year, from: now)
            ? date.formatted(.dateTime.month().day()) : date.formatted(.dateTime.year().month().day())
    }
    private func visiblePosition() -> ListPosition? {
        guard let path = list.indexPathsForVisibleItems.min(), let key = source?.itemIdentifier(for: path),
            let frame = list.layoutAttributesForItem(at: path)?.frame
        else { return nil }
        return ListPosition(row: key, offset: list.contentOffset.y - frame.minY, width: width)
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !applying, let position = visiblePosition(), let row = rows[position.row] else { return }
        let y = position.offset - (row.date == nil ? 0 : 32)
        let index = row.geometry?.tiles.firstIndex(where: { $0.frame.maxY > y }) ?? 0
        let item = row.items.indices.contains(index) ? row.items[index] : nil
        let neighbor = row.items.indices.contains(index + 1) ? row.items[index + 1].id : row.items.dropLast().last?.id
        input.model.record(position, item: item, neighbor: neighbor, index: index)
        guard scrollView.isDragging || scrollView.isDecelerating, pageTask == nil, input.model.query.isEmpty else {
            return
        }
        let visible = list.indexPathsForVisibleItems.sorted()
        guard let first = visible.first?.item, let last = visible.last?.item, keys.indices.contains(last) else {
            return
        }
        let folders = !row.folders.isEmpty
        let before = scrollView.panGestureRecognizer.velocity(in: list).y > 0
        let folderCount = keys.prefix(while: { $0.hasPrefix("d") }).count
        let shouldLoad =
            before
            ? first < 2
            : (folders && input.model.children.next != nil ? last >= folderCount - 2 : last >= keys.count - 2)
        if shouldLoad {
            let loadFolders = folders && (before || input.model.children.next != nil)
            pageTask = Task {
                await input.model.page(before: before, folders: loadFolders)
                pageTask = nil
            }
        }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { input.model.flush() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { input.model.flush() }
    }
    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt path: IndexPath
    ) -> CGSize {
        guard keys.indices.contains(path.item), let row = rows[keys[path.item]] else {
            return CGSize(width: width, height: 1)
        }
        return CGSize(
            width: width,
            height: row.geometry.map { $0.height + (row.date == nil ? 0 : 32) }
                ?? ((width - 10) / 2 + UIFont.preferredFont(forTextStyle: .headline).lineHeight * 2 + 8))
    }
    func end() {
        task?.cancel()
        pageTask?.cancel()
        input.model.flush()
    }
}

private struct AlbumRowView: View {
    let row: AlbumRow
    let input: AlbumCollection
    let width: CGFloat
    let scale: CGFloat
    @ViewBuilder var body: some View {
        if !row.folders.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                ForEach(row.folders) { folder in
                    Button {
                        self.input.openFolder(folder)
                    } label: {
                        DirectoryCard(
                            folder: folder, images: self.input.images, connection: self.input.model.api.connection)
                    }.buttonStyle(.plain).accessibilityIdentifier("folder.\(folder.id)")
                }
                if row.folders.count == 1 { Color.clear.frame(maxWidth: .infinity) }
            }
        } else if let geometry = row.geometry {
            VStack(spacing: 0) {
                if let date = row.date {
                    Text(date).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 4).background(
                        .thinMaterial, in: Capsule()
                    ).frame(height: 32)
                }
                ZStack(alignment: .topLeading) {
                    ForEach(Array(row.items.enumerated()), id: \.element.id) { index, item in
                        let tile = geometry.tiles[index]
                        let shape = UnevenRoundedRectangle(
                            topLeadingRadius: tile.topLeft, bottomLeadingRadius: tile.bottomLeft,
                            bottomTrailingRadius: tile.bottomRight, topTrailingRadius: tile.topRight)
                        Button {
                            self.input.openMedia(item)
                        } label: {
                            Color.clear
                                .frame(width: tile.frame.width, height: tile.frame.height)
                                .overlay {
                                    AssetImage(
                                        asset: .media(item), fallbackID: nil,
                                        pixels: Int(max(tile.frame.width, tile.frame.height) * self.scale),
                                        images: self.input.images, connection: self.input.model.api.connection
                                    )
                                    .frame(width: tile.frame.width, height: tile.frame.height)
                                    .clipped()
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    if item.kind == .video {
                                        Text(
                                            Duration.seconds(Double(item.durationMS ?? 0) / 1000).formatted(
                                                .time(pattern: .minuteSecond))
                                        ).font(.caption2.bold()).foregroundStyle(.white).padding(3).background(
                                            .black.opacity(0.65), in: Capsule()
                                        ).padding(3)
                                    }
                                }
                                .clipShape(shape)
                                .contentShape(shape)
                        }.buttonStyle(.plain)
                            .frame(width: tile.frame.width, height: tile.frame.height)
                            .contentShape(shape)
                            .accessibilityLabel(item.name).accessibilityIdentifier("media.\(item.id)")
                            .position(x: tile.frame.midX, y: tile.frame.midY)
                    }
                }.frame(width: self.width, height: geometry.height, alignment: .topLeading)
            }
        }
    }

}

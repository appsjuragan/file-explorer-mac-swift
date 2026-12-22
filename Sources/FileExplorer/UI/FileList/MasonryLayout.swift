import AppKit

/// `MasonryGeometry` as a collection view layout.
@MainActor
final class MasonryLayout: NSCollectionViewLayout {
    /// Height ÷ width of every item, per section. Asked for on each layout pass.
    var ratios: () -> [[CGFloat]] = { [] }
    var style = GridStyle.make(for: .gallery)
    var headerHeight: CGFloat = 0
    private(set) var geometry: MasonryGeometry?
    private var preparedWidth: CGFloat = 0

    /// The visible width. The collection view itself stays wide for a moment when the window shrinks.
    private var availableWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        preparedWidth = availableWidth
        geometry = MasonryGeometry(ratios: ratios(), width: preparedWidth, minColumnWidth: style.cell.width,
                                   gap: style.columnGap, inset: style.inset, headerHeight: headerHeight)
    }

    override var collectionViewContentSize: NSSize { NSSize(width: preparedWidth, height: geometry?.height ?? 0) }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { availableWidth != preparedWidth }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard let geometry else { return [] }
        var visible: [NSCollectionViewLayoutAttributes] = []
        for section in geometry.frames.indices {
            if headerHeight > 0 && geometry.headers[section].intersects(rect),
               let header = layoutAttributesForSupplementaryView(ofKind: NSCollectionView.elementKindSectionHeader,
                                                                 at: IndexPath(item: 0, section: section)) {
                visible.append(header)
            }
            for (item, frame) in geometry.frames[section].enumerated() where frame.intersects(rect) {
                if let attributes = layoutAttributesForItem(at: IndexPath(item: item, section: section)) { visible.append(attributes) }
            }
        }
        return visible
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let geometry, geometry.frames.indices.contains(indexPath.section),
              geometry.frames[indexPath.section].indices.contains(indexPath.item) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = geometry.frames[indexPath.section][indexPath.item]
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: NSCollectionView.SupplementaryElementKind,
                                                       at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard headerHeight > 0, let geometry, geometry.headers.indices.contains(indexPath.section) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forSupplementaryViewOfKind: elementKind, with: indexPath)
        attributes.frame = geometry.headers[indexPath.section]
        return attributes
    }
}

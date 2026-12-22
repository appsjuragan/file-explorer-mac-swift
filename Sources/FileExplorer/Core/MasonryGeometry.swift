import Foundation

/// Frames for the Gallery: equal-width columns, each picture as tall as its shape needs, the
/// next one always placed in the shortest column. Pure geometry, y grows downwards.
struct MasonryGeometry {
    /// Pictures outside these shapes (height ÷ width) are cropped, so a panorama or a long
    /// screenshot doesn't shrink to a line or fill the window.
    private static let ratioRange: ClosedRange<CGFloat> = 0.4...2

    private(set) var frames: [[CGRect]] = []
    private(set) var headers: [CGRect] = []
    private(set) var height: CGFloat = 0

    /// `ratios`: height ÷ width of every item, per section.
    init(ratios: [[CGFloat]], width: CGFloat, minColumnWidth: CGFloat, gap: CGFloat, inset: CGFloat, headerHeight: CGFloat) {
        let available = max(1, width - 2 * inset)
        let columnCount = max(1, Int((available + gap) / (minColumnWidth + gap)))
        let columnWidth = (available - gap * CGFloat(columnCount - 1)) / CGFloat(columnCount)
        var top: CGFloat = 0
        for section in ratios {
            headers.append(CGRect(x: 0, y: top, width: width, height: headerHeight))
            var bottoms = [CGFloat](repeating: top + headerHeight + inset, count: columnCount)
            frames.append(section.map { ratio in
                var column = 0
                for other in 1..<columnCount where bottoms[other] < bottoms[column] { column = other }
                let height = (columnWidth * min(max(ratio, Self.ratioRange.lowerBound), Self.ratioRange.upperBound)).rounded()
                defer { bottoms[column] += height + gap }
                return CGRect(x: inset + CGFloat(column) * (columnWidth + gap), y: bottoms[column], width: columnWidth, height: height)
            })
            top = (bottoms.max() ?? top) - (section.isEmpty ? 0 : gap) + inset
        }
        height = top
    }

    /// The nearest item above or below in the same column, across sections.
    func verticalNeighbor(section: Int, item: Int, below: Bool) -> (section: Int, item: Int)? {
        let origin = frames[section][item]
        var nearest: (section: Int, item: Int)?
        var nearestDistance = CGFloat.infinity
        for (s, sectionFrames) in frames.enumerated() {
            for (i, frame) in sectionFrames.enumerated() where frame.minX == origin.minX {
                let distance = below ? frame.minY - origin.minY : origin.minY - frame.minY
                if distance > 0 && distance < nearestDistance { (nearest, nearestDistance) = ((s, i), distance) }
            }
        }
        return nearest
    }
}

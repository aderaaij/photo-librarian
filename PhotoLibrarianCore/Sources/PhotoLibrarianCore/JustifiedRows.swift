import Foundation

/// Pictures in rows that each fill the width exactly, every picture its own shape — the way
/// Flickr and Google Photos lay out a day.
///
/// A row takes pictures until it would be no taller than the height asked for, then ends
/// with whichever picture leaves it closer to that height. The last row isn't stretched:
/// it keeps the height asked for, and stops short of the edge.
public enum JustifiedRows {
    public struct Row: Hashable, Sendable {
        /// Which pictures, by their place in the list.
        public let range: Range<Int>
        public let height: Double
    }

    /// `aspects` are width over height. One that isn't a usable number counts as square.
    public static func rows(aspects: [Double], width: Double, height target: Double, spacing: Double) -> [Row] {
        guard width > 0, target > 0, !aspects.isEmpty else { return [] }
        func aspect(_ index: Int) -> Double {
            let aspect = aspects[index]
            return aspect.isFinite && aspect > 0 ? aspect : 1
        }
        /// How tall `count` pictures, `sum` wide in all at a height of 1, are when they fill the width.
        func height(_ count: Int, _ sum: Double) -> Double {
            (width - spacing * Double(count - 1)) / sum
        }

        var rows: [Row] = []
        var start = 0
        var sum = 0.0
        var index = 0
        while index < aspects.count {
            sum += aspect(index)
            let count = index - start + 1
            let filled = height(count, sum)
            if filled <= target {
                let without = count > 1 ? height(count - 1, sum - aspect(index)) : .infinity
                if without - target < target - filled {
                    rows.append(Row(range: start..<index, height: without))
                    start = index
                    sum = 0
                    continue
                }
                rows.append(Row(range: start..<(index + 1), height: filled))
                start = index + 1
                sum = 0
            }
            index += 1
        }
        if start < aspects.count {
            rows.append(Row(range: start..<aspects.count, height: target))
        }
        return rows
    }
}

import Foundation

/// The arrow keys' up and down in a grid of sections: to the picture above or below, in
/// rows whose pictures are each their own width (`JustifiedRows`) or a grid of squares.
/// Left and right are simpler — the picture before or after, in the grid's order — and
/// aren't here.
public enum GridMove {
    /// One row of a section: which pictures, by their place in the section, and how wide each is.
    public struct Row: Sendable, Hashable {
        public let range: Range<Int>
        public let widths: [Double]

        public init(range: Range<Int>, widths: [Double]) {
            self.range = range
            self.widths = widths
        }
    }

    /// A picture, by its section and its place in that section.
    public struct Place: Sendable, Hashable {
        public let section: Int
        public let index: Int

        public init(section: Int, index: Int) {
            self.section = section
            self.index = index
        }
    }

    /// The picture in the row above `place` (`up`) or below it — the previous section's last
    /// row, or the next one's first — whose middle is nearest `place`'s. Nil from the top row
    /// going up, or the bottom one going down.
    ///
    /// `rows` lays out a section; it's asked only for the sections it takes.
    public static func vertical(
        from place: Place, up: Bool, sectionCount: Int, spacing: Double, rows: (Int) -> [Row]
    ) -> Place? {
        let own = rows(place.section)
        guard let at = own.firstIndex(where: { $0.range.contains(place.index) }) else { return nil }
        let x = middle(of: place.index, in: own[at], spacing: spacing)

        var section = place.section
        var target: Row?
        let next = up ? at - 1 : at + 1
        if own.indices.contains(next) {
            target = own[next]
        } else {
            var other = section + (up ? -1 : 1)
            while (0..<sectionCount).contains(other) {
                let theirs = rows(other)
                if let row = up ? theirs.last : theirs.first {
                    section = other
                    target = row
                    break
                }
                other += up ? -1 : 1
            }
        }
        guard let target else { return nil }
        let nearest = target.range.min { a, b in
            abs(middle(of: a, in: target, spacing: spacing) - x) < abs(middle(of: b, in: target, spacing: spacing) - x)
        }
        return nearest.map { Place(section: section, index: $0) }
    }

    /// Rows of equal squares, `columns` to a row, for `count` pictures.
    public static func squares(count: Int, columns: Int) -> [Row] {
        let columns = max(columns, 1)
        return stride(from: 0, to: count, by: columns).map { start in
            let range = start..<min(start + columns, count)
            return Row(range: range, widths: Array(repeating: 1, count: range.count))
        }
    }

    /// How many columns a grid of squares at least `minimum` wide makes of `width`: what
    /// SwiftUI's adaptive grid makes.
    public static func columns(width: Double, minimum: Double, spacing: Double) -> Int {
        guard minimum > 0 else { return 1 }
        return max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
    }

    private static func middle(of index: Int, in row: Row, spacing: Double) -> Double {
        let before = index - row.range.lowerBound
        return row.widths[..<before].reduce(0, +) + Double(before) * spacing + row.widths[before] / 2
    }
}

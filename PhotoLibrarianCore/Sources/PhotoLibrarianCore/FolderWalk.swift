import Foundation

/// Every folder under one, a listing at a time: the folder itself first, then each folder in
/// it and everything beneath that — a folder tree read top to bottom, in the Finder's name
/// order or newest first (`FolderOrder`).
///
/// It's pulled, not pushed. A folder is listed only when the next one is asked for, so
/// whoever stops asking stops the walk, and a cancelled task stops it at the next folder.
/// Each folder is a `FolderContents`: the same skip rules, the same pairing — a RAW and its
/// JPEG pair within a folder, never across two. Walking a network share lists a few hundred
/// files a second, so a whole archive takes minutes: show what's arrived as it arrives.
public struct FolderWalk: AsyncSequence, Sendable {
    public enum Entry: Sendable {
        case folder(FolderContents)
        /// A folder beneath the start that couldn't be read. The walk goes on without it.
        case unreadable(URL)
    }

    public let root: URL
    public let order: FolderOrder

    public init(_ root: URL, order: FolderOrder = .byName) {
        self.root = root
        self.order = order
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(root: root, order: order)
    }

    public struct Iterator: AsyncIteratorProtocol, Sendable {
        let root: URL
        let order: FolderOrder
        /// Folders still to list. A stack: the next one is last.
        private(set) var pending: [URL]
        /// How many folders have been listed so far.
        private(set) var listed = 0

        init(root: URL, order: FolderOrder) {
            self.root = root
            self.order = order
            pending = [root]
        }

        /// Throws when the starting folder can't be read, and `CancellationError` once the
        /// task is cancelled.
        public mutating func next() async throws -> Entry? {
            guard let folder = pending.popLast() else { return nil }
            try Task.checkCancellation()
            listed += 1
            do {
                let contents = try await FolderContents.read(folder)
                pending.append(contentsOf: order.sorted(contents.subfolders).reversed())
                return .folder(contents)
            } catch where listed > 1 {
                return .unreadable(folder)
            }
        }
    }
}

/// Which way to go through the folders in a folder.
public enum FolderOrder: Sendable {
    /// The Finder's name order, `2` before `10`: the sidebar's tree.
    case byName
    /// Newest first, for an archive filed by date: the folders whose names start with a digit
    /// (`2026`, `09`, `2026-09-25`) highest first, then the rest (`film`), also last name
    /// first. Roll and folder numbers count up too.
    case newestFirst

    public func sorted(_ folders: [URL]) -> [URL] {
        switch self {
        case .byName:
            folders.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        case .newestFirst:
            folders.sorted { a, b in
                let (x, y) = (a.lastPathComponent, b.lastPathComponent)
                let (xDated, yDated) = (x.first?.isASCIIDigit == true, y.first?.isASCIIDigit == true)
                if xDated != yDated { return xDated }
                return x.localizedStandardCompare(y) == .orderedDescending
            }
        }
    }
}

import Foundation

/// Every folder under one, a listing at a time: the folder itself first, then each folder in
/// it and everything beneath that, in the Finder's name order — a folder tree read top to
/// bottom.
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

    public init(_ root: URL) {
        self.root = root
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(root: root)
    }

    public struct Iterator: AsyncIteratorProtocol, Sendable {
        let root: URL
        /// Folders still to list. A stack: the next one is last.
        private(set) var pending: [URL]
        /// How many folders have been listed so far.
        private(set) var listed = 0

        init(root: URL) {
            self.root = root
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
                pending.append(contentsOf: contents.subfolders.reversed())
                return .folder(contents)
            } catch where listed > 1 {
                return .unreadable(folder)
            }
        }
    }
}

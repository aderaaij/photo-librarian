import Foundation

/// Whether an asset can leave the Photos library without anything being lost: for the
/// phone, what `CardSafety` is for a card.
///
/// Strict on purpose. The photo or video itself — for a RAW pair, the RAW — must be
/// imported, and every copy there is must be verified at the backup, still at both paths,
/// and the size Photos has for it. What was deliberately left out — a Live Photo's movie,
/// the HEIC a RAW pair's app rendered — comes back as `leftOut`, for the user to accept
/// losing, or not.
public enum PhotosRemoval {
    public enum Verdict: Sendable, Hashable {
        case safe
        case notImported
        /// An original nothing can stand in for has no copy: the photo, or a pair's RAW.
        case missing(PhotosResource.Kind)
        /// Everything imported is safe, but these parts weren't imported: removing it loses
        /// them.
        case leftOut(Set<PhotosResource.Kind>)
        /// It has an original of a kind this app doesn't copy.
        case unrecognised
        /// The archived copy isn't the size Photos says this original is.
        case differs(PhotosResource.Kind)
        /// Copied without a backup.
        case noBackup
        case waitingForBackup
        /// A copy isn't at this path, or isn't the size it was.
        case fileGone(String)
    }

    /// An asset to check.
    public struct Candidate: Sendable, Hashable {
        public let id: String
        /// Every original the asset has, whether or not it was picked.
        public let originals: Set<PhotosResource.Kind>
        /// Whether it also has originals of a kind nothing copies.
        public let hasUnrecognised: Bool
        public let archived: [PhotosArchivedFile]
        /// The size Photos gives each original, where it knows.
        public let sizes: [PhotosResource.Kind: Int64]
        /// Which originals are RAW files.
        public let rawKinds: Set<PhotosResource.Kind>

        public init(
            id: String, originals: Set<PhotosResource.Kind>, hasUnrecognised: Bool,
            archived: [PhotosArchivedFile], sizes: [PhotosResource.Kind: Int64] = [:],
            rawKinds: Set<PhotosResource.Kind> = []
        ) {
            self.id = id
            self.originals = originals
            self.hasUnrecognised = hasUnrecognised
            self.archived = archived
            self.sizes = sizes
            self.rawKinds = rawKinds
        }

        /// The originals nothing can stand in for: a video, the photo — and of a RAW pair,
        /// the RAW, not the picture rendered from it.
        var required: Set<PhotosResource.Kind> {
            let stills = originals.filter(\.isStill)
            let raws = stills.intersection(rawKinds)
            let keep = !raws.isEmpty && raws.count < stills.count ? raws : stills
            return originals.subtracting([.liveMovie]).subtracting(stills).union(keep)
        }
    }

    /// What the import history says, before looking at the drives.
    public static func evaluate(_ candidate: Candidate) -> Verdict {
        guard !candidate.archived.isEmpty, !candidate.originals.isEmpty else {
            return candidate.hasUnrecognised && !candidate.archived.isEmpty ? .unrecognised : .notImported
        }
        let byKind = Dictionary(candidate.archived.map { ($0.kind, $0.file) }) { first, _ in first }
        for kind in candidate.required.sorted() where byKind[kind] == nil {
            return .missing(kind)
        }
        if candidate.hasUnrecognised { return .unrecognised }
        for kind in candidate.originals.sorted() {
            guard let file = byKind[kind] else { continue }
            // An empty copy is never the photo, and one that isn't Photos' size isn't either.
            if file.size == 0 || candidate.sizes[kind].map({ $0 != file.size }) == true { return .differs(kind) }
            if file.backupPath == nil { return .noBackup }
            if file.backupVerifiedAt == nil { return .waitingForBackup }
        }
        let leftOut = candidate.originals.subtracting(byKind.keys)
        return leftOut.isEmpty ? .safe : .leftOut(leftOut)
    }

    /// The history's answer, then every copy looked for where it should be, at its size.
    /// Off the main actor: an asleep NAS can take seconds to answer.
    @concurrent
    public static func check(_ candidates: [Candidate]) async -> [String: Verdict] {
        var verdicts: [String: Verdict] = [:]
        for candidate in candidates {
            var verdict = evaluate(candidate)
            if verdict.isRemovable {
                search: for archived in candidate.archived where candidate.originals.contains(archived.kind) {
                    for path in [archived.file.primaryPath, archived.file.backupPath].compactMap({ $0 })
                    where size(at: path) != archived.file.size {
                        verdict = .fileGone(path)
                        break search
                    }
                }
            }
            verdicts[candidate.id] = verdict
        }
        return verdicts
    }

    private static func size(at path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }
}

extension PhotosRemoval.Verdict {
    /// Safe, or safe once the user accepts losing what was left out.
    public var isRemovable: Bool {
        switch self {
        case .safe, .leftOut: true
        default: false
        }
    }
}

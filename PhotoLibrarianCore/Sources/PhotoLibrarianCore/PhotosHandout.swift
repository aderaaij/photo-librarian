import Foundation
import UniformTypeIdentifiers

/// One file of an asset in the Photos library that could be handed over: an original, or what an
/// edit made in Photos left beside it.
public struct PhotosFile: Sendable, Hashable {
    public enum Version: Sendable, Hashable {
        case original(PhotosResource.Kind)
        /// The whole picture as it looks after an edit. Photos has one beside an edited video too,
        /// as its poster.
        case editedPhoto
        case editedVideo
    }

    public let version: Version
    /// What Photos calls it: `IMG_1234.HEIC`, or `FullSizeRender.heic` for what an edit made.
    public let filename: String
    /// What it is, which for an edit needn't be what the original was.
    public let type: UTType?
    /// Its size, when Photos knows it.
    public let size: Int64?

    public init(version: Version, filename: String, type: UTType?, size: Int64?) {
        self.version = version
        self.filename = filename
        self.type = type
        self.size = size
    }

    private var pathExtension: String { (filename as NSString).pathExtension }

    var isRaw: Bool { MediaKind.of(extension: pathExtension) == .raw }

    /// The extension that says what it is: its own name's, unless that says something else.
    var trueExtension: String {
        guard let type, pathExtension.isEmpty || UTType(filenameExtension: pathExtension) != type else { return pathExtension }
        return type.preferredFilenameExtension ?? pathExtension
    }
}

/// An asset, as far as handing it over needs to know it: its files, and whether it was edited.
public struct PhotosAssetFiles: Sendable, Hashable {
    /// The local identifier.
    public let id: String
    /// When it was taken: the copy's dates.
    public let created: Date?
    /// When it last changed, so an edit since is another photo to hand over.
    public let modified: Date?
    public let isVideo: Bool
    public let isEdited: Bool
    /// Where a clip plays slowly is kept as an edit, with no file made of it.
    public let isSlowMotion: Bool
    public let files: [PhotosFile]

    public init(
        id: String, created: Date?, modified: Date?, isVideo: Bool, isEdited: Bool, isSlowMotion: Bool = false, files: [PhotosFile]
    ) {
        self.id = id
        self.created = created
        self.modified = modified
        self.isVideo = isVideo
        self.isEdited = isEdited
        self.isSlowMotion = isSlowMotion
        self.files = files
    }

    /// The file that is what Photos shows, and the name its copy gets.
    ///
    /// The edited version when there is one, and otherwise the original: of a RAW pair the picture
    /// that was made from the RAW, of a Live Photo the still. The name is the asset's own, with
    /// another extension only when an edit made another kind of file: `FullSizeRender.jpeg` from
    /// `IMG_0012.PNG` is `IMG_0012.jpeg`.
    ///
    /// An edit whose file isn't there is refused rather than the original handed over in its place:
    /// it may have been cropped for a reason. A slow-motion clip is the exception, its original.
    func shown() throws(HandoutError) -> (file: PhotosFile, name: String) {
        func original(_ kind: PhotosResource.Kind) -> PhotosFile? { files.first { $0.version == .original(kind) } }
        let stills = [original(.photo), original(.alternatePhoto)].compactMap { $0 }
        let own = isVideo ? original(.video) : stills.first { !$0.isRaw } ?? stills.first
        guard let own else { throw .noFile(name: files.first?.filename ?? "The photo") }
        guard isEdited else { return (own, own.filename) }
        guard let edited = files.first(where: { $0.version == (isVideo ? .editedVideo : .editedPhoto) }) else {
            if isVideo, isSlowMotion { return (own, own.filename) }
            throw .notRendered(name: own.filename)
        }
        let name = own.filename as NSString
        if let type = edited.type, UTType(filenameExtension: name.pathExtension) == type { return (edited, own.filename) }
        return (edited, "\(name.deletingPathExtension).\(edited.trueExtension)")
    }
}

/// Where the bytes of an asset's file come from. The app reads them through PhotoKit, which Core
/// can't use.
public protocol PhotosFileReader: Sendable {
    /// Hands over the file's bytes, in order, downloading it from iCloud when that's the only
    /// place it is. Throws `CancellationError` once it's cancelled.
    ///
    /// `name` is what the copy will be called, to say what's being downloaded.
    func read(
        _ file: PhotosFile, of assetID: String, name: String, into write: @escaping @Sendable (Data) throws -> Void
    ) async throws
}

/// A photo in the Photos library on its way out (`Handout`): which file, and what reads it.
struct PhotosOriginal: Sendable, Hashable {
    let asset: PhotosAssetFiles
    let file: PhotosFile
    let name: String
    let reader: any PhotosFileReader

    static func == (a: Self, b: Self) -> Bool { a.asset == b.asset && a.file == b.file }
    func hash(into hasher: inout Hasher) { hasher.combine(asset) }

    /// Reads it into a hidden file in `folder`, whole and checked, and lets `place` name it. Nothing
    /// is left there when any of that fails, or it's cancelled.
    func copy<Result>(
        staging folder: URL, _ place: (VerifiedCopier.Incoming, _ dates: [FileAttributeKey: Any]) throws -> Result
    ) async throws -> Result {
        let incoming = try VerifiedCopier.Incoming(name: name, staging: folder)
        defer { incoming.discard() }
        try await reader.read(file, of: asset.id, name: name) { try incoming.write($0) }
        try Task.checkCancellation()
        let (_, size) = try incoming.finish()
        // PhotoKit can end without an error and without every byte.
        if size == 0 || file.size.map({ $0 != size }) == true {
            throw PhotosImportError.incomplete(name, received: size, expected: file.size)
        }
        return try place(incoming, asset.created.map { [.modificationDate: $0, .creationDate: $0] } ?? [:])
    }
}

extension Handout {
    /// What Photos shows for an asset. Throws when there's no file of that.
    public init(_ asset: PhotosAssetFiles, reader: any PhotosFileReader) throws(HandoutError) {
        let (file, name) = try asset.shown()
        let kind = MediaKind.of(extension: (name as NSString).pathExtension) ?? (asset.isVideo ? .video : .image)
        self.init(name: name, kind: kind, size: file.size, source: .photos(PhotosOriginal(asset: asset, file: file, name: name, reader: reader)))
    }
}

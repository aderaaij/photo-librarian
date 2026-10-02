import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What an export says about the file it was made from.
///
/// Lightroom writes it into every export with metadata set to "All Metadata":
/// `crs:RawFileName` names the file it edited (`DSCF7242.RAF`), `xmpMM:OriginalDocumentID`
/// is Adobe's id for that file's content, and the EXIF capture time and camera carry over.
/// Camera Raw and Photoshop write the same. "All Except Camera Raw Info" leaves the name
/// out, and then nothing here can tell an export from a photo.
///
/// It survives AirDrop and iCloud: Photos keeps an imported file as it was.
public struct ExportSource: Sendable, Hashable, Codable {
    /// The file it was made from, e.g. `DSCF7242.RAF`.
    public var fileName: String
    /// When the source was taken, as the export's EXIF has it.
    public var capture: CaptureTime?
    public var cameraModel: String?
    public var cameraSerial: String?
    /// Adobe's id for the source's content.
    public var documentID: String?
    /// What made it, e.g. `Adobe Photoshop Lightroom Classic 15.5.1 (Macintosh)`.
    public var software: String?
    /// The export's own id (`xmpMM:DocumentID`), which an export made from it names as
    /// what it was derived from.
    public var exportDocumentID: String?
    /// The id of what it was made from (`xmpMM:DerivedFrom`): the source's for an export
    /// from Lightroom Classic, another export's for one edited again in Lightroom mobile.
    public var derivedFromDocumentID: String?

    public init(
        fileName: String, capture: CaptureTime? = nil, cameraModel: String? = nil, cameraSerial: String? = nil,
        documentID: String? = nil, software: String? = nil, exportDocumentID: String? = nil,
        derivedFromDocumentID: String? = nil
    ) {
        self.fileName = fileName
        self.capture = capture
        self.cameraModel = cameraModel
        self.cameraSerial = cameraSerial
        self.documentID = documentID
        self.software = software
        self.exportDocumentID = exportDocumentID
        self.derivedFromDocumentID = derivedFromDocumentID
    }

    /// Reads it from a file; nil when the file names no source.
    public static func read(_ url: URL, type: UTType? = nil) -> ExportSource? {
        MetadataReader.imageSource(url, type: type).flatMap { image in
            read(image) { try? FileHandle(forReadingFrom: url).read(upToCount: headBytes) }
        }
    }

    /// The same, from the start of a file: the headers are in the first few tens of KB.
    public static func read(_ data: Data, type: UTType? = nil) -> ExportSource? {
        MetadataReader.imageSource(data, type: type).flatMap { image in read(image) { data } }
    }

    /// How much of a file holds a JPEG's headers.
    static let headBytes = 1 << 20

    /// `head` gives the start of the file, read only when ImageIO's metadata names no
    /// source: a JPEG can carry more than one XMP packet, and ImageIO reads only the last.
    /// An export edited again in Lightroom mobile and saved to the camera roll has
    /// Lightroom's packet first and iOS's own after it.
    static func read(_ image: CGImageSource, head: () -> Data?) -> ExportSource? {
        var packets = [CGImageSourceCopyMetadataAtIndex(image, 0, nil)].compactMap { $0 }
        if packets.first.flatMap(sourceName) == nil {
            packets = head().map(xmpPackets) ?? []
        }
        guard let metadata = packets.first(where: { sourceName($0) != nil }), let name = sourceName(metadata) else {
            return nil
        }
        let photo = MetadataReader.read(image)
        return ExportSource(
            fileName: name,
            capture: photo.capture,
            cameraModel: photo.cameraModel,
            cameraSerial: string(metadata, "aux:SerialNumber"),
            documentID: documentID(metadata),
            software: string(metadata, "xmp:CreatorTool"),
            exportDocumentID: string(metadata, "xmpMM:DocumentID"),
            derivedFromDocumentID: string(metadata, "xmpMM:DerivedFrom.stRef:documentID")
        )
    }

    /// The file a packet names as its source, as a name: it's looked for in a folder.
    static func sourceName(_ metadata: CGImageMetadata) -> String? {
        let named = string(metadata, "crs:RawFileName") ?? string(metadata, "xmpMM:PreservedFileName")
        guard let name = named.map({ ($0 as NSString).lastPathComponent }),
              !name.isEmpty, name != ".", name != "..", !name.contains(":")
        else { return nil }
        return name
    }

    /// Every standard XMP packet in a JPEG's headers, in order. Nothing for anything else.
    static func xmpPackets(in jpeg: Data) -> [CGImageMetadata] {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return [] }
        let signature = Array("http://ns.adobe.com/xap/1.0/\0".utf8)
        var packets: [CGImageMetadata] = []
        var offset = 2
        // Segment by segment, up to the image data.
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF {
            let marker = bytes[offset + 1]
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2, offset + 2 + length <= bytes.count else { break }
            let payload = (offset + 4)..<(offset + 2 + length)
            if marker == 0xE1, payload.count > signature.count,
               Array(bytes[payload.prefix(signature.count)]) == signature {
                let xmp = Data(bytes[(payload.lowerBound + signature.count)..<payload.upperBound])
                if let metadata = CGImageMetadataCreateFromXMPData(xmp as CFData) { packets.append(metadata) }
            }
            offset += 2 + length
        }
        return packets
    }

    /// Adobe's id for a file's content, from its own metadata: in an export, the source's;
    /// in a file Lightroom wrote metadata into, its own.
    static func documentID(_ metadata: CGImageMetadata) -> String? {
        string(metadata, "xmpMM:OriginalDocumentID")
    }

    static func string(_ metadata: CGImageMetadata, _ path: String) -> String? {
        guard let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, path as CFString) as String? else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// An export's source, found in the archive.
public struct ExportMatch: Sendable, Hashable {
    public var source: ExportSource
    /// Every copy found, the first root's first.
    public var paths: [String]

    /// The source's name as found: the one the export names, or the panorama or HDR merge
    /// beside it that it was really made from.
    public var fileName: String {
        paths.first.map { URL(filePath: $0).lastPathComponent } ?? source.fileName
    }

    public init(source: ExportSource, paths: [String]) {
        self.source = source
        self.paths = paths
    }
}

/// Finds the photo an export was made from.
///
/// Two places to look, both cheap: the folder the export's capture day files to under each
/// root — where a camera import put the source, and where Lightroom's own imports put
/// it — and wherever the import history has a file of that name, for anything filed
/// another way. Never a walk.
///
/// A copy counts only when nothing in it disagrees: the same Adobe id when both files carry
/// one, else the same capture time to the second. A name in the folder of the right day
/// that can't be read (a RAW ImageIO doesn't know) counts; a name alone elsewhere doesn't.
/// A file the export's own size is the export itself, not its source.
public enum ExportMatcher {
    public static func locate(
        _ source: ExportSource,
        exportSize: Int64?,
        in roots: [Destination],
        store: LibraryStore?
    ) -> ExportMatch? {
        var paths: [String] = []
        func consider(_ url: URL, acceptUnknown: Bool) {
            let path = url.path(percentEncoded: false)
            guard !paths.contains(path) else { return }
            switch compare(url, with: source, exportSize: exportSize) {
            case .agrees: paths.append(path)
            case .unknown where acceptUnknown: paths.append(path)
            default: break
            }
        }
        if let capture = source.capture {
            let values = TemplateValues(date: capture, camera: source.cameraModel)
            for root in roots {
                consider(root.folder(for: values).appending(path: source.fileName, directoryHint: .notDirectory), acceptUnknown: true)
            }
        }
        let known = (try? store?.importedFiles(named: source.fileName)) ?? []
        for file in known {
            for path in [file.primaryPath, file.backupPath].compactMap({ $0 }) {
                consider(URL(filePath: path), acceptUnknown: false)
            }
        }
        if paths.isEmpty, let capture = source.capture {
            // A panorama or HDR merge names its first frame, `DSCF1956.RAF`, and carries its
            // own capture time and id: it's beside that frame, as `DSCF1956-Pano.dng`.
            let values = TemplateValues(date: capture, camera: source.cameraModel)
            for root in roots {
                for merge in merges(of: source.fileName, in: root.folder(for: values)) {
                    consider(merge, acceptUnknown: false)
                }
            }
            // Several merges of one frame can share a capture time: the first that agrees.
            if let first = paths.first.map({ URL(filePath: $0).lastPathComponent }) {
                paths = paths.filter { URL(filePath: $0).lastPathComponent == first }
            }
        }
        return paths.isEmpty ? nil : ExportMatch(source: source, paths: paths)
    }

    /// What Lightroom made from a file by merging or enhancing it, beside it: `DSCF1956-Pano.dng`,
    /// `DSCF1956-HDR.dng`, `DSCF1956-Enhanced-NR.dng`. One listing of the folder.
    static func merges(of fileName: String, in folder: URL) -> [URL] {
        let prefix = ((fileName as NSString).deletingPathExtension + "-").lowercased()
        let kinds: Set<String> = ["dng", "tif", "tiff", "psd", "psb"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names
            .filter { $0.lowercased().hasPrefix(prefix) && kinds.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
            .map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    enum Agreement {
        case agrees
        /// Nothing in the file to compare.
        case unknown
        /// Not there, the export itself, or something in it differs.
        case disagrees
    }

    static func compare(_ candidate: URL, with source: ExportSource, exportSize: Int64?) -> Agreement {
        let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { return .disagrees }
        if let exportSize, let size = values?.fileSize, Int64(size) == exportSize { return .disagrees }
        let type = UTType(filenameExtension: candidate.pathExtension)
        guard let image = MetadataReader.imageSource(candidate, type: type) else { return .unknown }
        if let mine = source.documentID,
           let theirs = CGImageSourceCopyMetadataAtIndex(image, 0, nil).flatMap(ExportSource.documentID) {
            return mine == theirs ? .agrees : .disagrees
        }
        if let mine = source.capture, let theirs = MetadataReader.read(image).capture {
            // The clocks' digits; where each date was read from doesn't matter.
            return mine.description == theirs.description ? .agrees : .disagrees
        }
        return .unknown
    }
}

/// How exports in iCloud Photos relate: which exports each original in the archive has, and
/// which export an export edited again — in Lightroom mobile, saved to the camera roll — was
/// made from.
public struct ExportFamily: Sendable, Equatable {
    /// By an export's asset id: the export it was made from, when that's one too.
    public private(set) var parents: [String: String] = [:]
    /// By an export's asset id: the exports made from it.
    public private(set) var children: [String: [String]] = [:]
    /// By an original's path (`key(_:)`): the exports made from it, first-generation ones
    /// first.
    private var byOriginal: [String: [String]] = [:]

    public init() {}

    public init(_ exports: [String: PhotosExportRecord]) {
        var byDocument: [String: String] = [:]
        for (id, export) in exports {
            if let document = export.exportDocumentID { byDocument[document] = id }
        }
        for (id, export) in exports {
            guard let derived = export.derivedFromDocumentID, let parent = byDocument[derived], parent != id else { continue }
            parents[id] = parent
            children[parent, default: []].append(id)
        }
        let name = { (id: String) in exports[id]?.fileName ?? id }
        children = children.mapValues { $0.sorted { name($0) < name($1) } }
        for (id, export) in exports {
            for path in Set(export.sourcePaths.map(Self.key)) { byOriginal[path, default: []].append(id) }
        }
        byOriginal = byOriginal.mapValues { ids in
            ids.sorted { (parents[$0] == nil ? 0 : 1, name($0)) < (parents[$1] == nil ? 0 : 1, name($1)) }
        }
    }

    /// The exports made from the file at `url`.
    public func exports(ofFile url: URL) -> [String] {
        byOriginal[Self.key(url.path(percentEncoded: false))] ?? []
    }

    /// A path as the index keys it: without case, and with `/private/tmp` and `/private/var`
    /// the same as `/tmp` and `/var`, which a folder listing resolves them to. Nothing is
    /// looked up on disk: a sleeping NAS would hold it up.
    static func key(_ path: String) -> String {
        var path = path.lowercased()
        if path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") { path.removeFirst("/private".count) }
        return path
    }
}

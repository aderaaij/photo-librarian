import AppKit
import Observation
import PhotoLibrarianCore
import Synchronization
import UniformTypeIdentifiers

/// Hands photos to other apps: a drag out of a grid, and Copy. Always a copy, never the
/// original or its path (`Handout`).
///
/// A drag offers two things on one pasteboard item, and the app it's dropped on takes the one
/// it knows. **A promise** (Finder, Mail, Notes, Photos): the app is told where the photo was
/// dropped, and writes the copy there itself, which is also how a drop into the archive is
/// refused. **A file URL** (a browser's upload field, Slack, most editors): a copy in the
/// temporary folder, started when the drag does.
///
/// Any view can use it: `.dragsOut` on what shows a photo, and `copy` for its Copy.
@MainActor @Observable
final class PhotoHandout {
    struct Problem: Equatable {
        let title: String
        let message: String
    }

    /// Why a photo wasn't handed over, to say so. The panel under the menu bar icon shows it while it's up
    /// (`FinderView`), and otherwise the main window (`RootView`).
    var problem: Problem?
    /// The photo whose copy is taking its time, for Copy or after a drop.
    private(set) var waitingFor: String?
    /// What's on its way out of iCloud Photos.
    let downloads = PhotoDownloads()

    /// Where nothing may be dropped, asked as each drag starts.
    @ObservationIgnored var archiveRoots: @MainActor () -> ArchiveRoots = { ArchiveRoots([]) }
    /// The newest copies in the temporary folder: dragging a photo again, or copying what was
    /// just dragged, doesn't read it again.
    @ObservationIgnored private var recent: [(handout: Handout, copy: TemporaryCopy)] = []
    /// The drag under way. AppKit doesn't keep its source.
    @ObservationIgnored private var drag: PhotoDrag?
    /// Counts the times the button's gone down, and which of them began a drag or was refused one:
    /// a gesture goes on telling for as long as the pointer moves.
    @ObservationIgnored private var presses = 0
    @ObservationIgnored private var answeredPress: Int?
    @ObservationIgnored private var pressMonitor: Any?
    /// Counts the copies asked for, so only the last one lands on the pasteboard.
    @ObservationIgnored private var copies = 0
    /// What the last Copy waits for.
    @ObservationIgnored private var copying: TemporaryCopy?

    /// Above this a drag offers only the promise: every drag would otherwise put this much in the
    /// temporary folder, for the few apps that take only a file URL.
    static let largestForURL: Int64 = 500_000_000
    /// A picture's own bytes go on the pasteboard beside its file up to this size.
    nonisolated static let largestImageData: Int64 = 30_000_000

    init() {
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.presses += 1
            return event
        }
    }

    // MARK: Dragging

    /// A drag gesture moved: starts dragging the photo, once for each press. A photo that can't
    /// be handed over isn't dragged.
    func dragged(_ handout: () throws -> Handout, picture: CGImage?) {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDragged, presses != answeredPress,
              let view = event.window?.contentView
        else { return }
        let handed: Handout
        do {
            handed = try handout()
        } catch HandoutError.stillReading {
            // Asked again as the pointer moves on, and by then it's known.
            return
        } catch {
            answeredPress = presses
            return
        }
        answeredPress = presses
        begin(handed, picture: picture, from: view, event: event)
    }

    /// Starts dragging a photo from a view, for one that handles the mouse itself.
    func begin(_ handout: Handout, picture: CGImage?, from view: NSView, event: NSEvent) {
        let promise = promise(for: handout)
        let item = NSDraggingItem(pasteboardWriter: promise)
        let image = Self.dragImage(picture, kind: handout.kind)
        let point = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(
            NSRect(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2, width: image.size.width, height: image.size.height),
            contents: image
        )
        let drag = PhotoDrag(promise: promise, window: view.window) { [weak self] in self?.ended($0, operation: $1) }
        #if DEBUG
        // Never a real one from a script: it would follow the pointer, and drop where that is.
        if DebugDragOut.isRehearsing {
            DebugDragOut.rehearsed(handout)
            drag.letGo()
            return
        }
        #endif
        self.drag = drag
        view.beginDraggingSession(with: [item], event: event, source: drag)
    }

    /// What a drag puts on the pasteboard, with the temporary copy begun.
    func promise(for handout: Handout) -> PhotoPromise {
        // A video Photos doesn't know the size of may well be large.
        let size = handout.size ?? (handout.kind == .video ? .max : 0)
        let copy = size <= Self.largestForURL ? temporaryCopy(of: handout) : nil
        return PhotoPromise.make(handout, temporaryCopy: copy, archive: archiveRoots()) { [weak self] error in
            // Nobody gets this one, so nothing goes on downloading for it.
            if case HandoutError.archive = error, let copy, copy !== self?.copying { copy.cancel() }
            self?.report(error, copying: handout)
        }
    }

    private func ended(_ promise: PhotoPromise, operation: NSDragOperation) {
        drag = nil
        guard let handout = promise.handout, let copy = promise.temporaryCopy, copy.state != .there else { return }
        guard operation != [] else {
            // Dropped nowhere: what's still being read isn't needed, unless Copy waits for it.
            if copy !== copying {
                copy.cancel()
                recent.removeAll { $0.copy === copy }
            }
            return
        }
        Task {
            // The receiver asks for a promise as it takes the drop, or doesn't.
            try? await Task.sleep(for: .seconds(1))
            guard !promise.isTaken else { return }
            // It took the URL, and the file wasn't there yet.
            do {
                try await waiting(for: handout.name) { _ = try await copy.finished() }
            } catch {
                report(error, copying: handout)
                return
            }
            problem = Problem(
                title: "\(handout.name) Is Ready Now",
                message: "Its copy was still being made when it was dropped, so the app may not have got it. If it didn't, drag it there again."
            )
        }
    }

    // MARK: Copying

    /// Puts a copy of the photo on the pasteboard, once it's been made: a file to paste, and for
    /// a JPEG, HEIC or PNG the picture itself, for apps that paste pictures. Until then what was
    /// on the pasteboard stays, and if something else is copied meanwhile that wins.
    func copy(_ handout: () throws -> Handout, to pasteboard: NSPasteboard = .handout) {
        copies += 1
        let turn = copies
        let handed: Handout
        do {
            handed = try handout()
        } catch {
            problem = Problem(title: "Couldn't Copy the Photo", message: error.localizedDescription)
            return
        }
        let before = pasteboard.changeCount
        let copy = temporaryCopy(of: handed)
        copying = copy
        Task {
            do {
                let image = try await waiting(for: handed.name) {
                    try await copy.finished()
                    return await Self.imageData(at: copy.url)
                }
                guard turn == copies, pasteboard.changeCount == before else { return }
                let item = NSPasteboardItem()
                item.setString(copy.url.absoluteString, forType: .fileURL)
                if let image { item.setData(image.data, forType: image.type) }
                pasteboard.clearContents()
                pasteboard.writeObjects([item])
                Log.app.notice("Copied \(handed.name, privacy: .public) to the pasteboard, as a copy")
            } catch {
                report(error, copying: handed)
            }
        }
    }

    /// The file's own bytes, for a picture other apps paste.
    @concurrent
    nonisolated private static func imageData(at url: URL) async -> (type: NSPasteboard.PasteboardType, data: Data)? {
        guard let type = UTType(filenameExtension: url.pathExtension), [.jpeg, .heic, .png].contains(type),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestImageData,
              let data = try? Data(contentsOf: url)
        else { return nil }
        return (NSPasteboard.PasteboardType(type.identifier), data)
    }

    // MARK: Both

    private func temporaryCopy(of handout: Handout) -> TemporaryCopy {
        recent.removeAll { $0.copy.state == .failed }
        if let index = recent.firstIndex(where: { $0.handout == handout }) {
            if recent[index].copy.canReuse { return recent[index].copy }
            recent.remove(at: index)
        }
        let copy = handout.temporaryCopy()
        recent.append((handout, copy))
        if recent.count > 20 { recent.removeFirst() }
        return copy
    }

    /// Says what it's waiting for, once that's taken a moment.
    private func waiting<Result>(for name: String, _ work: () async throws -> Result) async rethrows -> Result {
        let notice = Task {
            try await Task.sleep(for: .milliseconds(700))
            waitingFor = name
        }
        defer {
            notice.cancel()
            waitingFor = nil
        }
        return try await work()
    }

    private func report(_ error: any Error, copying handout: Handout) {
        if error is CancellationError { return }
        Log.app.error("Couldn't hand over \(handout.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        let isArchive = if case HandoutError.archive = error { true } else { false }
        problem = Problem(
            title: isArchive ? "Couldn't Copy \(handout.name) There" : "Couldn't Copy \(handout.name)",
            message: error.localizedDescription
        )
    }

    /// The picture that follows the pointer: the thumbnail, no larger than a tile.
    private static func dragImage(_ picture: CGImage?, kind: MediaKind) -> NSImage {
        guard let picture, picture.width > 0, picture.height > 0 else {
            return NSWorkspace.shared.icon(for: kind == .video ? .movie : .image)
        }
        let scale = 160 / Double(max(picture.width, picture.height))
        return NSImage(cgImage: picture, size: NSSize(width: Double(picture.width) * scale, height: Double(picture.height) * scale))
    }
}

extension NSPasteboard {
    /// Where Copy puts a photo: the Mac's own pasteboard. A test instance has one to itself, since
    /// someone's using this one.
    @MainActor static var handout: NSPasteboard {
        #if DEBUG
        if DebugIsolation.isTestRun { return DebugDragOut.pasteboard }
        #endif
        return .general
    }
}

/// One drag: only ever a copy, whichever keys are held.
@MainActor
private final class PhotoDrag: NSObject, NSDraggingSource {
    private let promise: PhotoPromise
    private weak var window: NSWindow?
    private let ended: (PhotoPromise, NSDragOperation) -> Void

    init(promise: PhotoPromise, window: NSWindow?, ended: @escaping (PhotoPromise, NSDragOperation) -> Void) {
        self.promise = promise
        self.window = window
        self.ended = ended
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        letGo()
        ended(promise, operation)
    }

    /// Tells the window the button came up, far from anything: the drag took the real one, and
    /// the tile's gestures would go on waiting for it.
    func letGo() {
        guard let window, let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return }
        window.sendEvent(up)
    }
}

/// A photo on a dragging pasteboard: AppKit's file promise, and beside it the path of the copy in
/// the temporary folder.
///
/// The path is given at once, before the file is there. Asked for only when somebody reads it
/// (`.promised`) it's never asked for at all: `NSFilePromiseProvider` answers for its own types
/// and drops the rest. A drag takes longer than most copies, and the copier renames a file into
/// place, so what's at the path is whole or not there.
final class PhotoPromise: NSFilePromiseProvider {
    private(set) var handout: Handout?
    private(set) var temporaryCopy: TemporaryCopy?
    /// Kept here: a provider only holds its delegate weakly, and the drop can outlast the drag.
    private var writer: PhotoPromiseWriter?

    /// Whether the app it was dropped on asked for the promise.
    var isTaken: Bool { writer?.isTaken == true }

    @MainActor
    static func make(
        _ handout: Handout, temporaryCopy: TemporaryCopy?, archive: ArchiveRoots, failed: @escaping @MainActor (any Error) -> Void
    ) -> PhotoPromise {
        let writer = PhotoPromiseWriter(handout: handout, temporaryCopy: temporaryCopy, archive: archive, failed: failed)
        // The file's own type where it's known; a promise of anything that isn't data throws.
        let type = UTType(filenameExtension: (handout.name as NSString).pathExtension)
        let promise = PhotoPromise(fileType: type?.conforms(to: .data) == true ? type!.identifier : UTType.data.identifier, delegate: writer)
        promise.handout = handout
        promise.temporaryCopy = temporaryCopy
        promise.writer = writer
        return promise
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + (temporaryCopy == nil ? [] : [.fileURL])
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        type == .fileURL ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        guard type == .fileURL else { return super.pasteboardPropertyList(forType: type) }
        return (temporaryCopy?.url as NSURL?)?.pasteboardPropertyList(forType: .fileURL)
    }
}

/// Writes the copy where a promise was dropped.
final class PhotoPromiseWriter: NSObject, NSFilePromiseProviderDelegate {
    private let handout: Handout
    private let temporaryCopy: TemporaryCopy?
    private let archive: ArchiveRoots
    private let failed: @MainActor (any Error) -> Void
    private let queue = OperationQueue()
    private let taken = Mutex(false)

    var isTaken: Bool { taken.withLock { $0 } }

    init(handout: Handout, temporaryCopy: TemporaryCopy?, archive: ArchiveRoots, failed: @escaping @MainActor (any Error) -> Void) {
        self.handout = handout
        self.temporaryCopy = temporaryCopy
        self.archive = archive
        self.failed = failed
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        handout.name
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void
    ) {
        taken.withLock { $0 = true }
        // AppKit's block, called once, from wherever the copy ends.
        nonisolated(unsafe) let done = completionHandler
        Task { [handout, temporaryCopy, archive, failed] in
            do {
                let written = try await handout.write(to: url, refusing: archive, prepared: temporaryCopy)
                Log.app.notice("Dropped a copy of \(handout.name, privacy: .public) as \(written.path(percentEncoded: false), privacy: .public)")
                done(nil)
            } catch {
                done(error)
                await failed(error)
            }
        }
    }
}

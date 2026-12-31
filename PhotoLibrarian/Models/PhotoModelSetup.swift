import Foundation
import Observation
import PhotoLibrarianCore

/// The model that finds photos by a description, and getting it: how much of it is there, and the
/// download or copy under way (`PhotoModelInstaller`). One at a time, and only ever started by the
/// user: a button in Settings or under All Photos' search field, or `photolib model install`.
@MainActor @Observable
final class PhotoModelSetup {
    struct Busy: Error, LocalizedError {
        var errorDescription: String? { "The model is being put in place already. `photolib model` shows how far it's got." }
    }

    struct Unavailable: Error, LocalizedError {
        var errorDescription: String? { "This development build has nowhere to put a model: it needs -photoModelPath <folder>." }
    }

    /// Where the model goes: `PhotoModelFolder.defaultURL`, or `-photoModelPath <dir>` for one
    /// launch. A development build only has one, and only downloads one, when given it.
    let folder: PhotoModelFolder? = {
        let compiled: URL
        #if DEBUG
        guard let path = UserDefaults.standard.string(forKey: "photoModelPath") else { return nil }
        compiled = URL.temporaryDirectory.appending(path: "PhotoLibrarian-models", directoryHint: .isDirectory)
        return PhotoModelFolder(url: URL(filePath: path, directoryHint: .isDirectory), compiled: compiled)
        #else
        compiled = URL.cachesDirectory.appending(path: "\(Log.subsystem)/Models", directoryHint: .isDirectory)
        return PhotoModelFolder(url: PhotoModelFolder.defaultURL, compiled: compiled)
        #endif
    }()

    /// As the folder was when it was last looked at (`refresh`).
    private(set) var state = PhotoModelFolder.State.missing
    /// What a stopped download left, to go on from.
    private(set) var partialByteCount: Int64 = 0
    private(set) var isInstalling = false
    /// It's copied from a folder, not downloaded.
    private(set) var isCopying = false
    /// Nil until it's begun.
    private(set) var progress: PhotoModelInstaller.Progress?
    /// Why the last download failed; nil once another starts, or it was cancelled.
    private(set) var problem: String?
    /// Where an incomplete folder that was in the model's place was moved to.
    private(set) var setAside: URL?

    /// The model's all there. Called each time that's seen.
    @ObservationIgnored var onReady: @MainActor () -> Void = {}
    @ObservationIgnored private var task: Task<PhotoModelInstaller.Outcome, any Error>?

    init() { refresh() }

    /// How large it is.
    var size: String { (folder?.byteCount ?? 0).formatted(.byteCount(style: .file)) }

    /// Looks at the folder again: someone may have put the model there by hand. A question a file,
    /// on the Mac's own disk.
    func refresh() {
        guard let folder else { return }
        let state = folder.state
        if self.state != state { self.state = state }
        if !isInstalling, partialByteCount != folder.partialByteCount { partialByteCount = folder.partialByteCount }
        if state == .ready { onReady() }
    }

    /// Downloads it, or goes on with a download that was stopped. How it goes is shown.
    func download() {
        _ = try? install()
    }

    /// Downloads it, or copies it from `source`. The task ends when it's in place and in use, and
    /// throws when it isn't: `CancellationError` when it was stopped, here or in the window.
    func install(from source: URL? = nil) throws -> Task<PhotoModelInstaller.Outcome, any Error> {
        guard let folder else { throw Unavailable() }
        guard !isInstalling else { throw Busy() }
        isInstalling = true
        isCopying = source != nil
        problem = nil
        setAside = nil
        progress = nil
        let shown = ProgressThrottle<PhotoModelInstaller.Progress> { [weak self] progress in
            guard let self, self.isInstalling else { return }
            self.progress = progress
        }
        let task = Task {
            // It can take a while, and the Mac going to sleep would stop it.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading a model"
            )
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                isInstalling = false
                progress = nil
                refresh()
            }
            do {
                Log.library.notice("\(source == nil ? "Downloading" : "Copying", privacy: .public) the model for finding photos by a description")
                let outcome = try await PhotoModelInstaller(folder: folder, from: source).install { progress in
                    Task { @MainActor in shown.send(progress) }
                }
                if case .installed(let aside) = outcome { setAside = aside }
                Log.library.notice("The model is in place")
                return outcome
            } catch {
                if error is CancellationError || Task.isCancelled {
                    Log.library.notice("Getting the model was cancelled")
                    throw CancellationError()
                }
                // The window's Try Again downloads: a copy that failed is for who asked for it.
                if source == nil { problem = error.localizedDescription }
                Log.library.error("Couldn't get the model: \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
        self.task = task
        return task
    }

    /// What's come so far is kept, and the next go starts from there.
    func cancel() {
        task?.cancel()
    }

    /// The model, when all of it's there.
    var encoder: (any PhotoEncoder)? {
        guard let folder, state == .ready else { return nil }
        return SigLIP2Encoder(folder: folder)
    }
}

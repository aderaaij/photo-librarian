import Foundation
import Observation
import PhotoLibrarianCore

/// What's being read out of the Photos library to hand to another app, and taking a while:
/// downloading from iCloud, most often, though Photos doesn't say: it tells how far it is for a file
/// that's on this Mac too, and is done in milliseconds. The panel and the window show it, with a button to stop it.
@MainActor @Observable
final class PhotoDownloads {
    struct Download: Identifiable {
        let id: UUID
        let name: String
        /// Nil until Photos says.
        var fraction: Double?
        let cancel: @Sendable () -> Void
    }

    /// The ones worth showing, oldest first.
    private(set) var current: [Download] = []
    /// Begun, and not known yet to take any time.
    @ObservationIgnored private var quiet: [UUID: Download] = [:]

    fileprivate func began(_ download: Download) {
        quiet[download.id] = download
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if let download = quiet.removeValue(forKey: download.id) { current.append(download) }
        }
    }

    fileprivate func progressed(_ id: UUID, to fraction: Double) {
        // They can come out of order.
        if let known = quiet[id]?.fraction ?? current.first(where: { $0.id == id })?.fraction, fraction <= known { return }
        quiet[id]?.fraction = fraction
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        current[index].fraction = fraction
        #if DEBUG
        DebugFinder.downloaded(current[index].name, fraction)
        #endif
    }

    fileprivate func ended(_ id: UUID) {
        quiet[id] = nil
        current.removeAll { $0.id == id }
    }
}

/// Reads a photo out of the Photos library to hand it over (`Handout`), saying how far it is.
/// It only reads: a download goes into Photos' own storage, which is Photos caching.
struct PhotosHandoutReader: PhotosFileReader {
    let downloads: PhotoDownloads

    func read(
        _ file: PhotosFile, of assetID: String, name: String, into write: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let id = UUID()
        let downloads = downloads
        // Of its own, so that the button can stop it: whoever waits for it is told it was cancelled.
        let work = Task {
            try await PhotosLibraryReader().read(file, of: assetID, name: name, into: write) { fraction in
                Task { @MainActor in downloads.progressed(id, to: fraction) }
            }
        }
        await downloads.began(PhotoDownloads.Download(id: id, name: name) { work.cancel() })
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        await downloads.ended(id)
        try result.get()
    }
}

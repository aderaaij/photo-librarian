import Foundation
import PhotoLibrarianCore

/// The model that finds photos by a description: how it stands, and getting it.
extension CommandServer {
    private var photoModel: PhotoModelSetup { app.library.photoModel }

    func modelStatus() throws -> ModelStatusResult {
        guard let folder = photoModel.folder else { throw nowhereForAModel }
        photoModel.refresh()
        var state = "missing"
        var wrongFiles: [String]?
        switch photoModel.state {
        case .ready: state = "ready"
        case .missing: break
        case .incomplete(let files):
            state = "incomplete"
            wrongFiles = files
        }
        if photoModel.isInstalling { state = photoModel.isCopying ? "copying" : "downloading" }
        return ModelStatusResult(
            state: state,
            name: PhotoModelFolder.name,
            folder: folder.url.folderKey,
            source: PhotoModelFolder.source.absoluteString,
            bytes: folder.byteCount,
            partialBytes: folder.partialByteCount,
            wrongFiles: wrongFiles,
            inUse: app.library.search != nil,
            progress: modelProgress,
            error: photoModel.problem
        )
    }

    private var modelProgress: JobProgress? {
        photoModel.progress.map { progress in
            JobProgress(
                stage: progress.isChecking ? "checking" : photoModel.isCopying ? "copying" : "downloading",
                done: progress.filesDone, total: progress.fileCount,
                bytesDone: progress.bytesDone, byteCount: progress.byteCount, current: progress.file
            )
        }
    }

    /// Downloads the model, as the window's button does, or copies it from a folder.
    func modelInstall(_ params: ModelInstallParams) throws -> Outcome<ModelInstallResult> {
        let model = photoModel
        let source = try params.from.map(Self.absolute)
        let status = try modelStatus()
        if status.state == "ready" { return .done(ModelInstallResult(alreadyThere: true, model: status)) }
        guard !model.isInstalling else { throw CommandError(.busy, PhotoModelSetup.Busy().localizedDescription) }
        let title = source.map { "Copying the model from \($0.folderKey)" }
            ?? "Downloading the model from Hugging Face (\(model.size))"
        return .job(JobWork(kind: "model.install", title: title) { job in
            let work = try model.install(from: source)
            job.onCancel = { model.cancel() }
            do {
                let outcome = try await self.polling(job, { self.modelProgress }) { try await work.value }
                var result = ModelInstallResult(alreadyThere: outcome == .alreadyThere, model: try self.modelStatus())
                if case .installed(let aside?) = outcome { result.setAside = aside.folderKey }
                return result
            } catch is CancellationError {
                throw CommandError(.cancelled, "Stopped. What's come so far is kept, and the next `photolib model install` goes on from there.")
            }
        })
    }

    /// Why photos can't be found by a description, and the command that helps.
    var modelProblem: String {
        let problem = app.library.photoModelProblem ?? "There's no model to find photos by a description."
        guard app.library.canGetPhotoModel else { return problem }
        return photoModel.isInstalling
            ? "\(problem) `photolib model` shows how far it's got."
            : "\(problem) `photolib model install` downloads it (\(photoModel.size), from Hugging Face)."
    }

    private var nowhereForAModel: CommandError {
        CommandError(.refused, PhotoModelSetup.Unavailable().localizedDescription)
    }
}

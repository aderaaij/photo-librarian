import PhotoLibrarianCore
import SwiftUI

/// Settings' row for finding photos by describing them: whether the model's there, and getting it.
/// It says how large it is and where it comes from before anything's fetched.
struct PhotoModelRow: View {
    let library: LibraryModel

    var body: some View {
        let model = library.photoModel
        LabeledContent {
            if library.search != nil {
                Text("Ready")
            } else if model.isInstalling {
                PhotoModelProgress(model: model)
            } else if library.canGetPhotoModel {
                Button(PhotoModelButton.title(model)) { model.download() }
            } else {
                Text("Not available")
            }
        } label: {
            Text("Find photos by describing them")
            if let problem = model.problem, library.search == nil {
                Text(problem)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let explanation {
                Text(explanation)
                    .textSelection(.enabled)
            }
            if library.canGetPhotoModel {
                Link("About the Model", destination: PhotoModelFolder.source)
                    .font(.callout)
            }
        }
        // Put there by hand while the app was running.
        .onAppear { model.refresh() }
    }

    private var explanation: String? {
        let model = library.photoModel
        if library.search != nil {
            return model.setAside.map { "What was in the model's folder before is in “\($0.lastPathComponent)” beside it." }
        }
        guard library.canGetPhotoModel, !model.isInstalling else {
            return library.canGetPhotoModel ? "It's used as soon as it's here." : library.photoModelProblem
        }
        let get = "“Red bike in the snow” takes a model that runs on this Mac, downloaded from Hugging Face."
        if case .incomplete = model.state, let problem = library.photoModelProblem { return "\(problem) \(get)" }
        return get
    }
}

/// Under All Photos' search field, where the offer to look for photos that look like the words
/// goes, while there's no model for that: what it needs, and the same download as in Settings.
/// It can be put away, so nobody who doesn't want the model is asked at every search; Settings
/// goes on offering it.
struct PhotoModelBar: View {
    /// The user default that says the offer's been put away.
    static let hiddenKey = "hidePhotoModelOffer"

    let library: LibraryModel
    var hide: () -> Void = {}

    var body: some View {
        let model = library.photoModel
        HStack(spacing: 8) {
            Image(systemName: model.problem == nil ? "text.magnifyingglass" : "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(2)
                .help(text)
            Spacer()
            if model.isInstalling {
                PhotoModelProgress(model: model)
            } else {
                Button(PhotoModelButton.title(model)) { model.download() }
                    .buttonStyle(.link)
                    .fixedSize()
                Button(action: hide) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("Don't offer this here. It stays in Settings › General.")
                .accessibilityLabel("Don't offer this here")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var text: String {
        let model = library.photoModel
        if model.isInstalling { return "Getting the model that finds photos by what they look like" }
        if let problem = model.problem { return "The model wasn't downloaded: \(problem)" }
        return "Finding photos that look like these words takes a model that runs on this Mac, downloaded from Hugging Face"
    }
}

enum PhotoModelButton {
    /// Always with how much would be fetched.
    @MainActor static func title(_ model: PhotoModelSetup) -> String {
        let left = ((model.folder?.byteCount ?? 0) - model.partialByteCount).formatted(.byteCount(style: .file))
        if model.problem != nil { return "Try Again (\(left))" }
        return model.partialByteCount > 0 ? "Continue Download (\(left) to Go)" : "Download (\(left))"
    }
}

/// How far it is, and Cancel.
private struct PhotoModelProgress: View {
    let model: PhotoModelSetup

    var body: some View {
        HStack(spacing: 8) {
            if let progress = model.progress {
                Text("\(progress.bytesDone.formatted(.byteCount(style: .file))) of \(model.size)")
                    .monospacedDigit()
                    .fixedSize()
                ProgressView(value: Double(progress.bytesDone), total: Double(max(progress.byteCount, 1)))
                    .frame(width: 120)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Button("Cancel") { model.cancel() }
                .help("What's come so far is kept, and the next download goes on from there.")
        }
    }
}

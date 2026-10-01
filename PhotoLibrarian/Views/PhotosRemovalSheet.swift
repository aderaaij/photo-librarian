import PhotoLibrarianCore
import SwiftUI

/// Asks before removing photos from iCloud Photos, after checking both drives: what's safe
/// to remove, what could go if the user accepts losing a part that was left out, and why
/// the rest stays.
struct PhotosRemovalSheet: View {
    let removal: PhotosRemovalModel
    @Environment(AppModel.self) private var app
    /// Also remove what has a part left out — a Live Photo's movie, a RAW pair's HEIC.
    /// Never ticked to begin with.
    @State private var includingLeftOut = false
    /// Whether Remove can be clicked yet. Asked for from `photolib`, the sheet comes up over
    /// whatever the user is doing; a click meant for that mustn't land on Remove.
    @State private var isArmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let review = removal.review {
                content(review)
            } else {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking both drives…")
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { removal.dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private var primaryName: String { app.settings.photosPrimary?.driveName ?? "the import drive" }
    private var backupName: String { app.settings.photosBackup?.driveName ?? "the backup drive" }

    @ViewBuilder private func content(_ review: PhotosRemovalReview) -> some View {
        let removing = review.removing(includingLeftOut: includingLeftOut)
        let canGo = !review.safe.isEmpty || !review.leftOut.isEmpty
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: canGo ? "trash.circle.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 34))
                .foregroundStyle(canGo ? Color.red : Color.orange)
            VStack(alignment: .leading, spacing: 6) {
                if canGo {
                    Text("Remove from iCloud Photos?")
                        .font(.headline)
                    if !review.safe.isEmpty {
                        Text("Every original of ^[\(review.safe.count) item](inflect: true) is verified on \(primaryName) and \(backupName), and there now.")
                    }
                    Text("Removed items go to Recently Deleted in Photos on all your devices, and are gone from iCloud after 30 days.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Nothing selected is safe to remove yet")
                        .font(.headline)
                    Text("A photo only leaves iCloud once it's verified on \(primaryName) and \(backupName).")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if !review.leftOut.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $includingLeftOut) {
                    Text("Also remove ^[\(review.leftOut.count) item](inflect: true) whose \(review.leftOutParts) wasn't imported")
                }
                Text("What was imported of them is verified on both drives. The \(review.leftOutParts) would be gone for good.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        let edited = review.edited.intersection(removing).count
        if edited > 0 {
            Label(
                "^[\(edited) of them was](inflect: true) edited in Photos. The archive holds the originals, not the edits.",
                systemImage: "wand.and.rays"
            )
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !review.skipped.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(canGo ? "^[\(review.skipped.count) item](inflect: true) stay, not safe to remove yet:" : "Why:")
                    .font(.callout.weight(.medium))
                List(review.skipped) { skipped in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skipped.name)
                            .font(.callout.weight(.medium))
                        Text(skipped.verdict.reason(backup: backupName))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: min(220, CGFloat(review.skipped.count) * 52 + 12))
            }
        }
        if removal.askedFromCommandLine {
            Label("Asked for from the command line (photolib). Nothing is removed unless you click Remove.", systemImage: "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button(canGo ? "Cancel" : "OK", role: .cancel) { removal.dismiss() }
                .keyboardShortcut(.cancelAction)
            if canGo {
                // Deliberately not the default button: this one needs a click.
                Button("Remove ^[\(removing.count) Item](inflect: true)", role: .destructive) {
                    removal.confirm(includingLeftOut: includingLeftOut)
                }
                .disabled(removing.isEmpty || !isArmed)
                .task(id: review.id) {
                    isArmed = false
                    if removal.askedFromCommandLine { try? await Task.sleep(for: .seconds(1.5)) }
                    isArmed = true
                }
            }
        }
    }
}

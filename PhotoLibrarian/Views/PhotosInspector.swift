import CoreLocation
import MapKit
import Photos
import PhotoLibrarianCore
import SwiftUI

/// The selection's details, and where they're changed — like Photos' Info window or
/// Lightroom's Metadata panel. With several selected, a value they share shows; one they
/// don't shows as mixed, and a change applies to all of them.
struct PhotosInspector: View {
    let editor: PhotosEditor
    let library: PhotosLibraryModel
    @Environment(\.undoManager) private var undoManager

    private var summary: PhotosEditor.Summary { editor.summary }

    var body: some View {
        Group {
            if summary.count == 0 {
                if editor.isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "No Selection",
                        systemImage: "info.circle",
                        description: Text("Select a photo to see and change its details. ⌘-click or ⇧-click selects more than one.")
                    )
                }
            } else {
                form
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var form: some View {
        Form {
            Section {
                PhotosInspectorHeader(editor: editor)
                if summary.editableCount < summary.count {
                    Text(summary.editableCount == 0
                         ? "Photos doesn't allow changes to these."
                         : "Photos doesn't allow changes to \(summary.count - summary.editableCount) of these; they're left as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            PhotosArchiveSection(library: library)
            Group {
                editing
            }
            .disabled(summary.editableCount == 0)
            Section {
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = editor.writeError {
                        Label("Photos didn't save the last change: \(error)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Text("Changes are saved in your Photos library and sync to your other devices. The photos themselves never change. ⌘Z undoes a change.")
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var editing: some View {
        Section {
            if PhotosMetadata.hasExtendedFields {
                RatingRow(rating: summary.rating) { editor.setRating($0, undo: undoManager) }
            }
            FavoriteRow(isFavorite: summary.isFavorite) { editor.setFavorite($0, undo: undoManager) }
        }
        if PhotosMetadata.hasExtendedFields {
            Section("Caption") {
                CaptionField(caption: summary.caption, loadedIDs: editor.items.map(\.id)) {
                    editor.setCaption($0, undo: undoManager)
                }
            }
            Section("Keywords") {
                KeywordsEditor(keywords: summary.keywords, total: summary.count) {
                    editor.addKeyword($0, undo: undoManager)
                } remove: {
                    editor.removeKeyword($0, undo: undoManager)
                }
            }
        }
        Section {
            DateEditor(summary: summary) {
                editor.setDate($0, undo: undoManager)
            } shift: {
                editor.shiftDates(by: $0, undo: undoManager)
            }
        } header: {
            Text("Date")
        } footer: {
            Text("Shown in this Mac's time zone (\(TimeZone.current.identifier)).")
        }
        Section("Location") {
            LocationEditor(summary: summary) { editor.setLocation($0, undo: undoManager) }
        }
    }
}

/// Where the selection is in the archive, and what can be done about it: import what isn't
/// there yet, or remove from iCloud what's safely on both drives.
struct PhotosArchiveSection: View {
    let library: PhotosLibraryModel
    @Environment(AppModel.self) private var app
    @State private var files: [PhotosArchivedFile] = []

    private var importer: PhotosImportModel { library.importer }
    private var single: String? { library.selectedIDs.count == 1 ? library.selectedIDs.first : nil }

    /// In one pass over the selection, reading the archive once rather than once an asset:
    /// each read of an observed property is tracked, and a selection can run to thousands.
    private var selectionCounts: (selected: Int, imported: Int, safe: Int, exports: Int) {
        let ids = library.selectedIDs
        let (archive, exports) = (importer.archive, importer.exports)
        var counts = (selected: ids.count, imported: 0, safe: 0, exports: 0)
        for id in ids {
            if let state = archive[id] {
                if state.hasMain { counts.imported += 1 }
                if state.isOnBothDrives { counts.safe += 1 }
            }
            if exports[id] != nil { counts.exports += 1 }
        }
        return counts
    }

    var body: some View {
        Section("Archive") {
            if let id = single {
                if let export = importer.exports[id] {
                    ExportSourceRows(
                        export: export,
                        roots: [app.settings.photosPrimary, app.settings.photosBackup].compactMap { $0?.root },
                        parent: importer.family.parents[id].map { ($0, importer.exports[$0]) },
                        children: (importer.family.children[id] ?? []).map { ($0, importer.exports[$0]) },
                        reveal: { library.reveal($0) }
                    )
                } else if files.isEmpty {
                    Text(importer.archive[id] == nil ? "Not in the archive yet." : "Reading…")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(files, id: \.file.primaryPath) { archived in
                        ArchivedFileRow(archived: archived, root: app.settings.photosPrimary?.root)
                    }
                }
            } else {
                let counts = selectionCounts
                Text("\(counts.imported) of \(counts.selected) imported · \(counts.safe) on both drives"
                     + (counts.exports > 0 ? " · \(counts.exports) exports" : ""))
                    .monospacedDigit()
            }
            if library.importableCount > 0 {
                Button("Import ^[\(library.importableCount) Item](inflect: true)") { library.importSelection() }
                    .disabled(importer.isBusy || !app.primaryOnline || app.settings.photosPrimary == nil)
            }
            if library.removableCount > 0 {
                if app.settings.photosBackup == nil {
                    Text("Choose a Backup folder in Settings: a photo only leaves iCloud once it's on two drives.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Remove from iCloud…") { library.removeSelectionFromPhotos() }
                    .help("Check both drives, then remove what's safely there from iCloud Photos")
            }
        }
        .task(id: FilesKey(id: single, state: single.flatMap { importer.archive[$0] })) {
            guard let id = single, importer.archive[id] != nil else {
                files = []
                return
            }
            files = await Self.files(id, store: importer.store)
        }
        // Whether it's an export of a photo in the archive: a look at the start of its file.
        .task(id: single) {
            guard let id = single else { return }
            await library.exports.check(id)
        }
    }

    /// Read again when the selection changes, or what the archive holds of it does.
    private struct FilesKey: Hashable {
        let id: String?
        let state: PhotosArchiveState?
    }

    @concurrent
    nonisolated static func files(_ id: String, store: LibraryStore?) async -> [PhotosArchivedFile] {
        (try? store?.photosFiles(for: [id])[id]) ?? []
    }
}

/// One original in the archive: its name, its folder, and which drives have it.
struct ArchivedFileRow: View {
    let archived: PhotosArchivedFile
    let root: URL?

    private var file: ImportedFile { archived.file }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(file.fileName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: file.primaryPath)])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
            }
            Text(folder)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            HStack(spacing: 10) {
                Label(URL(filePath: file.primaryPath).driveName, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let backupPath = file.backupPath {
                    let drive = URL(filePath: backupPath).driveName
                    if file.backupVerifiedAt != nil {
                        Label(drive, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("\(drive) waiting", systemImage: "clock")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Label("No backup", systemImage: "shield")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .help(file.primaryPath)
    }

    /// `2025/08/04` under the import folder; the whole path anywhere else.
    private var folder: String {
        let parent = URL(filePath: file.primaryPath).deletingLastPathComponent().path(percentEncoded: false)
        guard let root = root?.path(percentEncoded: false) else { return parent }
        let base = root.hasSuffix("/") ? root : root + "/"
        return parent.hasPrefix(base) ? String(parent.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : parent
    }
}

/// What an export was made from, and where the archive has it: each copy opens in
/// Locations, or the Finder.
struct ExportSourceRows: View {
    let export: PhotosExportRecord
    /// The import folder and its backup, for folders relative to them.
    let roots: [URL]
    /// The export it was edited again from, and those edited again from it, by asset id.
    var parent: (id: String, export: PhotosExportRecord?)?
    var children: [(id: String, export: PhotosExportRecord?)] = []
    /// Selects an asset in the grid.
    var reveal: (String) -> Void = { _ in }
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Exported from \(export.sourceName)", systemImage: "link")
                .font(.callout.weight(.medium))
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let parent {
            relative("Edited again from \(parent.export?.fileName ?? "another export")", symbol: "arrow.turn.down.right", id: parent.id)
        }
        ForEach(children, id: \.id) { child in
            relative("Edited again as \(child.export?.fileName ?? "another export")", symbol: "arrow.turn.right.down", id: child.id)
        }
        ForEach(export.sourcePaths, id: \.self) { path in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder(of: path))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Label(URL(filePath: path).driveName, systemImage: "externaldrive")
                        .font(.caption)
                }
                Spacer()
                Button {
                    app.reveal(file: URL(filePath: path))
                } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .buttonStyle(.borderless)
                .help("Show \(export.sourceName) in its folder")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show \(export.sourceName) in Finder")
            }
            .help(path)
        }
    }

    /// Another export in iCloud Photos, a click from being selected.
    private func relative(_ title: String, symbol: String, id: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Show") { reveal(id) }
                .buttonStyle(.borderless)
                .help("Select it in iCloud Photos")
        }
    }

    private var caption: String {
        var parts = ["Not imported: the archive has the photo it was made from."]
        if let name = export.softwareName { parts.insert("Made with \(name).", at: 0) }
        return parts.joined(separator: " ")
    }

    /// `2026/09/27` under the import folder or its backup; the whole path anywhere else.
    private func folder(of path: String) -> String {
        let parent = URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false)
        for root in roots {
            let base = root.path(percentEncoded: false).hasSuffix("/") ? root.path(percentEncoded: false) : root.path(percentEncoded: false) + "/"
            if parent.hasPrefix(base) {
                return String(parent.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
        }
        return parent
    }
}

/// What's selected: one photo's thumbnail and name, or how many.
struct PhotosInspectorHeader: View {
    let editor: PhotosEditor

    @State private var thumbnail: Thumbnail?
    @State private var details: PhotosAssetDetails?

    private var single: PHAsset? { editor.items.count == 1 ? editor.items.first?.asset : nil }

    var body: some View {
        if let asset = single {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.quaternary)
                    if let thumbnail {
                        Image(decorative: thumbnail.cgImage, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 3))
                            .padding(4)
                    }
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(details?.filename ?? " ")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(asset.pixelWidth) × \(asset.pixelHeight)\(details.map { " · \($0.formatLabel)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .task(id: asset.localIdentifier) {
                thumbnail = await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: 640)
                details = await PhotosImageLoader.shared.details(for: asset)
            }
        } else {
            Text("^[\(editor.items.count) item](inflect: true) selected")
                .font(.headline)
        }
    }
}

struct RatingRow: View {
    let rating: Shared<Int>
    let set: (Int) -> Void

    var body: some View {
        LabeledContent("Rating") {
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        // Clicking the rating it already has takes it away, as in Lightroom.
                        set(rating.value == star ? 0 : star)
                    } label: {
                        Image(systemName: (rating.value ?? 0) >= star ? "star.fill" : "star")
                            .foregroundStyle(rating == .mixed ? Color.secondary : Color.orange)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Rate ^[\(star) star](inflect: true)")
                    .help(rating.value == star ? "Remove the rating" : "Rate ^[\(star) star](inflect: true)")
                }
                if rating == .mixed {
                    Text("Mixed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
            }
        }
    }
}

struct FavoriteRow: View {
    let isFavorite: Shared<Bool>
    let set: (Bool) -> Void

    var body: some View {
        LabeledContent("Favorite") {
            Button {
                set(isFavorite.value != true)
            } label: {
                switch isFavorite {
                case .same(true): Label("Favorite", systemImage: "heart.fill").foregroundStyle(.pink)
                case .same(false): Label("Not a Favorite", systemImage: "heart")
                case .mixed: Label("Mixed", systemImage: "heart.lefthalf.filled")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isFavorite.value == true ? "Unfavorite" : "Favorite")
            .help(isFavorite.value == true ? "Remove from Favorites" : "Add to Favorites")
        }
    }
}

/// A caption, saved on Return or when the field is left.
struct CaptionField: View {
    let caption: Shared<String>
    /// The assets whose details are showing. A new selection starts a new draft.
    let loadedIDs: [String]
    let commit: (String) -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var stored: String { caption.value ?? "" }

    var body: some View {
        TextField(
            "Caption",
            text: $draft,
            prompt: Text(caption == .mixed ? "Mixed" : "Add a caption"),
            axis: .vertical
        )
        .labelsHidden()
        .lineLimit(1...6)
        .focused($isFocused)
        .onSubmit { save() }
        .onChange(of: isFocused) { if !isFocused { save() } }
        .onChange(of: loadedIDs, initial: true) { draft = stored }
        // Someone else's change — another device, or undo — shows unless it's being typed over.
        .onChange(of: caption) { if !isFocused { draft = stored } }
    }

    private func save() {
        // A mixed caption is only replaced by one that was typed.
        if draft != stored && !(caption == .mixed && draft.isEmpty) { commit(draft) }
    }
}

struct KeywordsEditor: View {
    let keywords: [(keyword: String, count: Int)]
    let total: Int
    let add: (String) -> Void
    let remove: (String) -> Void

    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !keywords.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(keywords, id: \.keyword) { item in
                        KeywordToken(
                            keyword: item.keyword,
                            share: item.count < total ? "\(item.count) of \(total)" : nil
                        ) {
                            remove(item.keyword)
                        }
                    }
                }
            }
            TextField("Add Keyword", text: $draft, prompt: Text(total > 1 ? "Add a keyword to all" : "Add a keyword"))
                .labelsHidden()
                .onSubmit {
                    // "beach, family" adds both.
                    for keyword in draft.split(separator: ",") { add(String(keyword)) }
                    draft = ""
                }
        }
    }
}

struct KeywordToken: View {
    let keyword: String
    /// "3 of 5" when only some of the selection has it.
    let share: String?
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(keyword)
            if let share {
                Text(share)
                    .foregroundStyle(.secondary)
            }
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove keyword \(keyword)")
            .help(share == nil ? "Remove" : "Remove from the \(share ?? "") that have it")
        }
        .font(.callout)
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
        .opacity(share == nil ? 1 : 0.75)
    }
}

/// One photo: its date and time. Several: shift them all by the same amount, keeping their
/// spacing, the way Photos' "Adjust Date and Time" does.
struct DateEditor: View {
    let summary: PhotosEditor.Summary
    let set: (Date) -> Void
    let shift: (TimeInterval) -> Void

    @State private var draft = Date.now

    var body: some View {
        Group {
            if let earliest = summary.earliest, let latest = summary.latest {
                if summary.count == 1 {
                    DatePicker("Taken", selection: $draft, displayedComponents: [.date, .hourAndMinute])
                    if draft != earliest {
                        buttons(apply: "Change Date") { set(draft) }
                    }
                } else {
                    LabeledContent("Taken") {
                        Text(range(earliest, latest))
                            .multilineTextAlignment(.trailing)
                    }
                    DatePicker("Earliest becomes", selection: $draft, displayedComponents: [.date, .hourAndMinute])
                    let offset = draft.timeIntervalSince(earliest)
                    if offset != 0 {
                        Text("Moves all ^[\(summary.count) item](inflect: true) \(offset > 0 ? "later" : "earlier") by \(Self.format(abs(offset))).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        buttons(apply: "Adjust") { shift(offset) }
                    }
                }
            } else {
                Text("No date")
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: summary.earliest, initial: true) { draft = summary.earliest ?? .now }
    }

    private func buttons(apply title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Revert") { draft = summary.earliest ?? .now }
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
        }
    }

    private func range(_ earliest: Date, _ latest: Date) -> String {
        let full = Date.FormatStyle(date: .abbreviated, time: .shortened)
        if earliest == latest { return earliest.formatted(full) }
        // One day: its date once, then the times.
        if Calendar.current.isDate(earliest, inSameDayAs: latest) {
            return "\(earliest.formatted(full)) – \(latest.formatted(date: .omitted, time: .shortened))"
        }
        return "\(earliest.formatted(full)) – \(latest.formatted(full))"
    }

    static func format(_ interval: TimeInterval) -> String {
        Duration.seconds(interval.rounded()).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 3))
    }
}

/// Where it was taken: a small map, a search for a place to set, and a way to remove it.
struct LocationEditor: View {
    let summary: PhotosEditor.Summary
    let set: (CLLocation?) -> Void

    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var isSearching = false
    @State private var searchFailed = false
    @State private var placeName: String?

    var body: some View {
        switch summary.location {
        case .same(let coordinate?):
            let center = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
            Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 3000, longitudinalMeters: 3000))) {
                Marker(placeName ?? "", coordinate: center)
            }
            .frame(height: 150)
            .clipShape(.rect(cornerRadius: 6))
            .id("\(coordinate.latitude),\(coordinate.longitude)")
            Text(placeName ?? String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                .font(.caption)
                .foregroundStyle(.secondary)
                .task(id: "\(coordinate.latitude),\(coordinate.longitude)") {
                    placeName = await Self.placeName(summary.locationValue)
                }
        case .same(nil):
            Text("No location")
                .foregroundStyle(.secondary)
        case .mixed:
            Text("Mixed")
                .foregroundStyle(.secondary)
        }
        HStack {
            TextField("Place", text: $query, prompt: Text("Search for a place"))
                .labelsHidden()
                .onSubmit { Task { await search() } }
            if isSearching { ProgressView().controlSize(.small) }
        }
        if searchFailed {
            Text("No places found.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(results, id: \.self) { item in
            Button {
                set(item.location)
                results = []
                query = ""
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name ?? "Unnamed place")
                    if let address = item.address?.shortAddress ?? item.address?.fullAddress {
                        Text(address)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Set the location to \(item.name ?? "this place")")
        }
        if summary.location != .same(nil) {
            HStack {
                Spacer()
                Button("Remove Location", role: .destructive) { set(nil) }
            }
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        isSearching = true
        searchFailed = false
        defer { isSearching = false }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        do {
            let response = try await MKLocalSearch(request: request).start()
            results = Array(response.mapItems.prefix(6))
        } catch {
            results = []
        }
        searchFailed = results.isEmpty
    }

    private static func placeName(_ location: CLLocation?) async -> String? {
        guard let location, let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first
        else { return nil }
        return item.address?.shortAddress ?? item.name
    }
}

/// Lays its views out in rows, wrapping to the next when one's full — for keyword tokens.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

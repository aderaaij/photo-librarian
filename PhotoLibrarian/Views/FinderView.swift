import AppKit
import PhotoLibrarianCore
import SwiftUI

/// What's in the panel under the menu bar icon (`FinderPanel`): the search field, the photos, and
/// what in the menu needs looking at.
struct FinderView: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel

    var body: some View {
        VStack(spacing: 0) {
            search
            Divider()
            if case .noAccess = model.source.phase {} else { FinderChoices(model: model) }
            FinderNarrowing(model: model)
            FinderGrid(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    HandoutNotices(handout: app.handout)
                }
            if let problem = app.handout.problem {
                FinderProblem(problem: problem) { app.handout.problem = nil }
            }
            FinderAttention()
            Divider()
            footer
        }
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            FinderField(text: model.text, prompt: "Find in \(model.source.place.title)", model: model)
            if model.isNarrowed {
                Button {
                    model.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear the search (Esc)")
                .accessibilityLabel("Clear the search")
            }
            places
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    /// Where to look. Symbols, so the words have the width; the field says which it is.
    private var places: some View {
        Picker("Look In", selection: Binding(get: { model.source.place }, set: { model.show($0) })) {
            ForEach(Array(model.sources.enumerated()), id: \.element.place) { index, source in
                Image(systemName: source.place.symbol)
                    .accessibilityLabel(source.place.title)
                    .help("\(source.place.title) (⌘\(index + 1))")
                    .tag(source.place)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Look in All Photos (⌘1) or iCloud Photos (⌘2)")
    }

    private var footer: some View {
        HStack(spacing: 12) {
            MenuStatusLine()
                .lineLimit(1)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                app.finder.putAway()
                app.windows.showMain()
            } label: {
                Image(systemName: "macwindow")
            }
            .buttonStyle(.borderless)
            .help("Open Photo Librarian")
            .accessibilityLabel("Open Photo Librarian")
            Menu {
                MenuBarMenu()
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Everything else: also a right click on the menu bar icon")
            .accessibilityLabel("More")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 36)
    }
}

/// The source's quick choices, and what its search looks in when that isn't what somebody would
/// think after All Photos'.
private struct FinderChoices: View {
    let model: FinderModel

    var body: some View {
        let choices = model.source.choices
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(choices) { choice in
                        Button {
                            model.toggle(choice: choice.id)
                        } label: {
                            Label(choice.title, systemImage: choice.symbol)
                                .labelIconToTitleSpacing(4)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .foregroundStyle(choice.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                .background(choice.isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(choice.help)
                        .accessibilityAddTraits(choice.isOn ? .isSelected : [])
                    }
                }
                if let coverage = model.source.coverage {
                    Text(coverage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 9)
        }
    }
}

/// The offer to look for photos that look like the words, and what the grid shows when it isn't
/// simply where the words are found.
private struct FinderNarrowing: View {
    @Environment(AppModel.self) private var app
    @AppStorage(PhotoModelBar.hiddenKey) private var modelOfferHidden = false
    let model: FinderModel

    var body: some View {
        if let problem = model.source.problem {
            row(symbol: "exclamationmark.circle", text: problem, lines: 3)
        } else if let narrowedTo = model.source.narrowedTo {
            row(symbol: "text.magnifyingglass", text: narrowedTo)
        } else if model.source.canDescribe, !model.words.isEmpty {
            Button {
                model.describe()
            } label: {
                HStack {
                    row(symbol: "text.magnifyingglass", text: "Find photos that look like “\(model.words)”")
                    Text("⌘↩")
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 16)
                }
                .font(.callout)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Look for what's in the pictures, best match first (⌘Return)")
        } else if model.source.place == .library, app.library.canGetPhotoModel,
                  (!model.words.isEmpty && !modelOfferHidden) || app.library.photoModel.isInstalling {
            FinderModelOffer(library: app.library) { modelOfferHidden = true }
        }
    }

    private func row(symbol: String, text: String, lines: Int = 1) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(lines)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }
}

/// Where the offer to look for photos that look like the words would be, while there's no model
/// for that: the same download as in Settings and under All Photos' search field
/// (`PhotoModelSetup`), in the panel's width.
private struct FinderModelOffer: View {
    let library: LibraryModel
    let hide: () -> Void

    var body: some View {
        let model = library.photoModel
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: model.problem == nil ? "text.magnifyingglass" : "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if model.isInstalling {
                Button("Cancel") { model.cancel() }
                    .help("What's come so far is kept, and the next download goes on from there.")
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
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var text: String {
        let model = library.photoModel
        if model.isInstalling {
            guard let progress = model.progress else { return "Getting the model that finds photos by what they look like" }
            return "Getting the model: \(progress.bytesDone.formatted(.byteCount(style: .file))) of \(model.size)"
        }
        if let problem = model.problem { return "The model wasn't downloaded: \(problem)" }
        return "Finding photos that look like these words takes a model, downloaded from Hugging Face"
    }
}

/// The photos, whole, in rows that fill the width.
private struct FinderGrid: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel

    private static let margin = 12.0

    var body: some View {
        switch model.source.phase {
        case .loading:
            ProgressView(model.source.place == .photos ? "Reading iCloud Photos…" : "Reading the library…")
        case .noAccess(let canAsk):
            noAccess(canAsk: canAsk)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Read the Library", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
        case .noLocations:
            ContentUnavailableView {
                Label("Choose Where Photos Go", systemImage: "externaldrive.badge.plus")
            } description: {
                Text("Pick the folder imports are filed into, and every photo in it is found here.")
            } actions: {
                Button("Open Settings…") {
                    model.putAway()
                    app.windows.showSettings()
                }
            }
        case .ready where model.source.list.count == 0:
            if model.isNarrowed {
                ContentUnavailableView {
                    Label("Nothing Matches", systemImage: "magnifyingglass")
                } description: {
                    Text(model.words.isEmpty ? "Nothing here is all of what's chosen above." : model.source.nothingMatches)
                }
            } else if model.source.place == .photos {
                ContentUnavailableView {
                    Label("No Photos", systemImage: "icloud")
                } description: {
                    Text("The Photos library on this Mac is empty.")
                }
            } else if app.library.isScanning {
                ProgressView("Looking for photos…")
            } else {
                ContentUnavailableView {
                    Label("No Photos Found", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Nothing in your locations is a photo or a video, or their drives aren't connected.")
                }
            }
        case .ready:
            grid
        }
    }

    /// The panel never asks itself: a prompt would come up over whatever app somebody's in.
    private func noAccess(canAsk: Bool) -> some View {
        ContentUnavailableView {
            Label("No Access to iCloud Photos", systemImage: "lock.icloud")
        } description: {
            Text(canAsk
                ? "Photo Librarian hasn't been allowed to read your Photos library yet. It asks when you open iCloud Photos in its window."
                : "Photo Librarian isn't allowed to read your Photos library. Allow it in Privacy & Security, then open Photo Librarian again.")
        } actions: {
            if canAsk {
                Button("Open iCloud Photos") {
                    model.putAway()
                    app.askForPhotos()
                }
            } else {
                Button("Open Privacy Settings…") {
                    model.putAway()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var grid: some View {
        // The tiles are this list's, whatever the source lists by the time one's drawn.
        let list = model.source.list
        let rows = list.rows(width: model.gridWidth)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: FinderModel.gap) {
                    ForEach(rows) { row in
                        HStack(spacing: FinderModel.gap) {
                            ForEach(row.range, id: \.self) { index in
                                FinderTile(model: model, photo: list.photo(index), index: index, layout: list.layout)
                                    .frame(width: row.widths[index - row.range.lowerBound], height: row.height)
                            }
                        }
                        .id(row.id)
                    }
                }
                .padding(Self.margin)
            }
            .onChange(of: model.picked) { _, _ in
                guard let index = model.pickedIndex, let row = rows.first(where: { $0.range.contains(index) }) else { return }
                proxy.scrollTo(row.id)
            }
            // Another search, or the panel's come up again: from the top.
            .onChange(of: narrowing) {
                if let first = rows.first { proxy.scrollTo(first.id, anchor: .bottom) }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { model.gridWidth = $0 - 2 * Self.margin }
    }

    private var narrowing: [String] {
        [model.text, model.source.narrowedTo ?? "", String(model.openings)] + model.source.choices.filter(\.isOn).map(\.id)
    }
}

/// One photo: a click picks it, a drag hands it out, and a double click shows it in the window.
private struct FinderTile: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel
    let photo: FinderPhoto
    let index: Int
    let layout: SectionLayout

    var body: some View {
        switch photo {
        case .library(let item, let tile, let isOffline):
            let whereabouts = app.library.whereabouts(of: item, shown: tile)
            FolderItemTile(
                item: tile,
                onAspect: { [layout] in
                    model.timing.pictureShown()
                    app.library.learnAspect($0, of: tile, at: index, in: layout)
                },
                caption: whereabouts.detail,
                source: whereabouts.drive,
                isDimmed: isOffline,
                preview: .viewer
            ) {
                model.view(photo.id)
            }
            .overlay { FinderRing(model: model, id: photo.id) }
            .onTapGesture { model.pick(photo.id) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.view(photo.id) })
            .dragsOut(thumbnail: tile.thumbnailFile) { [source = model.source] in try source.handout(photo.id) }
            .contextMenu { LibraryFinderMenu(model: model, item: item, tile: tile) }
        case .photos(let asset):
            if let source = model.source as? PhotosFinderSource {
                PhotosFinderTile(model: model, source: source, asset: asset)
            }
        }
    }
}

/// An asset of iCloud Photos, looking as All Photos' tiles do. What it's called and which file a
/// drag would hand over are read once its picture's there.
private struct PhotosFinderTile: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel
    let source: PhotosFinderSource
    let asset: FinderAsset

    @State private var thumbnail: Thumbnail?
    @State private var name: String?
    @State private var isHovering = false

    /// Sharp at twice the row's height, and a size the window's grid asks for too.
    private static let pixelSize = 512

    private var entry: PhotosEntry { asset.entry }

    private struct Shown: Hashable {
        let id: String
        let modified: Date?
    }

    var body: some View {
        let shown = thumbnail ?? PhotosImageLoader.shared.cached(for: entry, maxPixelSize: Self.pixelSize)
        let status = source.status(of: entry)
        Color.clear
            .overlay { picture(shown) }
            .clipShape(.rect(cornerRadius: 3))
            .overlay(alignment: .topLeading) {
                if isHovering, let name { label(name) } else { FinderArchiveBadge(status: status).padding(6) }
            }
            .overlay(alignment: .bottomLeading) { badges }
            .contentShape(.rect)
            .onHover { isHovering = $0 }
            .overlay { FinderRing(model: model, id: asset.id) }
            .task(id: Shown(id: asset.id, modified: entry.modified)) {
                let loaded = await asset.thumbnail(maxPixelSize: Self.pixelSize)
                guard !Task.isCancelled else { return }
                if let loaded {
                    thumbnail = loaded
                    model.timing.pictureShown()
                }
                name = await source.readFiles(of: asset)
            }
            .help(help(status))
            .onTapGesture { model.pick(asset.id) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.view(asset.id) })
            .dragsOut(picture: { PhotosImageLoader.shared.cached(for: entry, maxPixelSize: Self.pixelSize)?.cgImage }) {
                try source.handout(asset.id)
            }
            .contextMenu {
                Button("Show in iCloud Photos") { model.view(asset.id) }
                Button("Copy") { model.copy(asset.id) }
                if case .export(let original, _) = status {
                    Button("Show \(original)") {
                        model.putAway()
                        app.showOriginalInWindow(of: asset.id)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help(status).replacingOccurrences(of: "\n", with: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Show in iCloud Photos") { model.view(asset.id) }
    }

    private func picture(_ thumbnail: Thumbnail?) -> some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let thumbnail {
                    Image(decorative: thumbnail.cgImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: entry.isVideo ? "video" : "photo")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
    }

    private func label(_ name: String) -> some View {
        Text(name)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .padding(6)
    }

    /// A tall video's tile has no room for how long it is.
    private var badges: some View {
        ViewThatFits(in: .horizontal) {
            badges(length: entry.isVideo ? length : nil)
            badges(length: nil)
        }
        .padding(6)
    }

    private func badges(length: String?) -> some View {
        HStack(spacing: 4) {
            if entry.isVideo { Badge(title: length, symbol: "video.fill", tint: .secondary) }
            if entry.isFavorite { Badge(title: nil, symbol: "heart.fill", tint: .pink) }
        }
        .fixedSize()
    }

    private var length: String {
        Duration.seconds(entry.duration.rounded()).formatted(.time(pattern: entry.duration < 3600 ? .minuteSecond : .hourMinuteSecond))
    }

    private func help(_ status: PhotosArchiveStatus) -> String {
        let archived: String? = switch status {
        case .notImported: nil
        case .export(let original, _): "Exported from \(original)"
        case .partial: "Partly imported"
        case .imported: "Imported, with no backup copy"
        case .waitingForBackup: "Imported; its backup is waiting for the backup drive"
        case .onBothDrives: "Imported, and on both drives"
        }
        return [name ?? (entry.isVideo ? "Video" : "Photo"), entry.created?.formatted(date: .long, time: .shortened), archived]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

/// The window's badges (`PhotosArchiveBadge`), as small as a tile here: that it's imported is a
/// symbol, and an export's original is only named. A click is the tile's.
private struct FinderArchiveBadge: View {
    let status: PhotosArchiveStatus

    var body: some View {
        switch status {
        case .notImported: EmptyView()
        case .export(let original, _):
            // The whole name or none of it: the tooltip has it too.
            ViewThatFits(in: .horizontal) {
                Badge(title: original, symbol: "link", tint: .secondary)
                    .fixedSize()
                Badge(title: nil, symbol: "link", tint: .secondary)
            }
        case .partial: Badge(title: nil, symbol: "circle.lefthalf.filled", tint: .orange)
        case .imported: Badge(title: nil, symbol: "checkmark", tint: .secondary)
        case .waitingForBackup: Badge(title: nil, symbol: "clock", tint: .orange)
        case .onBothDrives: Badge(title: nil, symbol: "checkmark.shield.fill", tint: .green)
        }
    }
}

/// Round the picked photo. A view of its own, so picking another redraws two of these rather than
/// every tile.
private struct FinderRing: View {
    let model: FinderModel
    let id: String

    var body: some View {
        if model.picked == id {
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .allowsHitTesting(false)
        }
    }
}

/// What a photo of All Photos' offers here. What opens something puts the panel away.
private struct LibraryFinderMenu: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel
    let item: LibraryItem
    let tile: FolderItem

    var body: some View {
        Button("View") { model.view(item.id) }
        if let library = model.source as? LibraryFinderSource {
            Button("Find Similar") { model.findSimilar(to: item, in: library) }
                .disabled(item.isVideo)
        }
        Button("Copy") { model.copy(item.id) }
        Button("Show in Locations") {
            model.putAway()
            app.showInLocations(tile)
        }
        Button("Show in Finder") { showInFinder(tile.files.map(\.url)) }
        if item.paths.count > tile.files.count {
            Menu("Show Copy in Finder") {
                ForEach(item.paths, id: \.self) { path in
                    Button((path as NSString).abbreviatingWithTildeInPath) { showInFinder([URL(filePath: path)]) }
                }
            }
        }
    }

    private func showInFinder(_ urls: [URL]) {
        model.putAway()
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

/// Why a photo couldn't be handed over, where somebody tried to.
private struct FinderProblem: View {
    let problem: PhotoHandout.Problem
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title)
                    .fontWeight(.medium)
                Text(problem.message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.12))
    }
}

/// What the menu has that needs looking at, without opening it: a card or folder that's open, backups
/// that wait, mirrors with a problem, an update.
private struct FinderAttention: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(app.sources.filter(needsLooking)) { source in
                row(Text(verbatim: source.source.name), source.source.symbol, detail: SourceMenuItem.subtitle(of: source)) { app.show(source) }
            }
            if !app.isRunningPendingBackups, app.pendingBackups > 0 {
                row(Text(MenuBarMenu.waiting(app)), "clock.badge.exclamationmark") { app.showBackup() }
            }
            if app.backup.problemCount > 0 {
                row(Text(BackupWording.attention(app.backup.problemCount)), "exclamationmark.triangle") { app.showBackup() }
            }
            if let version = app.updates.waitingVersion {
                row(Text("Update to \(version)…"), "arrow.down.circle") { app.updates.check() }
            }
        }
    }

    /// A card always: whether it's safe to format is what somebody wants to know. A folder while
    /// there's something in it to import.
    private func needsLooking(_ source: ImportModel) -> Bool {
        source.source.isCard || source.isImporting || source.newCount > 0
    }

    private func row(_ title: Text, _ symbol: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                app.finder.putAway()
                action()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    title
                        .lineLimit(1)
                    Spacer()
                    if let detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                    Image(systemName: "chevron.forward")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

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
            FinderNarrowing(model: model)
            FinderGrid(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if let name = app.handout.waitingFor { HandoutNotice(name: name) }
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
            FinderField(text: model.text, model: model)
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
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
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

/// The offer to look for photos that look like the words, and what the grid shows when it isn't
/// simply where the words are found.
private struct FinderNarrowing: View {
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

/// The photos, whole, in rows that fill the width.
private struct FinderGrid: View {
    @Environment(AppModel.self) private var app
    let model: FinderModel

    private static let margin = 12.0

    var body: some View {
        switch model.source.phase {
        case .loading:
            ProgressView("Reading the library…")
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
                    Text("No photo has all of these words in its name, its folders, its camera or lens, or what's in it.")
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
            .onChange(of: [model.text, model.source.narrowedTo ?? "", String(model.openings)]) {
                if let first = rows.first { proxy.scrollTo(first.id, anchor: .bottom) }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { model.gridWidth = $0 - 2 * Self.margin }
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
        Button("Copy") { app.handout.copy { try model.source.handout(item.id) } }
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

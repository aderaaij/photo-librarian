import Foundation
import PhotoLibrarianCore

/// Cards and folders: what's on them, and importing them.
extension CommandServer {
    func sourcesList() -> [SourceInfo] {
        app.sources.map { sourceInfo($0) }
    }

    /// A source as the window has it — or, given a preview, as it would be filed that way.
    func sourceInfo(_ model: ImportModel, preview: ImportModel.Preview? = nil) -> SourceInfo {
        let phase: String
        var error: String?
        switch model.phase {
        case .scanning: phase = "scanning"
        case .ready: phase = "ready"
        case .importing: phase = "importing"
        case .finished: phase = "finished"
        case .failed(let message):
            phase = "failed"
            error = message
        }
        let items = preview?.items ?? model.items
        let profile = preview?.profile ?? model.profile
        var rolls: [RollInfo]?
        if profile == .film {
            let byRoll = Dictionary(grouping: items, by: \.item.folderPath)
            rolls = (preview?.rolls ?? model.rolls).map { roll in
                RollInfo(roll, frames: byRoll[roll.id]?.count ?? 0, folder: byRoll[roll.id]?.first?.folder)
            }
        }
        var safety: SafetyInfo?
        if model.source.isCard, model.phase == .ready || model.phase == .finished, !items.isEmpty {
            safety = SafetyInfo(CardSafety.evaluate(
                items, report: preview == nil ? model.report : nil, backupConfigured: settings.backup(for: profile) != nil
            ))
        }
        return SourceInfo(
            id: model.id,
            name: model.source.name,
            kind: model.source.isCard ? "card" : "folder",
            phase: phase,
            error: error,
            profile: profile.rawValue,
            items: items.count,
            files: items.reduce(0) { $0 + $1.files.count },
            bytes: items.reduce(0) { $0 + $1.item.totalSize },
            notImported: items.count { $0.status.selectedByDefault },
            conflicts: items.count { $0.status == .conflict },
            rolls: rolls,
            safety: safety,
            progress: model.progress.map { JobProgress($0) }
        )
    }

    /// A card by name or path, a source already open by path, or a folder to open. Waits
    /// until it's been read.
    func resolveSource(_ reference: String) async throws -> ImportModel {
        let wanted = reference.trimmingCharacters(in: .whitespaces)
        if let model = app.sources.first(where: { $0.source.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
            await model.waitUntilRead()
            return model
        }
        guard wanted.hasPrefix("/") || wanted.hasPrefix("~") else {
            throw CommandError(.notFound, """
                No card called “\(wanted)”. `photolib sources` lists the cards Photo Librarian sees; \
                a folder is given by its path.
                """)
        }
        let url = try Self.absolute(wanted)
        if let model = app.sources.first(where: { $0.source.url.standardizedFileURL == url }) {
            await model.waitUntilRead()
            return model
        }
        guard await Self.isAvailableFolder(url) else {
            throw CommandError(.notFound, """
                No card called “\(wanted)”, and no folder there. `photolib sources` lists the cards \
                Photo Librarian sees.
                """)
        }
        #if DEBUG
        // A test instance must never read a real card (CLAUDE.md). It sees only the cards it
        // was given, and a path — through /System/Volumes/Data, or a link — is no way round
        // that: what counts is the volume the folder is on.
        if let volume = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeURLKey]).volume,
           CardScanner.isCameraCard(volume) {
            throw CommandError(.refused, "A development build doesn't read camera cards it wasn't given: use -debugInsertCard.")
        }
        #endif
        let model = app.openFolder(url, show: false)
        await model.waitUntilRead()
        return model
    }

    /// The source, and how it would be filed as asked. Nothing changes in the window.
    private func preview(
        _ reference: String, profile: String?, rolls: [RollEdit]
    ) async throws -> (model: ImportModel, preview: ImportModel.Preview) {
        let model = try await resolveSource(reference)
        if case .failed(let message) = model.phase {
            throw CommandError(.unavailable, "Couldn't read \(model.source.name): \(message)")
        }
        var chosen: ImportProfile?
        if let profile {
            guard let parsed = ImportProfile(rawValue: profile) else {
                throw CommandError(.invalidArgument, "The profile is camera or film, not “\(profile)”.")
            }
            chosen = parsed
        }
        let edits = rolls.filter { !$0.isEmpty }
        if !edits.isEmpty, (chosen ?? model.profile) != .film {
            throw CommandError(.invalidArgument, "Roll details are for film: add --profile film.")
        }
        if !edits.isEmpty, model.isImporting {
            throw CommandError(.busy, "\(model.source.name) is importing; its rolls can't change now.")
        }
        let parsed = try edits.map(ParsedRollEdit.init)
        let preview = try await model.preview(profile: chosen) { rolls in
            for edit in parsed { try edit.apply(to: &rolls) }
        }
        return (model, preview)
    }

    func plan(_ params: PlanParams) async throws -> PlanResult {
        let (model, preview) = try await preview(params.source, profile: params.profile, rolls: params.rolls)
        let items = try select(preview.items, params.filter, rolls: preview.rolls)
        let limit = params.limit ?? 500
        let rollNames = Dictionary(preview.rolls.map { ($0.id, $0.name) }) { first, _ in first }
        let shown = limit > 0 ? Array(items.prefix(limit)) : items
        return PlanResult(
            source: sourceInfo(model, preview: preview),
            importFolder: settings.primary(for: preview.profile)?.root.path(percentEncoded: false),
            backupFolder: settings.backup(for: preview.profile)?.root.path(percentEncoded: false),
            folders: Self.folders(of: items),
            items: shown.map { PlannedItemInfo($0, roll: preview.profile == .film ? rollNames[$0.item.folderPath] : nil) },
            matched: items.count,
            truncated: shown.count < items.count
        )
    }

    func importSource(_ params: ImportParams) async throws -> Outcome<ImportResult> {
        let (model, preview) = try await preview(params.source, profile: params.profile, rolls: params.rolls)
        guard !model.isImporting else {
            throw CommandError(.busy, "\(model.source.name) is importing already. `photolib status` shows how far it's got.")
        }
        guard let primary = settings.primary(for: preview.profile) else {
            throw CommandError(.unavailable, "No import folder is set: `photolib settings set import-folder <path>`.")
        }
        let name = model.source.name
        let rollNames = Dictionary(preview.rolls.map { ($0.id, $0.name) }) { first, _ in first }
        func result(_ chosen: [PlannedItem], report: ImportReport?, safety: CardSafety?) -> ImportResult {
            let files = chosen.flatMap(\.files)
            return ImportResult(
                source: name,
                dryRun: params.dryRun,
                items: chosen.count,
                files: files.count,
                bytes: files.reduce(0) { $0 + $1.source.size },
                folders: Set(chosen.map(\.folder)).sorted(),
                planned: params.dryRun
                    ? chosen.map { PlannedItemInfo($0, roll: preview.profile == .film ? rollNames[$0.item.folderPath] : nil) }
                    : nil,
                report: report.map(ImportReportInfo.init),
                safety: safety.map(SafetyInfo.init)
            )
        }
        let previewed = try select(preview.items, params.select, rolls: preview.rolls)
        if params.dryRun || previewed.isEmpty {
            let safety = model.source.isCard && !preview.items.isEmpty
                ? CardSafety.evaluate(preview.items, report: nil, backupConfigured: settings.backup(for: preview.profile) != nil)
                : nil
            return .done(result(previewed, report: nil, safety: safety))
        }
        if preview.profile == .film {
            let folders = Set(previewed.map(\.item.folderPath))
            let today = DayKey(.now)
            if let roll = preview.rolls.first(where: { folders.contains($0.id) && $0.details.isDeveloped(after: today) }) {
                throw CommandError(.invalidArgument, """
                    \(roll.source) says it was developed on \(roll.details.developed), after today: \
                    give the day with --developed (and --roll “\(roll.source)”).
                    """)
            }
        }
        guard await Self.isAvailableFolder(primary.root) else {
            throw CommandError(.unavailable, "\(primary.driveName) isn't connected: \(primary.root.path(percentEncoded: false)) isn't there.")
        }
        guard !model.isImporting else {
            throw CommandError(.busy, "\(name) started importing meanwhile. `photolib status` shows how far it's got.")
        }
        // Now the window's import takes this filing, and the pick is made from its own plan.
        await model.prepare(preview)
        let chosen = try select(model.items, params.select, rolls: model.rolls)
        guard !chosen.isEmpty else { return .done(result(chosen, report: nil, safety: nil)) }
        let urls = Set(chosen.flatMap(\.fileURLs))
        return .job(JobWork(kind: "import", title: "Importing \(chosen.count) from \(name)") { job in
            job.onCancel = { model.cancelImport() }
            let report = await self.polling(job, { model.progress.map { JobProgress($0) } }) {
                await model.importFiles(urls)
            }
            guard let report else {
                throw CommandError(.busy, "The import didn't start: \(name) is busy.")
            }
            return result(chosen, report: report, safety: model.safety)
        })
    }

    func eject(_ ref: SourceRef) async throws -> MessageResult {
        let model = try await resolveSource(ref.source)
        guard model.source.isCard else {
            throw CommandError(.invalidArgument, "\(model.source.name) is a folder, not a card: `photolib close` closes it.")
        }
        guard !model.isImporting else {
            throw CommandError(.busy, "\(model.source.name) is importing: cancel it first, or wait.")
        }
        // Only a card that's a volume of its own: a folder standing in for one (a test
        // instance's -debugInsertCard) would take the whole drive it's on with it.
        let url = model.source.url.standardizedFileURL
        let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL
        guard volume == url else {
            throw CommandError(.refused, "\(model.source.name) isn't a volume of its own, so there's nothing to eject.")
        }
        let safety = sourceInfo(model).safety
        guard await model.eject() else {
            let reason = (model.ejectError ?? "the system said no").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            throw CommandError(.failed, "Couldn't eject \(model.source.name): \(reason).")
        }
        return MessageResult("Ejected \(model.source.name). \(safety?.message ?? "")".trimmingCharacters(in: .whitespaces))
    }

    func close(_ ref: SourceRef) throws -> MessageResult {
        let wanted = ref.source
        let url = try? Self.absolute(wanted)
        guard let model = app.sources.first(where: {
            $0.source.name.caseInsensitiveCompare(wanted) == .orderedSame || $0.source.url.standardizedFileURL == url
        }) else {
            throw CommandError(.notFound, "No source “\(wanted)” is open. `photolib sources` lists them.")
        }
        guard !model.source.isCard else {
            throw CommandError(.invalidArgument, "A card stays while it's in: `photolib eject \(model.source.name)` ejects it.")
        }
        guard !model.isImporting else {
            throw CommandError(.busy, "\(model.source.name) is importing: cancel it first, or wait.")
        }
        app.close(model)
        return MessageResult("Closed \(model.source.name). Nothing in it changed.")
    }

    // MARK: Picking

    /// The shots `spec` picks, each narrowed to its picked files.
    func select(_ items: [PlannedItem], _ spec: SelectionSpec, rolls: [FilmRoll]) throws -> [PlannedItem] {
        let picked: Set<URL>
        switch spec.mode {
        case "new": picked = Set(items.flatMap(\.defaultSelection))
        case "all": picked = Set(items.flatMap(\.fileURLs))
        default: throw CommandError(.invalidArgument, "Pick new or all, not “\(spec.mode)”.")
        }
        for day in spec.days { _ = try Self.day(day, "The day") }
        let statuses = Set(spec.statuses)
        if let unknown = statuses.first(where: { ItemStatus(rawValue: $0) == nil }) {
            throw CommandError(.invalidArgument, "“\(unknown)” isn't a status: new, partial, imported, archived or conflict.")
        }
        let rollIDs = try Set(spec.rolls.map { try Self.roll($0, in: rolls).id })
        let typed = Dictionary(spec.files.map { ($0.lowercased(), $0) }) { first, _ in first }
        let names = Set(typed.keys)
        var matchedNames = Set<String>()
        let chosen = items.compactMap { item -> PlannedItem? in
            guard spec.days.isEmpty || spec.days.contains(item.item.capture.dayKey.description),
                  rollIDs.isEmpty || rollIDs.contains(item.item.folderPath),
                  statuses.isEmpty || statuses.contains(item.status.rawValue)
            else { return nil }
            var urls = picked
            if !names.isEmpty {
                let base = item.item.name.lowercased()
                if names.contains(base) {
                    matchedNames.insert(base)
                } else {
                    let files = item.files.filter { names.contains($0.source.name.lowercased()) }
                    matchedNames.formUnion(files.map { $0.source.name.lowercased() })
                    urls = picked.intersection(files.map(\.source.url))
                }
            }
            return item.restricted(to: urls)
        }
        if let missing = names.subtracting(matchedNames).sorted().first {
            throw CommandError(.notFound, "Nothing called “\(typed[missing] ?? missing)” here, or it isn't one of the shots picked.")
        }
        return chosen
    }

    nonisolated static func roll(_ reference: String, in rolls: [FilmRoll]) throws -> FilmRoll {
        let wanted = reference.lowercased()
        let match = rolls.first { $0.id.lowercased() == wanted || $0.name.lowercased() == wanted }
            ?? rolls.first { URL(filePath: $0.id).lastPathComponent.lowercased() == wanted }
        guard let match else {
            let names = rolls.map(\.source).joined(separator: ", ")
            throw CommandError(.notFound, "No roll “\(reference)”. The rolls are: \(names.isEmpty ? "none" : names).")
        }
        return match
    }

    static func folders(of items: [PlannedItem]) -> [PlanFolderInfo] {
        Dictionary(grouping: items, by: \.folder)
            .map { folder, items in
                PlanFolderInfo(
                    folder: folder,
                    items: items.count,
                    bytes: items.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.source.size } },
                    statuses: Dictionary(grouping: items, by: \.status.rawValue).mapValues(\.count)
                )
            }
            .sorted { $0.folder < $1.folder }
    }
}

/// A roll edit with its dates read, so a mistyped one is found before anything changes.
struct ParsedRollEdit {
    let roll: String?
    /// Empty: back to the name its details give it.
    let name: String?
    let developed: DayKey?
    let camera: String??
    let stock: String??
    let push: Int??
    let labRoll: String??
    let shotFrom: DayKey??
    let shotTo: DayKey??

    init(_ edit: RollEdit) throws {
        roll = edit.roll
        name = edit.name?.trimmingCharacters(in: .whitespaces)
        developed = try edit.developed.map { try CommandServer.day($0, "The development day") }
        // An empty value clears what was there.
        camera = edit.camera.map(Self.cleared)
        stock = edit.stock.map(Self.cleared).map { $0.map { FilmStock.known(named: $0)?.title ?? $0 } }
        push = try edit.push.map { text in
            let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
            guard !text.isEmpty else { return nil }
            guard let stops = Int(text.hasPrefix("+") ? String(text.dropFirst()) : text), (-3...3).contains(stops) else {
                throw CommandError(.invalidArgument, "The push “\(text)” isn't stops from -3 to +3, like +1.")
            }
            return stops == 0 ? nil : stops
        }
        labRoll = edit.labRoll.map(Self.cleared)
        shotFrom = try edit.shotFrom.map { $0.isEmpty ? nil : try CommandServer.day($0, "The first day shot") }
        shotTo = try edit.shotTo.map { $0.isEmpty ? nil : try CommandServer.day($0, "The last day shot") }
    }

    private static func cleared(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    func apply(to rolls: inout [FilmRoll]) throws {
        let ids = try roll.map { [try CommandServer.roll($0, in: rolls).id] } ?? rolls.map(\.id)
        if let name, !name.isEmpty, ids.count > 1 {
            throw CommandError(.invalidArgument, "A name is for one roll: pick it with --roll.")
        }
        for index in rolls.indices where ids.contains(rolls[index].id) {
            if let name { rolls[index].name = name }
            apply(to: &rolls[index].details)
        }
    }

    func apply(to details: inout FilmDetails) {
        if let developed { details.developed = developed }
        if let camera { details.camera = camera }
        if let stock { details.stock = stock }
        if let push { details.push = push }
        if let labRoll { details.labRoll = labRoll }
        if let shotFrom { details.shotFrom = shotFrom }
        if let shotTo { details.shotTo = shotTo }
    }
}

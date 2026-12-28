import Foundation
import PhotoLibrarianCore

/// Lightroom Classic: the line of imports its plug-in adds to the catalog, and the plug-in.
/// The app only keeps the line. Lightroom writes its own catalog.
extension CommandServer {
    func lightroomStatus() async throws -> LightroomStatusResult {
        let lightroom = app.lightroom
        await lightroom.refreshNow()
        var plugIn = lightroom.plugIn
        plugIn.note = lightroom.connectionNote
        return LightroomStatusResult(
            enabled: lightroom.isEnabled,
            counts: lightroom.counts,
            refusedFiles: try await lightroom.refusedFiles(limit: 20).map(LightroomFileInfo.init),
            plugIn: plugIn,
            lightroomRunning: lightroom.isLightroomRunning,
            lastAskedAt: lightroom.lastAsked,
            catalog: lightroom.catalog,
            jpegsAreSeparatePhotos: lightroom.jpegsAreSeparatePhotos,
            connection: lightroom.connection
        )
    }

    func lightroomPending(_ params: LightroomPendingParams) async throws -> LightroomPendingResult {
        try await app.lightroom.offer(limit: params.limit ?? 25, catalog: params.catalog, plugIn: params.plugIn)
    }

    func lightroomAdded(_ params: LightroomReportParams) async throws -> MessageResult {
        let count = try await app.lightroom.added(params.ids)
        return MessageResult("\(count) of \(params.ids.count) now in Lightroom.")
    }

    func lightroomRefused(_ params: LightroomReportParams) async throws -> MessageResult {
        let reason = params.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let count = try await app.lightroom.refused(params.ids, reason: reason.isEmpty ? "Lightroom gave no reason." : reason)
        return MessageResult("\(count) of \(params.ids.count) kept as refused. `photolib lightroom retry` offers them again.")
    }

    func lightroomRetry() async throws -> MessageResult {
        let count = try await app.lightroom.retry()
        return MessageResult(count == 0 ? "Lightroom hasn't refused anything." : "\(count) offered to Lightroom again.")
    }

    /// An earlier import's files, put in line.
    func lightroomQueue(_ params: SessionParams) async throws -> MessageResult {
        let sessions = try store.sessions()
        let wanted = params.session.lowercased()
        let matches = wanted == "latest" ? Array(sessions.prefix(1)) : sessions.filter { $0.session.id.lowercased().hasPrefix(wanted) }
        guard let summary = matches.first else {
            throw CommandError(.notFound, "No import “\(params.session)”. `photolib history` lists them.")
        }
        guard matches.count == 1 else {
            throw CommandError(.invalidArgument, "“\(params.session)” is the start of \(matches.count) imports' ids: give more of it.")
        }
        let count = try await app.lightroom.queue(session: summary.session.id)
        let name = "the import from \(summary.session.sourceName) of \(summary.session.startedAt.formatted(date: .abbreviated, time: .shortened))"
        var message = count == 0
            ? "Nothing of \(name) to put in line: Lightroom was told about all of it, or the files have gone."
            : "\(count) files of \(name) put in line for Lightroom."
        if !app.lightroom.isEnabled { message += " They wait: add-imports-to-lightroom is off." }
        return MessageResult(message)
    }

    func lightroomInstall(_ params: LightroomInstallParams) throws -> LightroomPlugInInfo {
        do {
            return try app.lightroom.install(to: try params.to.map(Self.absolute))
        } catch let error as LightroomPlugIn.InstallError {
            throw CommandError(.unavailable, error.localizedDescription)
        }
    }
}

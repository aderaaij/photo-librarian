import Darwin
import Foundation
import Testing
@testable import PhotoLibrarianCore
@testable import PhotolibCLI

/// `photolib`'s side of things that doesn't need the app: the socket, the wire format,
/// and reading what's typed.
struct CommandSocketTests {
    /// A socket's path has to fit in 104 bytes, so not under the temporary folder.
    private func socketPath() -> String {
        "/tmp/photolib-test-\(UUID().uuidString.prefix(8)).sock"
    }

    @Test func aRequestGetsItsProgressAndItsResult() async throws {
        let path = socketPath()
        let listener = try CommandListener(path: path) { connection in
            Task {
                let request = try await connection.readRequest()
                let head = try CommandProtocol.decoder().decode(CommandHead.self, from: request)
                let progress = CommandReply<NoParams>(type: .progress, job: "j1", progress: JobProgress(stage: "copying", done: 1, total: 2))
                connection.send(try CommandProtocol.encoder().encode(progress))
                connection.send(try CommandProtocol.encoder().encode(CommandReply(type: .result, result: MessageResult("did \(head.method)"))))
                connection.close()
            }
        }
        defer { listener.stop() }

        let client = try CommandClientConnection(path: path)
        try client.send(CommandProtocol.encoder().encode(CommandRequest(method: "status", params: NoParams())))
        let first = try #require(try client.readLine())
        let progress = try CommandProtocol.decoder().decode(CommandReply<MessageResult>.self, from: first)
        #expect(progress.type == .progress)
        #expect(progress.progress?.done == 1)
        let second = try #require(try client.readLine())
        let result = try CommandProtocol.decoder().decode(CommandReply<MessageResult>.self, from: second)
        #expect(result.result?.message == "did status")
        #expect(try client.readLine() == nil)
    }

    @Test func theSocketIsTheUsersAlone() throws {
        let path = socketPath()
        let listener = try CommandListener(path: path) { $0.close() }
        defer { listener.stop() }
        let mode = try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode & 0o077 == 0)
    }

    @Test func aSecondListenerDoesntTakeOverALiveSocket() throws {
        let path = socketPath()
        let listener = try CommandListener(path: path) { $0.close() }
        defer { listener.stop() }
        #expect(throws: CommandSocketError.inUse(path)) {
            _ = try CommandListener(path: path) { $0.close() }
        }
    }

    @Test func aStaleSocketIsReplaced() throws {
        let path = socketPath()
        // What a crashed copy of the app leaves: a socket file nobody answers on.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: Array(path.utf8))
        }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(!CommandClientConnection.isListening(at: path))

        let listener = try CommandListener(path: path) { $0.close() }
        defer { listener.stop() }
        #expect(CommandClientConnection.isListening(at: path))
    }

    @Test func aFileThatIsntASocketIsLeftAlone() throws {
        let path = socketPath()
        FileManager.default.createFile(atPath: path, contents: Data("keep me".utf8))
        defer { unlink(path) }
        #expect(throws: CommandSocketError.notASocket(path)) {
            _ = try CommandListener(path: path) { $0.close() }
        }
        #expect(FileManager.default.contents(atPath: path) == Data("keep me".utf8))
    }

    @Test func stoppingLeavesASocketThatIsntItsOwn() throws {
        let path = socketPath()
        let first = try CommandListener(path: path) { $0.close() }
        // Another copy of the app has its own socket here now.
        unlink(path)
        let second = try CommandListener(path: path) { $0.close() }
        defer { second.stop() }
        first.stop()
        usleep(200_000)
        #expect(CommandClientConnection.isListening(at: path))
    }

    @Test func aLongLineIsReadWhole() throws {
        let path = socketPath()
        let long = Data(repeating: UInt8(ascii: "x"), count: 3 << 20)
        let listener = try CommandListener(path: path) { connection in
            connection.send(long)
            connection.close()
        }
        defer { listener.stop() }
        let client = try CommandClientConnection(path: path)
        #expect(try client.readLine() == long)
        #expect(try client.readLine() == nil)
    }

    @Test func stoppingRemovesTheSocket() throws {
        let path = socketPath()
        let listener = try CommandListener(path: path) { $0.close() }
        listener.stop()
        // The cancel handler runs on the listener's queue.
        for _ in 0..<50 where FileManager.default.fileExists(atPath: path) { usleep(20_000) }
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(throws: CommandSocketError.notListening(path)) { _ = try CommandClientConnection(path: path) }
    }

    @Test func aPathTooLongForASocketIsRefused() {
        let path = "/tmp/" + String(repeating: "x", count: 120)
        #expect(throws: CommandSocketError.pathTooLong(path)) {
            _ = try CommandListener(path: path) { $0.close() }
        }
    }
}

struct CommandWireTests {
    @Test func jsonValuesKeepTheirTypes() throws {
        let value = try JSONValue(encoding: ["count": JSONValue.number(3), "on": .bool(true), "ratio": .number(0.5), "name": .string("x")])
        let text = String(decoding: try CommandProtocol.encoder().encode(value), as: UTF8.self)
        #expect(text == #"{"count":3,"name":"x","on":true,"ratio":0.5}"#)
        #expect(try CommandProtocol.decoder().decode(JSONValue.self, from: Data("true".utf8)) == .bool(true))
        #expect(try CommandProtocol.decoder().decode(JSONValue.self, from: Data("1".utf8)) == .number(1))
    }

    @Test func aJobsResultReadsBackAsWhatItWas() throws {
        let result = MessageResult("hello")
        let job = JobInfo(id: "j1", kind: "import", title: "t", state: .finished, startedAt: .now, result: try JSONValue(encoding: result))
        let decoded = try CommandProtocol.decoder().decode(JobInfo.self, from: try CommandProtocol.encoder().encode(job))
        #expect(try decoded.result?.decode(as: MessageResult.self) == result)
    }

    @Test func withoutWaitingAJobCommandAnswersWithTheJobOrItsResult() throws {
        let job = JobInfo(id: "j2", kind: "import", title: "Importing", state: .running, startedAt: .now)
        let asJob = try CommandProtocol.decoder().decode(JobOrResult<MessageResult>.self, from: try CommandProtocol.encoder().encode(job))
        #expect(asJob.job?.id == "j2")
        let asResult = try CommandProtocol.decoder().decode(
            JobOrResult<MessageResult>.self, from: try CommandProtocol.encoder().encode(MessageResult("nothing to do"))
        )
        #expect(asResult.job == nil)
        #expect(asResult.result?.message == "nothing to do")
    }

    @Test func anErrorReplyCarriesItsCode() throws {
        let reply = CommandReply<NoParams>(type: .error, error: CommandError(.notFound, "No card"))
        let decoded = try CommandProtocol.decoder().decode(CommandReply<StatusResult>.self, from: try CommandProtocol.encoder().encode(reply))
        #expect(decoded.type == .error)
        #expect(decoded.error == CommandError(.notFound, "No card"))
        #expect(decoded.result == nil)
    }

    @Test func aDayIsReadStrictly() {
        #expect(DayKey(text: "2026-09-25") == DayKey(year: 2026, month: 9, day: 25))
        #expect(DayKey(text: "2026-13-01") == nil)
        #expect(DayKey(text: "25-09-2026") == nil)
        #expect(DayKey(text: "2026-09") == nil)
    }

    @Test func aQueryThatNarrowsNothingIsTheWholeLibrary() {
        #expect(!PhotosQuery().isNarrowed)
        #expect(!PhotosQuery(oldestFirst: true, offset: 10).isNarrowed)
        #expect(PhotosQuery(ids: ["a"]).isNarrowed)
        #expect(PhotosQuery(archive: "onBothDrives").isNarrowed)
        #expect(PhotosQuery(limit: 5).isNarrowed)
    }

    @Test func anEditHasToPickAssetsNotAKindOfAsset() {
        #expect(!PhotosQuery(media: "photo").picksAssets)
        #expect(!PhotosQuery(favorites: true).picksAssets)
        #expect(!PhotosQuery(archive: "notImported").picksAssets)
        #expect(PhotosQuery(from: "2025-08-01").picksAssets)
        #expect(PhotosQuery(name: "IMG_1*").picksAssets)
        #expect(PhotosQuery(limit: 3).picksAssets)
    }
}

struct PhotolibParsingTests {
    @Test func durations() throws {
        #expect(try Parse.duration("+1h30m") == 5400)
        #expect(try Parse.duration("-2d") == -172_800)
        #expect(try Parse.duration("90s") == 90)
        #expect(try Parse.duration("-3600") == -3600)
        #expect(throws: (any Error).self) { try Parse.duration("1h30") }
        #expect(throws: (any Error).self) { try Parse.duration("soon") }
        #expect(throws: (any Error).self) { try Parse.duration("+") }
    }

    @Test func places() throws {
        #expect(try Parse.coordinate("38.7223,-9.1393") == CoordinateInfo(latitude: 38.7223, longitude: -9.1393))
        #expect(try Parse.coordinate("-33.86, 151.21") == CoordinateInfo(latitude: -33.86, longitude: 151.21))
        #expect(throws: (any Error).self) { try Parse.coordinate("91,0") }
        #expect(throws: (any Error).self) { try Parse.coordinate("Lisbon") }
    }

    @Test func datesAreLocalUnlessTheySayOtherwise() throws {
        let local = try Parse.date("2025-08-04 21:14")
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: local)
        #expect([parts.year, parts.month, parts.day, parts.hour, parts.minute] == [2025, 8, 4, 21, 14])
        #expect(try Parse.date("2025-08-04T21:14:03+01:00") == Date(timeIntervalSince1970: 1_754_338_443))
        #expect(throws: (any Error).self) { try Parse.date("yesterday") }
    }

    @Test func globalOptionsCanComeBeforeTheCommand() {
        #expect(Photolib.hoistingGlobalOptions(["--json", "--socket", "/tmp/x", "status"]) == ["status", "--json", "--socket", "/tmp/x"])
        #expect(Photolib.hoistingGlobalOptions(["-q", "mirrors", "run"]) == ["mirrors", "run", "-q"])
        #expect(Photolib.hoistingGlobalOptions(["plan", "FUJI", "--json"]) == ["plan", "FUJI", "--json"])
        #expect(Photolib.hoistingGlobalOptions(["--json"]) == ["--json"])
    }

    @Test func negativeValuesAreValuesNotOptions() throws {
        let edit = try Photos.Edit.parse(["--day", "2025-08-04", "--shift", "-1h", "--location", "-33.86,151.21"])
        #expect(edit.shift == "-1h")
        #expect(edit.location == "-33.86,151.21")
    }

    @Test func theManualCoversEveryCommand() {
        let manual = Manual.markdown()
        for (path, _) in Manual.commands(Photolib.self, path: ["photolib"]) where path.count > 1 {
            #expect(manual.contains("### `\(path.joined(separator: " "))`"), "\(path.joined(separator: " ")) isn't in the manual")
        }
        #expect(manual.contains("## Exit status"))
    }
}

import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// What goes into the model, and when it's kept, without the model itself.
struct SigLIP2Tests {
    /// Tokens for `▁`, a few letters and what they merge into; the rest of a real one is more of
    /// the same. `é` isn't in it, and its bytes are. The last two are one character to Unicode.
    private static let small = Data(#"""
        {"padding": {"pad_id": 0}, "added_tokens": [{"id": 0, "content": "<pad>"}],
         "model": {"type": "BPE", "vocab": {
           "<pad>": 0, "<eos>": 1, "<unk>": 3, "▁": 4, "a": 5, "b": 6, "ab": 7, "▁a": 8, "▁ab": 9, "\"": 10,
           "<0xC3>": 11, "<0xA9>": 12, "bb": 13, "\#u{8C48}": 14, "\#u{F900}": 15},
         "merges": [["b", "b"], ["▁", "a"], ["a", "b"], ["▁a", "b"]]}}
        """#.utf8)

    @Test func theMergeThatComesFirstInTheListIsMadeFirst() throws {
        let tokenizer = try GemmaTokenizer(json: Self.small)
        #expect(tokenizer.tokens("ab") == [7])
        #expect(tokenizer.tokens(" ab") == [9])
        // `bb` before `ab`, though it's further on.
        #expect(tokenizer.tokens("abb") == [5, 13])
        #expect(tokenizer.tokens("é\"") == [11, 12, 10])
        #expect(tokenizer.tokens("\u{8C48}\u{F900}") == [14, 15])
        #expect(tokenizer.tokens("") == [])
    }

    @Test func aLineIsLowerCaseEndedAndFilledUp() throws {
        let tokenizer = try GemmaTokenizer(json: Self.small)
        #expect(tokenizer.line("  AB \n ab ", length: 5) == [7, 9, 1, 0, 0])
        #expect(tokenizer.line("a a a a a a", length: 4) == [5, 8, 8, 1])
    }

    @Test func somethingElseIsntATokenizer() {
        #expect(throws: GemmaTokenizer.Problem.self) { try GemmaTokenizer(json: Data("{}".utf8)) }
        #expect(throws: GemmaTokenizer.Problem.self) { try GemmaTokenizer(json: Data(#"{"vocab": {"a": 1}}"#.utf8)) }
    }

    /// Worked out by hand: 512 pixels to 256 weighs four pixels 1, 3, 3, 1; at the edge, three.
    @Test func shrinkingWeighsWhatFallsUnderAPixel() {
        var row = [UInt8](repeating: 0, count: 512 * 4)
        row[0] = 80
        row[4 * 4] = 80
        let shrunk = SigLIP2Encoder.shrunk(row, width: 512, height: 1)

        #expect(shrunk.count == 256 * 4)
        // Pixel 0 is the first pixel's 3 of 3 + 3 + 1; pixels 1 and 2 have the fifth's 1 and 3 of 8.
        #expect([shrunk[0], shrunk[4], shrunk[8], shrunk[12]] == [34, 10, 30, 0])
    }

    /// The whole picture in the square, upright, its colours apart and from -1 to 1.
    @Test func aPictureIsSqueezedNotCropped() throws {
        let context = Picture.canvas(640, 400)
        // Drawn from the bottom left: red at the top, blue at the bottom, a green strip at the left.
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 200, width: 640, height: 200))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 200))
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 400))
        let pixels = try SigLIP2Encoder.pixels(of: context.makeImage()!)
        func colour(_ x: Int, _ y: Int) -> [Float] { (0..<3).map { pixels[$0 * 256 * 256 + y * 256 + x].rounded() } }

        #expect(pixels.count == 3 * 256 * 256)
        #expect(colour(128, 20) == [1, -1, -1])
        #expect(colour(128, 235) == [-1, -1, 1])
        // A tenth of the width, which a crop to a square would leave out.
        #expect(colour(12, 128) == [-1, 1, -1])
        #expect(colour(40, 20) == [1, -1, -1])
    }

    @Test func aFolderSaysWhatItLacks() throws {
        let scratch = try Scratch()
        let folder = PhotoModelFolder(url: scratch.path("model"), compiled: scratch.path("compiled"))
        #expect(folder.state == .missing)

        _ = try scratch.folder("model")
        #expect(folder.state == .incomplete(PhotoModelFolder.files.map(\.path)))
        // Half a copy.
        try Data(count: 10).write(to: folder.url.appending(path: PhotoModelFolder.tokenizer))
        #expect(folder.state == .incomplete(PhotoModelFolder.files.map(\.path)))
    }

    @Test func whatsLargeIsMadeOnceAndLetGoOf() async throws {
        let made = Mutex(0)
        let kept = KeptWhileUsed(for: .milliseconds(200)) {
            try await Task.sleep(for: .milliseconds(20))
            return made.withLock { $0 += 1; return $0 }
        }
        async let first = kept.value()
        async let second = kept.value()
        #expect(try await [first, second] == [1, 1])
        #expect(try await kept.value() == 1)
        try await Task.sleep(for: .seconds(1))
        #expect(try await kept.value() == 2)
    }

    @Test func whatFailedIsTriedAgain() async throws {
        let tries = Mutex(0)
        let kept = KeptWhileUsed<Int> {
            let number = tries.withLock { $0 += 1; return $0 }
            if number == 1 { throw CocoaError(.fileReadUnknown) }
            return number
        }
        await #expect(throws: CocoaError.self) { try await kept.value() }
        #expect(try await kept.value() == 2)
    }
}

/// With the model itself, when `PL_PHOTO_MODEL` is the folder its files are in (`PhotoModelFolder`);
/// skipped otherwise.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PL_PHOTO_MODEL"] != nil))
struct RealPhotoModelTests {
    /// One for every test: compiling it and readying the Neural Engine takes a while.
    private static let folder = PhotoModelFolder(
        url: URL(filePath: ProcessInfo.processInfo.environment["PL_PHOTO_MODEL"] ?? "/nonexistent", directoryHint: .isDirectory),
        compiled: URL.temporaryDirectory.appending(path: "PhotoLibrarianTests-models", directoryHint: .isDirectory)
    )
    private static let encoder = SigLIP2Encoder(folder: folder)

    private func similarity(_ a: [Float], _ b: [Float]) -> Float {
        zip(UnitVector.scaled(a, to: 1), UnitVector.scaled(b, to: 1)).reduce(0) { $0 + $1.0 * $1.1 }
    }

    @Test func everyFileIsThere() {
        #expect(Self.folder.state == .ready)
    }

    /// Against the ids in the tests of Hugging Face's own Gemma tokenizer, which has this vocabulary
    /// (`tests/models/gemma/test_tokenization_gemma.py` in `transformers`).
    @Test func tokensAreGemmas() throws {
        let tokenizer = try GemmaTokenizer(json: Data(contentsOf: Self.folder.url.appending(path: PhotoModelFolder.tokenizer)))
        #expect(tokenizer.tokens("This is a test") == [1596, 603, 476, 2121])
        #expect(tokenizer.tokens("A sample test") == [235280, 6453, 2121])
        #expect(tokenizer.tokens("生活的真谛是") == [122182, 235710, 245467, 235427])
        #expect(tokenizer.tokens("Hi  Hello") == [2151, 139, 4521])
        #expect(tokenizer.tokens("Hi   Hello") == [2151, 140, 4521])
        #expect(tokenizer.tokens(" Hello") == [25957])
        #expect(tokenizer.tokens(" ") == [235248])
        #expect(tokenizer.tokens(String(repeating: " ", count: 47)) == [168, 153])
        #expect(tokenizer.tokens(" expenditureog") == [30112, 869])
    }

    @Test func aPictureIsNearestItsOwnDescription() async throws {
        let pictures = [
            (Picture.sign("PADARIA CENTRAL"), "a sign that says padaria central"),
            (Picture.shapes(seed: 3), "overlapping coloured circles"),
        ]
        for (picture, words) in pictures {
            let photo = try await Self.encoder.vector(of: Thumbnail(cgImage: picture))
            let own = similarity(photo, try await Self.encoder.vector(of: words))
            #expect(photo.count == 768)
            for (_, other) in pictures where other != words {
                #expect(own > similarity(photo, try await Self.encoder.vector(of: other)))
            }
            #expect(own > similarity(photo, try await Self.encoder.vector(of: "a dog on a beach")))
        }
    }

    /// What a photo costs, on this Mac: `PL_PHOTO_MODEL=… PL_MEASURE_PHOTO_MODEL=200 swift test
    /// --filter measurePhotoModel`, as a release build for the app's speed (see `measureSearch`).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PL_MEASURE_PHOTO_MODEL"] != nil))
    func measurePhotoModel() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PL_MEASURE_PHOTO_MODEL"] ?? "") ?? 200
        let encoder = SigLIP2Encoder(folder: Self.folder)
        let clock = ContinuousClock()
        let pictures = (0..<count).map { Thumbnail(cgImage: Picture.shapes(seed: UInt64($0))) }
        let before = Self.footprint()
        let first = try await clock.measure { _ = try await encoder.vector(of: pictures[0]) }
        let (cpu, began) = (Self.processorTime(), clock.now)
        var times: [Duration] = []
        for picture in pictures { times.append(try await clock.measure { _ = try await encoder.vector(of: picture) }) }
        let used = (Self.processorTime() - cpu) / Double(count) * 1000
        let mean = (clock.now - began) / count
        let prepared = try clock.measure { for picture in pictures { _ = try SigLIP2Encoder.pixels(of: picture.cgImage) } } / count
        times.sort()
        let photos = Self.footprint()
        let firstWords = try await clock.measure { _ = try await encoder.vector(of: "red bike in the snow") }
        let words = try await clock.measure { _ = try await encoder.vector(of: "a dog on a beach") }
        print("""
            MODEL first photo \(first); then mean \(mean), of which \(prepared) preparing, median \(times[count / 2]), \
            slowest \(times[count - 1]), processor \(used) ms; first words \(firstWords), then \(words); \
            memory \(before) MB before, \(photos) with photos, \(Self.footprint()) with words
            """)
    }

    /// Megabytes, as Activity Monitor counts them.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
            }
        }
        return Int(info.phys_footprint / 1_000_000)
    }

    private static func processorTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

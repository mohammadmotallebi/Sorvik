import Foundation
import Testing
@testable import SorvikCore

/// Wrong names, rarer kinds and the 7-Zip fallback. Archives are made in temp folders.
@Suite struct ArchiveFormatsTests {
    static let plain = ArchiveTools()
    static let sevenZip = ArchiveTools.find().sevenZip

    /// A ZIP that says its one file uses `method` (9 = Deflate64), which is enough for the reader's check.
    static func zip(method: UInt8) -> Data {
        var data = ArchivesTests.storedZip([("a.txt", "x")])
        let bytes = [UInt8](data)
        let central = (0..<bytes.count - 4).first { bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4b && bytes[$0 + 2] == 0x01 && bytes[$0 + 3] == 0x02 }!
        data[central + 10] = method
        return data
    }

    @Test func knowsMoreEndings() {
        func f(_ name: String) -> ArchiveFormat? { ArchiveFormat.detect(URL(fileURLWithPath: "/tmp/" + name)) }
        #expect(f("a.Z") == .compress && f("a.tar.Z") == .tar && f("a.lzma") == .lzma && f("a.tlz") == .tar)
        #expect(f("a.deb") == .ar && f("a.rpm") == .rpm && f("a.wim") == .other && f("setup.exe") == .other)
        #expect(f("a.zip")?.isCommon == true && f("setup.exe")?.isCommon == false)
        #expect(ArchiveFormat.baseName(URL(fileURLWithPath: "/tmp/src.tar.Z")) == "src")
    }

    @Test func findsTheKindFromTheFirstBytes() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let noEnding = dir.url.appendingPathComponent("download")
        try ArchivesTests.storedZip([("a.txt", "x")]).write(to: noEnding)
        #expect(ArchiveFormat.sniff(noEnding) == .zip && ArchiveFormat.looksLikeArchive(noEnding))

        // a tar.gz and a plain .gz, both with a misleading name
        let tgz = dir.url.appendingPathComponent("backup.zip")
        try shell("/usr/bin/tar", ["-czf", tgz.path, "-C", dir.url.path, "Sample"])
        #expect(await ArchiveFormat.identify(tgz, tools: Self.plain) == .tarGz)
        let gz = dir.url.appendingPathComponent("notes.bin")
        try shell("/bin/sh", ["-c", "gzip -c \"$0\" > \"$1\"", sample.appendingPathComponent("a.txt").path, gz.path])
        #expect(await ArchiveFormat.identify(gz, tools: Self.plain) == .gzip)

        let text = dir.url.appendingPathComponent("notes.txt")
        try "just text".write(to: text, atomically: true, encoding: .utf8)
        #expect(ArchiveFormat.sniff(text) == nil && !ArchiveFormat.looksLikeArchive(text))
        // the name is right, so it stays
        let named = dir.url.appendingPathComponent("Sample.tar.gz")
        try FileManager.default.copyItem(at: tgz, to: named)
        #expect(await ArchiveFormat.identify(named, tools: Self.plain) == .tarGz)
    }

    @Test func opensArchivesWithAWrongName() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let wrong = dir.url.appendingPathComponent("backup.zip")
        try shell("/usr/bin/tar", ["-czf", wrong.path, "-C", dir.url.path, "Sample"])
        let listing = try await ArchiveReader(tools: Self.plain).list(wrong)
        #expect(listing.format == .tarGz && listing.files.count == 5)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out)
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "sub/rand.bin"))

        // no ending at all: the folder can't take the file's own name
        let bare = dir.url.appendingPathComponent("download")
        try ArchivesTests.storedZip([("a.txt", "x")]).write(to: bare)
        let second = try await ArchiveExtractor(tools: Self.plain).extract(try await ArchiveReader(tools: Self.plain).list(bare))
        #expect(second.url.lastPathComponent == "download 2")
        #expect(FileManager.default.fileExists(atPath: second.url.appendingPathComponent("a.txt").path))
    }

    @Test func unknownFilesAreRefused() async throws {
        let dir = try TempDir()
        let text = dir.url.appendingPathComponent("notes.txt")
        try "just text".write(to: text, atomically: true, encoding: .utf8)
        await #expect(throws: ArchiveError.unknownFormat) { try await ArchiveReader(tools: Self.plain).list(text) }
        await #expect(throws: ArchiveError.unknownFormat) { try await ArchiveReader(tools: Self.plain).list(dir.url) }
        // 7-Zip gets a try, and says no too
        if Self.sevenZip != nil {
            await #expect(throws: ArchiveError.unknownFormat) { try await ArchiveReader().list(text) }
        }
    }

    @Test func compressFiles() async throws {
        let dir = try TempDir()
        let text = dir.url.appendingPathComponent("notes.txt")
        try String(repeating: "hello archive\n", count: 500).write(to: text, atomically: true, encoding: .utf8)
        try shell("/bin/sh", ["-c", "/usr/bin/compress -c \"$0\" > \"$0.Z\"", text.path])
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let listing = try await ArchiveReader(tools: Self.plain).list(URL(fileURLWithPath: text.path + ".Z"))
        #expect(listing.format == .compress)
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out)
        #expect(FileManager.default.contentsEqual(atPath: done.url.appendingPathComponent("notes.txt").path, andPath: text.path))
    }

    @Test func rarerKindsNeedSevenZip() async throws {
        let dir = try TempDir()
        for name in ["a.wim", "a.lzma"] {
            let url = dir.url.appendingPathComponent(name)
            try Data([1, 2, 3]).write(to: url)
            await #expect(throws: ArchiveError.needsTool("7-Zip")) { try await ArchiveReader(tools: Self.plain).list(url) }
        }
    }

    @Test func seesZipMethodsOnlySevenZipUnpacks() async throws {
        let dir = try TempDir()
        let odd = dir.url.appendingPathComponent("odd.zip")
        try Self.zip(method: 9).write(to: odd)
        #expect(ZipInspector.look(odd).needsSevenZip)
        let fine = dir.url.appendingPathComponent("fine.zip")
        try Self.zip(method: 8).write(to: fine)
        #expect(!ZipInspector.look(fine).needsSevenZip)
        let listing = try await ArchiveReader(tools: Self.plain).list(odd)
        #expect(listing.someNeedSevenZip && listing.warnings.contains(.someNeed7Zip) && !listing.viaSevenZip)
    }

    @Test func splitsSevenZipOutput() {
        let text = "Listing archive: a.wim\n\n--\nPath = a.wim\nType = wim\nPhysical Size = 10\n\n----------\nPath = src\nFolder = +\nSize = \n\nPath = src/a.txt\nFolder = -\nSize = 5\n"
        let (header, body) = ArchiveReader.splitSevenZip(text)
        #expect(header.contains("Type = wim"))
        #expect(ArchiveReader.parseSevenZip(body).entries.map(\.path) == ["src", "src/a.txt"])
        #expect(ArchiveReader.splitSevenZip("ERROR: nope").entries.isEmpty)
    }

    /// Makes `name` from the sample folder with 7-Zip. Adds big.txt first: 7-Zip only stores files that don't shrink.
    static func make(_ name: String, _ options: [String], in dir: TempDir) throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        let lines = (0..<20_000).map { "line \($0) of a file that packs well\n" }.joined()
        try lines.write(to: dir.url.appendingPathComponent("Sample/big.txt"), atomically: true, encoding: .utf8)
        try shell("/bin/sh", ["-c", "cd \"$0\" && exec \"$@\"", dir.url.path, sevenZip!.path, "a"] + options + [url.path, "Sample"])
        return url
    }

    @Test(.enabled(if: sevenZip != nil))
    func deflate64ZipOpensWithSevenZip() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let zip = try Self.make("big.zip", ["-tzip", "-mm=Deflate64"], in: dir)
        let listing = try await ArchiveReader().list(zip)
        #expect(listing.viaSevenZip && listing.format == .zip && !listing.someNeedSevenZip)
        #expect(listing.files.count == 6)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let done = try await ArchiveExtractor().extract(listing, into: out)
        #expect(done.failed.isEmpty)
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "big.txt"))
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "sub/rand.bin"))
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "sub/ünï ç.txt"))
    }

    /// The list came from macOS's tools, they can't unpack the files, and 7-Zip picks up what's left.
    @Test(.enabled(if: sevenZip != nil))
    func sevenZipUnpacksWhatBsdtarCouldNot() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let zip = try Self.make("big.zip", ["-tzip", "-mm=Deflate64"], in: dir)
        let listing = try await ArchiveReader(tools: Self.plain).list(zip)
        #expect(!listing.viaSevenZip && listing.someNeedSevenZip)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let done = try await ArchiveExtractor().extract(listing, into: out)
        #expect(done.failed.isEmpty, "\(done.failed)")
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "big.txt"))
        #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "a.txt"))

        // without 7-Zip the broken files are left out and named
        let out2 = dir.url.appendingPathComponent("out2", isDirectory: true)
        try FileManager.default.createDirectory(at: out2, withIntermediateDirectories: true)
        let partial = try? await ArchiveExtractor(tools: Self.plain).extract(listing, into: out2)
        #expect(partial?.failed == ["Sample/big.txt"])
        #expect(partial.map { ArchivesTests.same($0.url.appendingPathComponent("Sample"), sample, "sub/rand.bin") } == true)
    }

    @Test(.enabled(if: sevenZip != nil))
    func wimOpensWithSevenZip() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let wim = try Self.make("image.wim", ["-twim"], in: dir)
        // also under a name that says nothing
        let bare = dir.url.appendingPathComponent("image.bin")
        try FileManager.default.copyItem(at: wim, to: bare)
        for url in [wim, bare] {
            let listing = try await ArchiveReader().list(url)
            #expect(listing.format == .other && listing.kind == "WIM" && listing.viaSevenZip)
            #expect(listing.needsScanAfterExtract)
            let done = try await ArchiveExtractor().extract(listing)
            #expect(done.failed.isEmpty)
            #expect(ArchivesTests.same(done.url.appendingPathComponent("Sample"), sample, "sub/rand.bin"))
        }
    }

    @Test(.enabled(if: sevenZip != nil))
    func sevenZipLeavesUnsafePathsOut() async throws {
        let dir = try TempDir()
        let work = dir.url.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("slip.zip")
        try ArchivesTests.storedZip([("../../escaped.txt", "x"), ("/abs.txt", "y"), ("ok.txt", "z")]).write(to: zip)
        var listing = try await ArchiveReader().list(zip)
        listing.viaSevenZip = true
        let result = try await ArchiveExtractor().extract(listing)
        #expect(!FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("escaped.txt").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: result.url.path) == ["ok.txt"])
    }
}

import Foundation
import Testing
@testable import SorvikCore

/// Every archive here is made in a temp folder from files the test writes itself.
@Suite struct ArchivesTests {
    /// a.txt, sub/rand.bin (random), sub/"ünï ç.txt", run.sh (executable) and link -> a.txt.
    static func sampleFolder(in dir: TempDir) throws -> URL {
        let root = dir.url.appendingPathComponent("Sample", isDirectory: true)
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "hello\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try randomData(200_000).write(to: sub.appendingPathComponent("rand.bin"))
        try "Ünïcode".write(to: sub.appendingPathComponent("ünï ç.txt"), atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("run.sh")
        try "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        return root
    }

    static func randomData(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
        return data
    }

    /// Plain tools only, so results don't depend on what Homebrew has.
    static let plain = ArchiveTools()

    static func same(_ a: URL, _ b: URL, _ path: String) -> Bool {
        FileManager.default.contentsEqual(atPath: a.appendingPathComponent(path).path, andPath: b.appendingPathComponent(path).path)
    }

    @Test func detectsFormats() {
        func f(_ name: String) -> ArchiveFormat? { ArchiveFormat.detect(URL(fileURLWithPath: "/tmp/" + name)) }
        #expect(f("a.tar.gz") == .tarGz && f("a.TGZ") == .tarGz && f("a.gz") == .gzip)
        #expect(f("a.zip") == .zip && f("a.7z") == .sevenZip && f("a.rar") == .rar && f("x.tar.zst") == .tarZst)
        #expect(f("a.aar") == .appleArchive && f("a.iso") == .iso && f("notes.txt") == nil && f(".zip") == nil)
        #expect(ArchiveFormat.baseName(URL(fileURLWithPath: "/tmp/photos.tar.gz")) == "photos")
        #expect(ArchiveFormat.baseName(URL(fileURLWithPath: "/tmp/notes.txt.gz")) == "notes.txt")
    }

    @Test func parsesBsdtarListing() {
        let text = """
        drwxr-xr-x  0 501    0           0 Dec  2 17:59 ./
        drwxr-xr-x  0 501    0           0 Dec  2 17:59 ./sub/
        lrwxr-xr-x  0 501    0           0 Dec  2 17:59 ./link -> a.txt
        -rw-r--r--  0 mohammadm wheel     6 Dec  2  2024 ./a.txt
        -rwxr-xr-x  0 501    0         200 Dec  2 17:59 ./my file -> not a link.sh
        -rw-r--r--  0 501    0           9 Dec  2 17:59 ./sub/ünï ç.txt
        hrw-r--r--  0 501    0           0 Dec  2 17:59 ./hard link to ./a.txt
        """
        let entries = ArchiveReader.parseBsdtar(text)
        #expect(entries.map(\.path) == ["sub", "link", "a.txt", "my file -> not a link.sh", "sub/ünï ç.txt", "hard"])
        #expect(entries[0].kind == .folder && entries[0].archivePath == "./sub")
        #expect(entries[1].kind == .link && entries[1].linkTarget == "a.txt")
        #expect(entries[2].size == 6 && !entries[2].executable)
        #expect(entries[3].executable && entries[3].kind == .file)
    }

    @Test func parsesSevenZipListing() {
        let text = """
        Path = docs
        Folder = +
        Size = 0
        Attributes = D drwxr-xr-x

        Path = docs/report.pdf
        Folder = -
        Size = 1234
        Encrypted = +
        Attributes = A -rw-r--r--

        Path = tool
        Folder = -
        Size = 50
        Attributes = A -rwxr-xr-x
        """
        let (entries, encrypted) = ArchiveReader.parseSevenZip(text)
        #expect(encrypted)
        #expect(entries.map(\.path) == ["docs", "docs/report.pdf", "tool"])
        #expect(entries[0].kind == .folder && entries[1].size == 1234 && entries[2].executable && !entries[1].executable)
    }

    @Test func warnings() {
        let url = URL(fileURLWithPath: "/tmp/x.zip")
        func e(_ p: String, _ k: ArchiveEntry.Kind = .file, size: Int64 = 1, link: String? = nil, x: Bool = false) -> ArchiveEntry {
            ArchiveEntry(path: p, kind: k, size: size, linkTarget: link, executable: x)
        }
        let listing = ArchiveListing(url: url, format: .zip, entries: [
            e("Tool.app/Contents/MacOS/Tool", x: true), e("Tool.app/Contents/Info.plist"), e("run.sh"), e("readme.txt"),
            e("bin/helper", x: true), e("../../evil"), e("/etc/x"), e("sub/up", .link, link: "../../.."), e("sub/ok", .link, link: "../a.txt"),
            e("big.img", size: 5_000_000_000),
        ], archiveSize: 10_000_000, encrypted: false, sizesKnown: true)
        #expect(listing.runnableItems == ["Tool.app", "run.sh", "bin/helper"])
        let w = listing.warnings
        #expect(w.contains(.unsafePaths(2)))
        #expect(w.contains(.linksOutside(1)))
        #expect(w.contains { if case .bomb(_, let ratio) = $0 { ratio == 500 } else { false } })
        #expect(w.contains(.runnable(count: 3, examples: ["Tool.app", "run.sh", "helper"])))
    }

    @Test(arguments: [ArchiveFormat.zip, .sevenZip, .tarGz, .tarXz, .tarBz2])
    func roundTrip(_ format: ArchiveFormat) async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], in: out, options: .init(format: format, level: .fast))
        #expect(archive.lastPathComponent == "Sample.\(format.fileExtension)")
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        #expect(listing.format == format && !listing.encrypted)
        #expect(!listing.needsScanAfterExtract, "ClamAV sees inside \(format.title)")
        #expect(Set(listing.entries.map(\.path)).isSuperset(of: ["Sample/a.txt", "Sample/sub/rand.bin", "Sample/sub/ünï ç.txt", "Sample/link"]))
        #expect(listing.entries.first { $0.path == "Sample/sub/rand.bin" }?.size == 200_000)
        #expect(!listing.entries.contains { $0.name.hasPrefix("._") || $0.name == ".DS_Store" })
        #expect(listing.runnableItems == ["Sample/run.sh"])

        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        #expect(done.url.path == out.appendingPathComponent("Sample").path && done.failed.isEmpty)
        let result = done.url.appendingPathComponent("Sample")
        for path in ["a.txt", "sub/rand.bin", "sub/ünï ç.txt", "run.sh"] { #expect(Self.same(sample, result, path), "\(path)") }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: result.appendingPathComponent("link").path) == "a.txt")
        #expect(FileManager.default.isExecutableFile(atPath: result.appendingPathComponent("run.sh").path))

        // Again: a new name, never over the first.
        let second = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        #expect(second.url.lastPathComponent == "Sample 2")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty, "no staging or partial files left: \(leftovers)")
    }

    @Test func severalItemsGoInOneFolder() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let items = [sample.appendingPathComponent("a.txt"), sample.appendingPathComponent("sub")]
        let archive = try await ArchiveCreator(tools: Self.plain).create(items, options: .init(format: .zip))
        #expect(archive.lastPathComponent == "Archive.zip")
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        let result = try await ArchiveExtractor(tools: Self.plain).extract(listing).url
        #expect(result.lastPathComponent == "Archive")
        #expect(Self.same(sample, result, "a.txt") && Self.same(sample, result, "sub/rand.bin"))
    }

    @Test func extractsPickedEntries() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], options: .init(format: .tarGz))
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        let target = dir.url.appendingPathComponent("picked", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: target, only: ["Sample/sub"]).url.appendingPathComponent("Sample")
        #expect(Self.same(sample, result, "sub/rand.bin"))
        #expect(!FileManager.default.fileExists(atPath: result.appendingPathComponent("a.txt").path))
    }

    @Test func zipPassword() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], options: .init(format: .zip, password: "s3cret"))
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        #expect(listing.encrypted)
        #expect(listing.needsScanAfterExtract)
        #expect(listing.warnings.contains(.scannedAfterExtract(password: true, format: "ZIP")))
        #expect(listing.entries.contains { $0.path == "Sample/a.txt" }, "names are readable without the password")
        let extractor = ArchiveExtractor(tools: Self.plain)
        await #expect(throws: ArchiveError.passwordRequired) { try await extractor.extract(listing) }
        await #expect(throws: ArchiveError.wrongPassword) { try await extractor.extract(listing, password: "nope") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted() == ["Sample", "Sample.zip"],
                "a wrong password leaves nothing behind")
        let result = try await extractor.extract(listing, password: "s3cret").url.appendingPathComponent("Sample")
        #expect(Self.same(sample, result, "sub/rand.bin"))
    }

    @Test func passwordOnlyWhereItWorks() async throws {
        let creator = ArchiveCreator(tools: Self.plain)
        #expect(creator.problem(.init(format: .zip, password: "x")) == nil)
        #expect(creator.problem(.init(format: .sevenZip, password: "x"))?.contains("7-Zip") == true, "bsdtar would silently skip it")
        #expect(creator.problem(.init(format: .tarGz, password: "x")) != nil)
        #expect(creator.problem(.init(format: .tarZst))?.contains("zstd") == true)
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("f.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: ArchiveError.passwordNotSupported("7-Zip")) {
            try await creator.create([file], options: .init(format: .sevenZip, password: "x"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == ["f.txt"])
    }

    @Test func unsafePathsAreSkipped() async throws {
        let dir = try TempDir()
        let work = dir.url.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // A zip with "../../escaped.txt", "/abs.txt" and "ok.txt", written by hand.
        let zip = work.appendingPathComponent("slip.zip")
        try Self.storedZip([("../../escaped.txt", "x"), ("/abs.txt", "y"), ("ok.txt", "z")]).write(to: zip)
        let listing = try await ArchiveReader(tools: Self.plain).list(zip)
        #expect(listing.warnings.contains(.unsafePaths(2)))
        let result = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        #expect(!FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("escaped.txt").path))
        #expect(!FileManager.default.fileExists(atPath: "/abs.txt"))
        let names = try FileManager.default.contentsOfDirectory(atPath: result.url.path).sorted()
        #expect(names == ["abs.txt", "ok.txt"] || names == ["ok.txt"], "\(names)")
        #expect(result.failed.isEmpty, "skipped unsafe paths aren't broken files")
    }

    @Test func singleCompressedFiles() async throws {
        let dir = try TempDir()
        let text = dir.url.appendingPathComponent("notes.txt")
        try String(repeating: "hello archive\n", count: 500).write(to: text, atomically: true, encoding: .utf8)
        try shell("/bin/sh", ["-c", "gzip -k -c \"$0\" > \"$0.gz\" && bzip2 -k -c \"$0\" > \"$0.bz2\"", text.path])
        try shell("/usr/bin/compression_tool", ["-encode", "-a", "lzma", "-i", text.path, "-o", text.path + ".xz"])
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        for ext in ["gz", "bz2", "xz"] {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let listing = try await ArchiveReader(tools: Self.plain).list(URL(fileURLWithPath: text.path + "." + ext))
            #expect(listing.entries.map(\.path) == ["notes.txt"])
            let done = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out)
            #expect(done.url.lastPathComponent == "notes.txt")
            let result = done.url.appendingPathComponent("notes.txt")
            #expect(FileManager.default.contentsEqual(atPath: result.path, andPath: text.path), "\(ext)")
            try FileManager.default.removeItem(at: out)
        }
    }

    @Test func appleArchive() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let aar = dir.url.appendingPathComponent("Sample.aar")
        try shell("/usr/bin/aa", ["archive", "-d", sample.path, "-o", aar.path])
        let listing = try await ArchiveReader(tools: Self.plain).list(aar)
        #expect(listing.entries.contains { $0.path == "sub/rand.bin" })
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out).url
        #expect(result.lastPathComponent == "Sample" && Self.same(sample, result, "sub/rand.bin"))
    }

    @Test func keepsQuarantineMark() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], options: .init(format: .zip))
        let mark = "0081;00000000;Safari;"
        #expect(setxattr(archive.path, Quarantine.name, mark, mark.utf8.count, 0, 0) == 0)
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        let result = try await ArchiveExtractor(tools: Self.plain).extract(listing).url.appendingPathComponent("Sample")
        #expect(getxattr(result.appendingPathComponent("run.sh").path, Quarantine.name, nil, 0, 0, 0) == mark.utf8.count)
    }

    @Test func notEnoughSpace() async throws {
        let listing = ArchiveListing(url: URL(fileURLWithPath: NSTemporaryDirectory() + "x.zip"), format: .zip,
                                     entries: [ArchiveEntry(path: "huge", kind: .file, size: Int64.max / 2, executable: false)],
                                     archiveSize: 1, encrypted: false, sizesKnown: true)
        await #expect { try await ArchiveExtractor(tools: Self.plain).extract(listing) } throws: { error in
            if case ArchiveError.notEnoughSpace = error { true } else { false }
        }
    }

    @Test func zstdNeedsTheTool() async throws {
        await #expect(throws: ArchiveError.needsTool("zstd")) {
            try await ArchiveReader(tools: Self.plain).list(URL(fileURLWithPath: "/tmp/x.tar.zst"))
        }
    }

    @Test(.enabled(if: ArchiveTools.find().zstd != nil))
    func zstdRoundTripWhenInstalled() async throws {
        let dir = try TempDir()
        let sample = try Self.sampleFolder(in: dir)
        let tools = ArchiveTools(zstd: ArchiveTools.find().zstd)
        let archive = try await ArchiveCreator(tools: tools).create([sample], options: .init(format: .tarZst))
        let listing = try await ArchiveReader(tools: tools).list(archive)
        #expect(listing.needsScanAfterExtract, "ClamAV can't see inside zstd")
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(tools: tools).extract(listing, into: out).url.appendingPathComponent("Sample")
        #expect(Self.same(sample, result, "sub/rand.bin"))
    }

    @Test func cancelLeavesNothing() async throws {
        let dir = try TempDir()
        let big = dir.url.appendingPathComponent("big", isDirectory: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        for i in 0..<20 {
            try Self.randomData(2_000_000).write(to: big.appendingPathComponent("f\(i).bin"))
        }
        let archive = try await ArchiveCreator(tools: Self.plain).create([big], options: .init(format: .tarXz, level: .fast))
        let listing = try await ArchiveReader(tools: Self.plain).list(archive)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let task = Task { try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        _ = try? await task.value
        let left = try FileManager.default.contentsOfDirectory(atPath: out.path)
        #expect(left.isEmpty, "a stop removes the folder: \(left)")
    }

    /// Five files; the middle one's compressed data is scrambled.
    static func damagedZip(in dir: TempDir) async throws -> URL {
        let src = dir.url.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        for i in 1...5 { try Self.randomData(30_000).base64EncodedData().write(to: src.appendingPathComponent("f\(i).txt")) }
        let zip = try await ArchiveCreator(tools: Self.plain).create([src], options: .init(format: .zip))
        try FileManager.default.removeItem(at: src)
        var bytes = try Data(contentsOf: zip)
        let at = try #require(bytes.range(of: Data("Docs/f3.txt".utf8))).upperBound + 60
        for i in at..<(at + 300) { bytes[i] ^= 0xff }
        try bytes.write(to: zip)
        return zip
    }

    @Test func damagedEntryDoesNotStopTheRest() async throws {
        let dir = try TempDir()
        let zip = try await Self.damagedZip(in: dir)
        let listing = try await ArchiveReader(tools: Self.plain).list(zip)
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        #expect(done.url.lastPathComponent == "Docs")
        #expect(done.failed == ["Docs/f3.txt"])
        let names = try FileManager.default.contentsOfDirectory(atPath: done.url.appendingPathComponent("Docs").path).sorted()
        #expect(names == ["f1.txt", "f2.txt", "f4.txt", "f5.txt"], "the broken file is left out, the rest come out: \(names)")
    }

    @Test func cutOffArchiveKeepsWhatCameOut() async throws {
        let dir = try TempDir()
        let src = dir.url.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        for i in 1...6 { try Self.randomData(40_000).write(to: src.appendingPathComponent("f\(i).bin")) }
        let full = try await ArchiveCreator(tools: Self.plain).create([src], options: .init(format: .tarGz))
        let data = try Data(contentsOf: full)
        let cut = dir.url.appendingPathComponent("cut.tar.gz")
        try data.prefix(data.count / 2).write(to: cut)

        let listing = try await ArchiveReader(tools: Self.plain).list(cut)
        #expect(listing.damaged && listing.warnings.contains(.damaged))
        #expect(!listing.entries.isEmpty, "the list shows what could be read")
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing, into: out)
        #expect(!done.failed.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: done.url.appendingPathComponent("Docs").path)
        #expect(!names.isEmpty)
        for name in names { #expect(Self.same(src, done.url.appendingPathComponent("Docs"), name), "\(name) is whole") }
    }

    @Test func zipInspector() async throws {
        let dir = try TempDir()
        let zip = dir.url.appendingPathComponent("plain.zip")
        try Self.storedZip([("a.txt", "x")]).write(to: zip)
        #expect(!ZipInspector.isEncrypted(zip))
        #expect(!ZipInspector.isEncrypted(dir.url.appendingPathComponent("missing.zip")))
    }

    /// A minimal stored (uncompressed) ZIP with exactly these names.
    static func storedZip(_ files: [(String, String)]) -> Data {
        var data = Data()
        var central = Data()
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)] }
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)] }
        for (name, text) in files {
            let body = Array(text.utf8), nameBytes = Array(name.utf8)
            let crc = crc32(body)
            let offset = UInt32(data.count)
            data += [0x50, 0x4b, 0x03, 0x04] + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(crc)
                + le32(UInt32(body.count)) + le32(UInt32(body.count)) + le16(nameBytes.count) + le16(0) + nameBytes + body
            central += [0x50, 0x4b, 0x01, 0x02] + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(crc)
                + le32(UInt32(body.count)) + le32(UInt32(body.count)) + le16(nameBytes.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0) + le32(offset) + nameBytes
        }
        let dirOffset = UInt32(data.count)
        data += central
        data += [0x50, 0x4b, 0x05, 0x06] + le16(0) + le16(0) + le16(files.count) + le16(files.count)
            + le32(UInt32(central.count)) + le32(dirOffset) + le16(0)
        return data
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
        }
        return ~crc
    }
}

@Suite struct ExtractProgressTests {
    @Test func expectedBytesCountsPickedFilesAndFolders() {
        func e(_ p: String, _ size: Int64, _ k: ArchiveEntry.Kind = .file) -> ArchiveEntry { ArchiveEntry(path: p, kind: k, size: size, executable: false) }
        let listing = ArchiveListing(url: URL(fileURLWithPath: "/tmp/x.zip"), format: .zip, entries: [
            e("a.txt", 10), e("docs", 0, .folder), e("docs/b.txt", 20), e("docs/c.txt", 30), e("docsy.txt", 40),
        ], archiveSize: 50, encrypted: false, sizesKnown: true)
        #expect(ArchiveExtractor.expectedBytes(listing, only: nil) == 100)
        #expect(ArchiveExtractor.expectedBytes(listing, only: ["docs"]) == 50)
        #expect(ArchiveExtractor.expectedBytes(listing, only: ["a.txt", "docs/c.txt"]) == 40)
    }

    @Test func barNeverGoesBack() {
        final class Seen: @unchecked Sendable { var values: [Double] = [] }
        let seen = Seen()
        let bar = ProgressBar { seen.values.append($0) }
        for value in [0.25, 0.4, 0.3, 0.25, 0.9, 1] { bar.report(value) }
        #expect(seen.values == [0.25, 0.4, 0.9, 1])
    }

    @Test func movesWhileOneBigFileIsWritten() async throws {
        let dir = try TempDir()
        final class Seen: @unchecked Sendable { var values: [Double] = []; let lock = NSLock() }
        let seen = Seen()
        let watcher = ArchiveExtractor.watchBytes(in: dir.url, expected: 1000) { v in seen.lock.withLock { seen.values.append(v) } }
        try await Task.sleep(for: .milliseconds(400))
        try Data(count: 500).write(to: dir.url.appendingPathComponent("big"))
        try await Task.sleep(for: .milliseconds(1500))
        watcher.cancel()
        #expect(seen.lock.withLock { seen.values.contains(0.5) })
    }
}

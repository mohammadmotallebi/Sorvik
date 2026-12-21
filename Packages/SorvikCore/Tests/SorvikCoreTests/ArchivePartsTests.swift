import Foundation
import Testing
@testable import SorvikCore

/// Split archives, made in temp folders by cutting real archives into pieces.
// serialized: the join tests look at the shared temp folder
@Suite(.serialized) struct ArchivePartsTests {
    static let plain = ArchiveTools()

    /// Cuts `archive` into `size`-byte pieces named "<archive>.001", ".002"… and deletes the original.
    static func split(_ archive: URL, size: Int) throws -> [URL] {
        let data = try Data(contentsOf: archive)
        var parts: [URL] = []
        var offset = 0
        while offset < data.count {
            let url = URL(fileURLWithPath: archive.path + String(format: ".%03d", parts.count + 1))
            try data[offset..<min(data.count, offset + size)].write(to: url)
            parts.append(url)
            offset += size
        }
        try FileManager.default.removeItem(at: archive)
        return parts
    }

    static func touch(_ dir: URL, _ names: [String]) throws {
        for name in names { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
    }

    @Test func namesOfParts() {
        func f(_ name: String) -> ArchiveFormat? { ArchiveFormat.detect(URL(fileURLWithPath: "/tmp/" + name)) }
        #expect(f("Game.7z.001") == .sevenZip && f("a.zip.002") == .zip && f("a.tar.gz.001") == .tarGz)
        #expect(f("a.part2.rar") == .rar && f("a.r00") == .rar && f("a.z01") == .zip)
        #expect(f("movie.001") == nil && f("a.7z.01") == nil)
        func base(_ name: String) -> String { ArchiveFormat.baseName(URL(fileURLWithPath: "/tmp/" + name)) }
        #expect(base("My Game.7z.001") == "My Game")
        #expect(base("a.part01.rar") == "a" && base("a.r05") == "a" && base("a.z01") == "a" && base("a.tar.gz.003") == "a")
    }

    @Test func findsTheWholeSet() throws {
        let dir = try TempDir()
        try Self.touch(dir.url, ["G.7z.001", "G.7z.002", "G.7z.003", "other.7z.001", "x.part1.rar", "x.part2.rar",
                                 "old.rar", "old.r00", "old.r01", "z.z01", "z.zip", "lone.part1.rar", "plain.zip"])
        let numbered = try #require(ArchiveParts.find(dir.url.appendingPathComponent("G.7z.002")))
        #expect(numbered.style == .numbered && numbered.first.lastPathComponent == "G.7z.001")
        #expect(numbered.parts.map(\.lastPathComponent) == ["G.7z.001", "G.7z.002", "G.7z.003"] && numbered.isComplete)

        let rar = try #require(ArchiveParts.find(dir.url.appendingPathComponent("x.part2.rar")))
        #expect(rar.style == .rar && rar.first.lastPathComponent == "x.part1.rar" && rar.parts.count == 2)

        let old = try #require(ArchiveParts.find(dir.url.appendingPathComponent("old.r01")))
        #expect(old.first.lastPathComponent == "old.rar" && old.parts.map(\.lastPathComponent) == ["old.rar", "old.r00", "old.r01"])

        let zip = try #require(ArchiveParts.find(dir.url.appendingPathComponent("z.zip")))
        #expect(zip.style == .zip && zip.parts.map(\.lastPathComponent) == ["z.z01", "z.zip"])

        #expect(ArchiveParts.find(dir.url.appendingPathComponent("lone.part1.rar")) == nil)
        #expect(ArchiveParts.find(dir.url.appendingPathComponent("plain.zip")) == nil)
    }

    @Test func missingPartsAreNamed() async throws {
        let dir = try TempDir()
        try Self.touch(dir.url, ["G.7z.001", "G.7z.003", "R.part2.rar", "R.part3.rar"])
        #expect(ArchiveParts.find(dir.url.appendingPathComponent("G.7z.001"))?.missing == ["G.7z.002"])
        #expect(ArchiveParts.find(dir.url.appendingPathComponent("R.part3.rar"))?.missing == ["R.part1.rar"])
        await #expect(throws: ArchiveError.missingParts(["G.7z.002"])) {
            try await ArchiveReader(tools: Self.plain).list(dir.url.appendingPathComponent("G.7z.003"))
        }
    }

    @Test func sevenZipWithoutLastPart() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], options: .init(format: .sevenZip, level: .fast))
        let parts = try Self.split(archive, size: 60_000)
        try FileManager.default.removeItem(at: parts.last!)
        let found = try #require(ArchiveParts.find(parts[0]))
        #expect(found.missing.isEmpty && found.cutShort)
        await #expect(throws: ArchiveError.partsCutShort) { try await ArchiveReader(tools: Self.plain).list(parts[0]) }
    }

    @Test(arguments: [ArchiveFormat.sevenZip, .zip, .tarGz])
    func joinsAndExtracts(_ format: ArchiveFormat) async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let out = dir.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let archive = try await ArchiveCreator(tools: Self.plain).create([sample], in: out, options: .init(format: format, level: .fast))
        let parts = try Self.split(archive, size: 70_000)
        #expect(parts.count > 1)

        // no 7-Zip: the reader asks for a join
        var needsJoin: ArchiveParts?
        do {
            _ = try await ArchiveReader(tools: Self.plain).list(parts[1])
        } catch ArchiveError.splitNeedsJoin(let p) {
            needsJoin = p
        }
        let set = try #require(needsJoin)
        #expect(set.parts == parts && ArchiveJoiner.canJoin(set))

        let joined = try await ArchiveJoiner.join(set)
        defer { try? FileManager.default.removeItem(at: joined.deletingLastPathComponent()) }
        #expect(joined.lastPathComponent == archive.lastPathComponent)
        let listing = try await ArchiveReader(tools: Self.plain).list(parts[1], joined: joined)
        #expect(listing.url == parts[0] && listing.source == joined && listing.parts == set)
        #expect(listing.archiveSize == set.totalSize && listing.needsScanAfterExtract)
        #expect(listing.entries.contains { $0.path == "Sample/sub/rand.bin" })

        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        // next to the parts, named after the archive, not the temp copy
        #expect(done.url.path == out.appendingPathComponent("Sample").path && done.failed.isEmpty)
        #expect(ArchivesTests.same(sample, done.url.appendingPathComponent("Sample"), "sub/rand.bin"))
    }

    @Test func joinsSplitZip() async throws {
        let dir = try TempDir()
        let sample = try ArchivesTests.sampleFolder(in: dir)
        let zip = dir.url.appendingPathComponent("sp.zip")
        let made = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"),
                                               ["-c", "cd \"$0\" && exec /usr/bin/zip -q -r -s 64k \"$1\" Sample", dir.url.path, zip.path])
        #expect(made.exitCode == 0)
        let set = try #require(ArchiveParts.find(dir.url.appendingPathComponent("sp.z01")))
        #expect(set.style == .zip && set.parts.count > 2 && set.first == zip)

        let joined = try await ArchiveJoiner.join(set)
        defer { try? FileManager.default.removeItem(at: joined.deletingLastPathComponent()) }
        let listing = try await ArchiveReader(tools: Self.plain).list(zip, joined: joined)
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing)
        #expect(done.url.lastPathComponent == "sp" && done.failed.isEmpty)
        #expect(!listing.encrypted)
        #expect(ArchivesTests.same(sample, done.url.appendingPathComponent("Sample"), "sub/rand.bin"))
    }

    @Test func joinedSplitZipKeepsItsPassword() async throws {
        let dir = try TempDir()
        _ = try ArchivesTests.sampleFolder(in: dir)
        let zip = dir.url.appendingPathComponent("pw.zip")
        let made = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"),
                                               ["-c", "cd \"$0\" && exec /usr/bin/zip -q -r -P secret -s 64k \"$1\" Sample", dir.url.path, zip.path])
        #expect(made.exitCode == 0)
        let set = try #require(ArchiveParts.find(zip))
        let joined = try await ArchiveJoiner.join(set)
        defer { try? FileManager.default.removeItem(at: joined.deletingLastPathComponent()) }
        let listing = try await ArchiveReader(tools: Self.plain).list(zip, joined: joined)
        #expect(listing.encrypted)
        await #expect(throws: ArchiveError.wrongPassword) {
            try await ArchiveExtractor(tools: Self.plain).extract(listing, password: "nope")
        }
        let done = try await ArchiveExtractor(tools: Self.plain).extract(listing, password: "secret")
        #expect(done.failed.isEmpty && FileManager.default.fileExists(atPath: done.url.appendingPathComponent("Sample/sub/rand.bin").path))
    }

    @Test func unreadable7zPointsTo7Zip() async throws {
        #expect(ArchiveReader.reason("bsdtar: Damaged 7-Zip archive\nbsdtar: Error exit delayed from previous errors.\n") == "Damaged 7-Zip archive")
        let dir = try TempDir()
        // a 7z signature with a broken header behind it
        var bytes: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 4]
        bytes += [UInt8](repeating: 0x41, count: 200)
        let url = dir.url.appendingPathComponent("bad.7z")
        try Data(bytes).write(to: url)
        do {
            _ = try await ArchiveReader(tools: Self.plain).list(url)
            Issue.record("should not open")
        } catch {
            #expect(error.localizedDescription.contains("brew install sevenzip"))
            #expect(!error.localizedDescription.contains("Error exit delayed"))
        }
    }

    @Test func rarVolumesNeed7Zip() async throws {
        let dir = try TempDir()
        try Self.touch(dir.url, ["x.part1.rar", "x.part2.rar"])
        await #expect(throws: ArchiveError.needsTool("7-Zip")) {
            try await ArchiveReader(tools: Self.plain).list(dir.url.appendingPathComponent("x.part1.rar"))
        }
    }

    @Test func cancelLeavesNoJoinedFile() async throws {
        let dir = try TempDir()
        try ArchivesTests.randomData(4_000_000).write(to: dir.url.appendingPathComponent("big.7z.001"))
        try ArchivesTests.randomData(4_000_000).write(to: dir.url.appendingPathComponent("big.7z.002"))
        let set = try #require(ArchiveParts.find(dir.url.appendingPathComponent("big.7z.001")))
        let before = (try? FileManager.default.contentsOfDirectory(atPath: ArchiveJoiner.tempRoot.path)) ?? []
        let task = Task { try await ArchiveJoiner.join(set) }
        task.cancel()
        _ = try? await task.value
        let after = (try? FileManager.default.contentsOfDirectory(atPath: ArchiveJoiner.tempRoot.path)) ?? []
        #expect(Set(after).isSubset(of: Set(before)))
    }
}

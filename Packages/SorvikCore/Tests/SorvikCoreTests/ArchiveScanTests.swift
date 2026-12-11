import Foundation
import Testing
@testable import SorvikCore

@Suite struct ArchiveScanTests {
    let logger = FileLogger(directory: FileManager.default.temporaryDirectory.appendingPathComponent("SorvikTestLogs"))

    @Test func tooBigArchiveIsAWarningNotAQuietSkip() async throws {
        let dir = try TempDir()
        let big = Data(count: 2 * 1024 * 1024)
        let zip = try dir.write("big.zip", big)
        try dir.write("big.bin", big)
        try dir.write("small.zip", "x")
        var settings = ScanSettings()
        settings.maxFileSizeMB = 1

        let session = await ScanCoordinator(engines: [FakeEngine()], settings: settings, logger: logger).run(targets: [.path(dir.url)]) { _ in }
        #expect(session.skippedCount == 2)
        let warnings = session.findings.filter { $0.severity == .warning }
        #expect(warnings.map(\.path) == [zip.path], "only the archive is flagged; other big files stay a plain skip")
        #expect(warnings.first?.reason.hasPrefix("Too big to check") == true)
        #expect(warnings.first?.sha256 == nil, "huge files aren't hashed")
    }

    @Test func insidePathDropsTheWrapperFolder() {
        let folder = URL(fileURLWithPath: "/tmp/scan-x")
        let wrapped = ArchiveScan(archive: URL(fileURLWithPath: "/a/Photos.zip"), folder: folder, wrapper: "Photos")
        #expect(wrapped.insidePath("/tmp/scan-x/Photos/a/b.jpg") == "a/b.jpg")
        #expect(wrapped.insidePath("/tmp/other/b.jpg") == nil)
        let plain = ArchiveScan(archive: URL(fileURLWithPath: "/a/Photos.zip"), folder: folder)
        #expect(plain.insidePath("/tmp/scan-x/Photos/a/b.jpg") == "Photos/a/b.jpg")

        let made = ArchiveScan(archive: URL(fileURLWithPath: "/a/P.zip"), folder: folder, extracted: folder.appendingPathComponent("P"))
        #expect(made.wrapper == "P")
    }

    /// The whole path: extract picked files to a temp folder, scan, point results at the archive, delete the copies.
    @Test(arguments: [false, true])
    func scanPickedFilesFromInside(several: Bool) async throws {
        let dir = try TempDir()
        let source = dir.url.appendingPathComponent("Stuff", isDirectory: true)
        try dir.write("Stuff/bad.txt", "x")
        try dir.write("Stuff/good.txt", "y")
        try dir.write("Stuff/other/bad2.txt", "z")
        let archive = try await ArchiveCreator().create([source], options: .init(format: .zip))
        let listing = try await ArchiveReader().list(archive)
        let picked = several ? ["Stuff/bad.txt", "Stuff/good.txt"] : ["Stuff/other/bad2.txt"]

        let folder = try ArchiveScan.makeFolder()
        let extracted = try await ArchiveExtractor().extract(listing, into: folder, only: picked).url
        let scan = ArchiveScan(archive: archive, folder: folder, extracted: extracted)
        var session = await ScanCoordinator(engines: [FakeEngine()], settings: ScanSettings(), logger: logger).run(targets: [.path(extracted)]) { _ in }
        #expect(session.itemsScanned == picked.count, "only the picked files are scanned")
        scan.apply(to: &session)
        scan.cleanUp()

        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(session.targets == [archive.path])
        let threat = try #require(session.findings.first { $0.severity == .threat })
        #expect(threat.path == archive.path && threat.unitPath == archive.path, "actions work on the real archive")
        #expect(threat.reason == "bad file (inside: \(several ? "Stuff/bad.txt" : "Stuff/other/bad2.txt"))")
        #expect(!session.findings.contains { $0.severity == .clean }, "no clean row when something was found")
    }

    @Test func cleanScanIsOneRowForTheArchive() {
        let folder = URL(fileURLWithPath: "/tmp/scan-y")
        let archive = URL(fileURLWithPath: "/a/Docs.zip")
        let scan = ArchiveScan(archive: archive, folder: folder)
        var session = ScanSession(targets: ["/tmp/scan-y/Docs"])
        session.itemsScanned = 3
        session.findings = (1...3).map { Finding(path: "/tmp/scan-y/Docs/\($0).txt", severity: .clean, engine: .scanner, reason: "No issues found") }
        session.issues = [ScanIssue(path: "/tmp/scan-y/Docs/locked.txt", message: "denied", isPermissionDenied: true)]
        scan.apply(to: &session)
        #expect(session.findings.count == 1)
        #expect(session.findings.first?.path == archive.path)
        #expect(session.findings.first?.reason == "No issues found inside (3 checked)")
        #expect(session.issues.first?.path == "/a/Docs.zip › Docs/locked.txt")
    }
}

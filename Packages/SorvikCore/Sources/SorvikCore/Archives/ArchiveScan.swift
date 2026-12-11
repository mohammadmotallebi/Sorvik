import Foundation

/// Scanning files from inside an archive: they're extracted to a temp folder, scanned there,
/// and the results are then pointed back at the archive.
public struct ArchiveScan: Sendable, Hashable {
    /// The archive the files came from.
    public let archive: URL
    /// The temp folder they were extracted into. Deleted when the scan ends.
    public let folder: URL
    /// A folder the extractor added around several items (named after the archive), not part of the inside paths.
    public let wrapper: String?

    public init(archive: URL, folder: URL, wrapper: String? = nil) {
        self.archive = archive
        self.folder = folder
        self.wrapper = wrapper
    }

    /// Where temp copies go. Cleared at launch, so nothing is left after a crash.
    public static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Sorvik-ArchiveScans", isDirectory: true)
    }

    public static func makeFolder() throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // The scan reports real paths (/private/var/…), so the folder must be one too.
        return Paths.canonical(url)
    }

    public static func clearAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// `extracted` is the folder `ArchiveExtractor.extract` made inside `folder`, named after the archive.
    public init(archive: URL, folder: URL, extracted: URL) {
        self.init(archive: archive, folder: folder, wrapper: extracted.lastPathComponent)
    }

    /// The path inside the archive for a temp path, or nil when it isn't one of ours.
    public func insidePath(_ path: String) -> String? {
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let base = [folder.standardizedFileURL.path, Paths.canonical(folder).path].first(where: { p.hasPrefix($0 + "/") }) else { return nil }
        var inside = String(p.dropFirst(base.count + 1))
        if let wrapper {
            if inside == wrapper { return nil }
            if inside.hasPrefix(wrapper + "/") { inside = String(inside.dropFirst(wrapper.count + 1)) }
        }
        return inside
    }

    /// Points results at the archive, so the actions (Reveal, Quarantine, Trash) work on the real file.
    /// Clean rows become one row for the archive.
    public func apply(to session: inout ScanSession) {
        let archivePath = archive.path
        var flagged: [Finding] = []
        var cleanCount = 0
        for var finding in session.findings {
            guard let inside = insidePath(finding.path) ?? insidePath(finding.unitPath) else {
                if finding.severity == .clean { cleanCount += 1 } else { flagged.append(finding) }
                continue
            }
            if finding.severity == .clean {
                cleanCount += 1
                continue
            }
            finding.reason += " (inside: \(inside))"
            finding.detail = "Found in \(inside), inside this archive." + (finding.detail.map { "\n" + $0 } ?? "")
            finding.path = archivePath
            finding.unitPath = archivePath
            flagged.append(finding)
        }
        if flagged.isEmpty && cleanCount > 0 {
            flagged.append(Finding(path: archivePath, severity: .clean, engine: .scanner,
                                   reason: "No issues found inside (\(session.itemsScanned) checked)"))
        }
        session.findings = flagged
        session.issues = session.issues.map { issue in
            var issue = issue
            if let inside = insidePath(issue.path) { issue.path = archivePath + " › " + inside }
            return issue
        }
        session.targets = [archivePath]
    }

    /// Deletes the temp copies.
    public func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }
}

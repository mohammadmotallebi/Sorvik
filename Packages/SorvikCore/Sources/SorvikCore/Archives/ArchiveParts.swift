import Foundation

/// An archive split into several files: "name.7z.001, .002…", "name.part1.rar, .part2.rar…",
/// old RAR "name.rar, .r00, .r01…", or split ZIP "name.z01, .z02…, name.zip".
public struct ArchiveParts: Sendable, Equatable {
    public enum Style: Sendable, Equatable {
        /// Plain pieces of one file: joining them gives the archive back.
        case numbered
        case rar
        /// ZIP split by zip/WinZip. Offsets are per part, but libarchive copes with the parts simply put together.
        case zip
    }

    public var style: Style
    /// The part tools open: ".001", ".part1.rar", ".rar" or ".zip".
    public var first: URL
    /// All parts found, in order.
    public var parts: [URL]
    /// Names of parts that should be there but aren't.
    public var missing: [String]
    /// The 7z header says the archive is bigger than all parts together: the last parts are
    /// missing or still downloading.
    public var cutShort: Bool
    public var totalSize: Int64

    public var isComplete: Bool { missing.isEmpty && !cutShort }

    /// The set `url` belongs to, or nil when it isn't part of a split archive.
    public static func find(_ url: URL) -> ArchiveParts? {
        let name = url.lastPathComponent
        let folder = url.deletingLastPathComponent()
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []

        // name.7z.001
        if let m = name.wholeMatch(of: #/(?i)(.+)\.(\d{3})/#), ArchiveFormat.detect(URL(fileURLWithPath: String(m.1))) != nil {
            let base = String(m.1)
            var numbers: [Int: String] = [:]
            for sibling in siblings {
                if let s = sibling.wholeMatch(of: #/(?i)(.+)\.(\d{3})/#), String(s.1) == base, let n = Int(s.2), n > 0 { numbers[n] = sibling }
            }
            guard let firstName = numbers[1] ?? (numbers.isEmpty ? nil : base + ".001") else { return nil }
            return make(.numbered, first: folder.appendingPathComponent(firstName), folder: folder, numbers: numbers,
                        expectedName: { base + String(format: ".%03d", $0) })
        }
        // name.part1.rar, name.part01.rar
        if let m = name.wholeMatch(of: #/(?i)(.+)\.part(\d+)\.rar/#) {
            let base = String(m.1).lowercased()
            let width = m.2.count
            var numbers: [Int: String] = [:]
            for sibling in siblings {
                if let s = sibling.wholeMatch(of: #/(?i)(.+)\.part(\d+)\.rar/#), String(s.1).lowercased() == base, let n = Int(s.2), n > 0 { numbers[n] = sibling }
            }
            // a lone "x.part1.rar" is just a normal archive
            guard numbers.count > 1 || numbers.keys.contains(where: { $0 > 1 }) else { return nil }
            let stem = String(m.1)
            let expected = { (n: Int) in stem + ".part" + String(format: "%0\(width)d", n) + ".rar" }
            return make(.rar, first: folder.appendingPathComponent(numbers[1] ?? expected(1)), folder: folder, numbers: numbers,
                        expectedName: expected)
        }
        // name.rar + name.r00…, or name.zip + name.z01…
        for (main, letter, style, start) in [("rar", "r", Style.rar, 0), ("zip", "z", Style.zip, 1)] {
            let stem: String
            if let m = name.wholeMatch(of: try! Regex<(Substring, Substring)>("(?i)(.+)\\.\(letter)\\d{2,}")) {
                stem = String(m.1)
            } else if name.lowercased().hasSuffix("." + main) {
                stem = String(name.dropLast(main.count + 1))
            } else {
                continue
            }
            var numbers: [Int: String] = [:]
            var mainName: String?
            for sibling in siblings {
                if sibling.lowercased() == (stem + "." + main).lowercased() { mainName = sibling; continue }
                if let s = sibling.wholeMatch(of: try! Regex<(Substring, Substring, Substring)>("(?i)(.+)\\.\(letter)(\\d{2,})")),
                   String(s.1).lowercased() == stem.lowercased(), let n = Int(s.2) {
                    numbers[n] = sibling
                }
            }
            guard !numbers.isEmpty else { return nil }
            let mainURL = folder.appendingPathComponent(mainName ?? stem + "." + main)
            var ordered = (start...max(start, numbers.keys.max() ?? start)).compactMap { numbers[$0] }.map { folder.appendingPathComponent($0) }
            var missing = (start...max(start, numbers.keys.max() ?? start)).filter { numbers[$0] == nil }
                .map { stem + "." + letter + String(format: "%02d", $0) }
            if mainName == nil { missing.append(stem + "." + main) }
            // RAR's main part comes first, ZIP's last
            if mainName != nil { if style == .rar { ordered.insert(mainURL, at: 0) } else { ordered.append(mainURL) } }
            return ArchiveParts(style: style, first: mainURL, parts: ordered, missing: missing, cutShort: false, totalSize: size(ordered))
        }
        return nil
    }

    private static func make(_ style: Style, first: URL, folder: URL, numbers: [Int: String], expectedName: (Int) -> String) -> ArchiveParts {
        let last = numbers.keys.max() ?? 1
        let parts = (1...last).compactMap { numbers[$0] }.map { folder.appendingPathComponent($0) }
        let missing = (1...last).filter { numbers[$0] == nil }.map(expectedName)
        let total = size(parts)
        var cutShort = false
        if style == .numbered, missing.isEmpty, let expected = sevenZipSize(first) { cutShort = total < expected }
        return ArchiveParts(style: style, first: first, parts: parts, missing: missing, cutShort: cutShort, totalSize: total)
    }

    static func size(_ urls: [URL]) -> Int64 {
        urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// A 7z file's full size from its start header, or nil if it isn't a 7z.
    static func sevenZipSize(_ url: URL) -> Int64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 32), data.count == 32 else { return nil }
        let b = [UInt8](data)
        guard b[0...5] == [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C] else { return nil }
        func u64(_ i: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[i + $1]) << (8 * UInt64($1)) } }
        let total = 32 &+ u64(12) &+ u64(20)
        return total < UInt64(Int64.max) ? Int64(total) : nil
    }
}

// MARK: - Joining

/// Joins split parts into one temp file so macOS's own tools can read it (when 7-Zip isn't installed).
public enum ArchiveJoiner {
    /// Where joined copies go on the startup disk. Cleared when Sorvik starts.
    public static var tempRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Sorvik-Joined", isDirectory: true) }

    public static func clearLeftovers() { try? FileManager.default.removeItem(at: tempRoot) }

    /// Whether the parts can be joined here. RAR volumes can't: only 7-Zip reads them.
    public static func canJoin(_ parts: ArchiveParts) -> Bool { parts.style != .rar && parts.isComplete }

    /// Writes the whole archive to a new temp folder on the same disk as the parts and returns it.
    /// The file keeps the archive's own name ("Game.7z"). Delete its folder when done.
    public static func join(_ parts: ArchiveParts, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard canJoin(parts) else { throw ArchiveError.needsTool("7-Zip") }
        let fm = FileManager.default
        let folder = try tempFolder(near: parts.first)
        var done = false
        defer { if !done { try? fm.removeItem(at: folder) } }
        if let free = ArchiveExtractor.freeSpace(folder), parts.totalSize > free {
            throw ArchiveError.notEnoughSpace(needed: parts.totalSize, free: free)
        }
        let name = parts.style == .numbered ? String(parts.first.lastPathComponent.dropLast(4)) : parts.first.lastPathComponent
        let out = folder.appendingPathComponent(name)

        // macOS's `zip -s 0` cut files short in testing, so split ZIPs are just put together too
        try concatenate(parts.parts, into: out, total: parts.totalSize, progress: progress)
        progress(1)
        done = true
        return out
    }

    static func tempFolder(near url: URL) throws -> URL {
        let fm = FileManager.default
        let volume = { (u: URL) in (try? u.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        let base: URL
        if let a = volume(url), let b = volume(tempRoot), a.isEqual(b) {
            base = tempRoot
        } else {
            // another disk: join there so the startup disk doesn't need the space
            base = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        }
        let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func concatenate(_ parts: [URL], into out: URL, total: Int64, progress: @escaping @Sendable (Double) -> Void) throws {
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else { throw ArchiveError.failed("Couldn't make the joined file.") }
        let writer = try FileHandle(forWritingTo: out)
        defer { try? writer.close() }
        var written: Int64 = 0
        for part in parts {
            let reader = try FileHandle(forReadingFrom: part)
            defer { try? reader.close() }
            while true {
                try Task.checkCancellation()
                let chunk = try autoreleasepool { try reader.read(upToCount: 8 << 20) } ?? Data()
                if chunk.isEmpty { break }
                try writer.write(contentsOf: chunk)
                written += Int64(chunk.count)
                progress(min(0.99, Double(written) / Double(max(1, total))))
            }
        }
    }
}

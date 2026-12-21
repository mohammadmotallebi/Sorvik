import Foundation

// The Archives section: look inside, extract and create compressed files.
// Uses tools that come with macOS (bsdtar, gzip, bzip2, compression_tool, aa). Homebrew's 7-Zip,
// zstd and lz4 add password 7z/RAR and .zst/.lz4 when they're installed.
// Extracting always goes into a hidden folder first and is moved into place only when it worked,
// so a wrong password or a cancel never leaves half-extracted files behind.

// MARK: - Formats

public enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    case zip, sevenZip, rar, tar, tarGz, tarBz2, tarXz, tarZst, tarLz4, iso, cpio, xar, cab, lha
    case gzip, bzip2, xz, zstd, appleArchive

    public var id: String { rawValue }

    /// Name endings, longest first so ".tar.gz" wins over ".gz".
    static let endings: [(String, ArchiveFormat)] = [
        (".tar.gz", .tarGz), (".tgz", .tarGz), (".tar.bz2", .tarBz2), (".tbz2", .tarBz2), (".tbz", .tarBz2),
        (".tar.xz", .tarXz), (".txz", .tarXz), (".tar.zst", .tarZst), (".tzst", .tarZst), (".tar.lz4", .tarLz4),
        (".zip", .zip), (".zipx", .zip), (".7z", .sevenZip), (".rar", .rar), (".tar", .tar), (".iso", .iso),
        (".cpio", .cpio), (".xar", .xar), (".cab", .cab), (".lha", .lha), (".lzh", .lha),
        (".gz", .gzip), (".bz2", .bzip2), (".xz", .xz), (".zst", .zstd), (".aar", .appleArchive),
    ]

    public static func detect(_ url: URL) -> ArchiveFormat? {
        let name = withoutPartNumber(url.lastPathComponent).lowercased()
        return endings.first { name.hasSuffix($0.0) && name.count > $0.0.count }?.1
    }

    /// A split part's name as the whole archive's: "a.7z.001" → "a.7z", "a.part2.rar" / "a.r00" → "a.rar", "a.z01" → "a.zip".
    static func withoutPartNumber(_ name: String) -> String {
        if let m = name.wholeMatch(of: #/(?i)(.+)\.\d{3}/#) { return String(m.1) }
        if let m = name.wholeMatch(of: #/(?i)(.+)\.part\d+\.rar/#) { return m.1 + ".rar" }
        if let m = name.wholeMatch(of: #/(?i)(.+)\.r\d{2,}/#) { return m.1 + ".rar" }
        if let m = name.wholeMatch(of: #/(?i)(.+)\.z\d{2,}/#) { return m.1 + ".zip" }
        return name
    }

    /// The archive's name without the format's ending ("photos.tar.gz" → "photos", "game.7z.001" → "game").
    public static func baseName(_ url: URL) -> String {
        let name = withoutPartNumber(url.lastPathComponent)
        if let ending = endings.first(where: { name.lowercased().hasSuffix($0.0) && name.count > $0.0.count })?.0 {
            return String(name.dropLast(ending.count))
        }
        return (name as NSString).deletingPathExtension
    }

    public var title: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7-Zip"
        case .rar: "RAR"
        case .tar: "Tar"
        case .tarGz: "Tar + gzip"
        case .tarBz2: "Tar + bzip2"
        case .tarXz: "Tar + xz"
        case .tarZst: "Tar + Zstandard"
        case .tarLz4: "Tar + LZ4"
        case .iso: "Disc image (ISO)"
        case .cpio: "cpio"
        case .xar: "XAR"
        case .cab: "Windows Cabinet"
        case .lha: "LHA"
        case .gzip: "gzip"
        case .bzip2: "bzip2"
        case .xz: "xz"
        case .zstd: "Zstandard"
        case .appleArchive: "Apple Archive"
        }
    }

    /// Virus scanners (ClamAV) can look inside these without extracting. Not inside zstd, LZ4 or Apple Archive.
    public var scannerCanSeeInside: Bool { ![.tarZst, .zstd, .tarLz4, .appleArchive].contains(self) }

    /// One compressed file, not a bundle of files.
    public var isSingleFile: Bool { [.gzip, .bzip2, .xz, .zstd].contains(self) }

    /// Formats Sorvik can create, in menu order.
    public static let creatable: [ArchiveFormat] = [.zip, .sevenZip, .tarGz, .tarXz, .tarBz2, .tarZst]

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .sevenZip: "7z"
        case .tarGz: "tar.gz"
        case .tarBz2: "tar.bz2"
        case .tarXz: "tar.xz"
        case .tarZst: "tar.zst"
        case .tarLz4: "tar.lz4"
        default: rawValue
        }
    }

    public var hint: String {
        switch self {
        case .zip: "Opens everywhere: Mac, Windows, phones. Can have a password."
        case .sevenZip: "Smaller files. Needs 7-Zip or a similar app to open on Windows."
        case .tarGz: "Common on Linux and for code. Quick."
        case .tarXz: "Very small, slower to make."
        case .tarBz2: "Older Linux format. Smaller than gzip."
        case .tarZst: "Fast and small. Needs zstd to open."
        default: ""
        }
    }

    /// The Homebrew tool this format needs, if any.
    public var requiredTool: ArchiveTools.Optional? {
        switch self {
        case .tarZst, .zstd: .zstd
        case .tarLz4: .lz4
        default: nil
        }
    }
}

public enum CompressionLevel: String, CaseIterable, Identifiable, Sendable {
    case fast, normal, smallest
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fast: "Fastest"
        case .normal: "Normal"
        case .smallest: "Smallest"
        }
    }

    func value(for format: ArchiveFormat) -> Int {
        switch (self, format) {
        case (.fast, _): 1
        case (.normal, .tarZst): 3
        case (.normal, _): 6
        case (.smallest, .tarZst): 19
        case (.smallest, _): 9
        }
    }
}

// MARK: - Tools

public struct ArchiveTools: Sendable {
    public enum Optional: String, Sendable { case zstd, lz4, sevenZip }

    public var bsdtar = URL(fileURLWithPath: "/usr/bin/bsdtar")
    public var zstd: URL?
    public var lz4: URL?
    /// Homebrew's `7zz` (sevenzip) or `7z` (p7zip).
    public var sevenZip: URL?

    public init(zstd: URL? = nil, lz4: URL? = nil, sevenZip: URL? = nil) {
        self.zstd = zstd
        self.lz4 = lz4
        self.sevenZip = sevenZip
    }

    public static func find() -> ArchiveTools {
        func look(_ names: [String]) -> URL? {
            for dir in ToolLocator.searchDirectories {
                for name in names where FileManager.default.isExecutableFile(atPath: dir + "/" + name) {
                    return URL(fileURLWithPath: dir + "/" + name)
                }
            }
            return nil
        }
        return ArchiveTools(zstd: look(["zstd"]), lz4: look(["lz4"]), sevenZip: look(["7zz", "7z"]))
    }

    public func has(_ tool: Optional) -> Bool {
        switch tool {
        case .zstd: zstd != nil
        case .lz4: lz4 != nil
        case .sevenZip: sevenZip != nil
        }
    }

    /// bsdtar runs zstd and lz4 itself, so their folders go on its PATH. UTF-8 keeps names readable.
    var environment: [String: String] {
        var dirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        for tool in [zstd, lz4] { if let dir = tool?.deletingLastPathComponent().path, !dirs.contains(dir) { dirs.append(dir) } }
        return ["PATH": dirs.joined(separator: ":"), "LC_ALL": "en_US.UTF-8", "HOME": NSHomeDirectory()]
    }
}

// MARK: - What's inside

public struct ArchiveEntry: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable { case file, folder, link }

    public var id: String { path }
    /// Path inside the archive, without a leading "./".
    public var path: String
    public var kind: Kind
    public var size: Int64
    public var linkTarget: String?
    public var executable: Bool
    /// The name exactly as the archive stores it (maybe with "./"), for picking entries.
    public var archivePath: String

    public init(path: String, kind: Kind, size: Int64, linkTarget: String? = nil, executable: Bool, archivePath: String? = nil) {
        self.path = path
        self.kind = kind
        self.size = size
        self.linkTarget = linkTarget
        self.executable = executable
        self.archivePath = archivePath ?? path
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// Paths with ".." or a leading "/" would land outside the folder; they are skipped.
    public var isUnsafe: Bool {
        path.hasPrefix("/") || path.split(separator: "/").contains("..")
    }

    /// Links that point outside the extracted folder.
    public var linkLeavesFolder: Bool {
        guard let target = linkTarget else { return false }
        if target.hasPrefix("/") { return true }
        var depth = path.split(separator: "/").count - 1
        for part in target.split(separator: "/") {
            if part == ".." { depth -= 1 } else if part != "." { depth += 1 }
            if depth < 0 { return true }
        }
        return false
    }

    static let runnableExtensions: Set<String> = ["app", "pkg", "mpkg", "dmg", "command", "sh", "tool", "scpt", "applescript",
                                                  "workflow", "jar", "exe", "bat", "cmd", "msi", "ps1", "vbs", "terminal"]

    static let bundleExtensions: Set<String> = ["app", "pkg", "mpkg", "framework", "bundle", "plugin", "kext"]

    /// The app or installer this entry is part of ("Tool.app"), or nil.
    var bundleRoot: String? {
        let parts = path.split(separator: "/")
        guard let i = parts.firstIndex(where: { Self.bundleExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) else { return nil }
        return parts[...i].joined(separator: "/")
    }

    /// A loose script, program or installer file (not inside an app).
    public var isRunnableFile: Bool {
        guard bundleRoot == nil, kind == .file else { return false }
        return Self.runnableExtensions.contains((path as NSString).pathExtension.lowercased()) || executable
    }
}

public enum ArchiveWarning: Sendable, Equatable {
    case unsafePaths(Int)
    case linksOutside(Int)
    case bomb(expanded: Int64, ratio: Int)
    case runnable(count: Int, examples: [String])
    case encryptedNeeds7Zip
    /// Part of the archive couldn't be read; the list shows what could.
    case damaged
    /// The scan before extracting can't see inside, so Sorvik scans the files right after.
    case scannedAfterExtract(password: Bool, format: String)

    public var text: String {
        switch self {
        case .unsafePaths(let n):
            "\(n) item\(n == 1 ? "" : "s") would land outside the folder. They will be skipped."
        case .linksOutside(let n):
            "\(n) link\(n == 1 ? " points" : "s point") outside the archive's folder."
        case .bomb(let expanded, let ratio):
            "Grows to \(ByteCountFormatter.string(fromByteCount: expanded, countStyle: .file)), \(ratio) times its size. This could be a zip bomb."
        case .runnable(let count, let examples):
            "\(count) app\(count == 1 ? "" : "s"), installer\(count == 1 ? "" : "s") or script\(count == 1 ? "" : "s") inside (\(examples.joined(separator: ", "))). Scan before opening."
        case .scannedAfterExtract(let password, let format):
            password
                ? "Has a password, so virus scanners can't look inside before extracting. Sorvik scans the files right after extracting."
                : format == "split"
                ? "Split into parts, so virus scanners can't look inside before extracting. Sorvik scans the files right after extracting."
                : "Virus scanners can't look inside \(format) files. Sorvik scans the files right after extracting."
        case .damaged:
            "This archive is damaged. Some files may be missing from the list. Sorvik will extract as much as it can."
        case .encryptedNeeds7Zip:
            "This archive has a password. macOS's own tools can't open password-protected 7z or RAR files. Install 7-Zip with Homebrew: brew install sevenzip"
        }
    }

    public var isSerious: Bool {
        switch self {
        case .runnable, .scannedAfterExtract, .damaged: false
        default: true
        }
    }
}

public struct ArchiveListing: Sendable {
    public var url: URL
    public var format: ArchiveFormat
    public var entries: [ArchiveEntry]
    public var archiveSize: Int64
    public var encrypted: Bool
    /// False for formats that don't record sizes up front (Apple Archive, single compressed files).
    public var sizesKnown: Bool
    /// Reading stopped partway; `entries` holds what could be read.
    public var damaged = false
    /// Set for a split archive; `url` is then its first part.
    public var parts: ArchiveParts?
    /// The file the tools read: `url`, or a joined copy of a split archive.
    public var source: URL

    public init(url: URL, format: ArchiveFormat, entries: [ArchiveEntry], archiveSize: Int64, encrypted: Bool, sizesKnown: Bool,
                damaged: Bool = false, parts: ArchiveParts? = nil, source: URL? = nil) {
        self.url = url
        self.format = format
        self.entries = entries
        self.archiveSize = archiveSize
        self.encrypted = encrypted
        self.sizesKnown = sizesKnown
        self.damaged = damaged
        self.parts = parts
        self.source = source ?? url
    }

    public var files: [ArchiveEntry] { entries.filter { $0.kind != .folder } }
    public var expandedSize: Int64 { entries.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) } }

    /// Apps, installers and scripts inside: worth a scan before opening. An app counts once.
    public var runnableItems: [String] {
        var seen = Set<String>()
        var items: [String] = []
        for entry in entries {
            let item = entry.bundleRoot.flatMap { ArchiveEntry.runnableExtensions.contains(($0 as NSString).pathExtension.lowercased()) ? $0 : nil }
                ?? (entry.isRunnableFile ? entry.path : nil)
            if let item, seen.insert(item).inserted { items.append(item) }
        }
        return items
    }

    /// The extracted files get scanned right away: the scan before couldn't see inside.
    public var needsScanAfterExtract: Bool { encrypted || !format.scannerCanSeeInside || parts != nil }

    public var warnings: [ArchiveWarning] {
        var list: [ArchiveWarning] = []
        if damaged { list.append(.damaged) }
        if needsScanAfterExtract {
            list.append(.scannedAfterExtract(password: encrypted, format: parts != nil ? "split" : format.title))
        }
        let unsafe = entries.filter(\.isUnsafe).count
        if unsafe > 0 { list.append(.unsafePaths(unsafe)) }
        let links = entries.filter(\.linkLeavesFolder).count
        if links > 0 { list.append(.linksOutside(links)) }
        if sizesKnown, archiveSize > 0, expandedSize > 1_000_000_000 {
            let ratio = Int(expandedSize / archiveSize)
            if ratio >= 100 { list.append(.bomb(expanded: expandedSize, ratio: ratio)) }
        }
        let runnable = runnableItems
        if !runnable.isEmpty {
            list.append(.runnable(count: runnable.count, examples: runnable.prefix(3).map { ($0 as NSString).lastPathComponent }))
        }
        return list
    }
}

public enum ArchiveError: Error, LocalizedError, Equatable {
    case unknownFormat
    case needsTool(String)
    case passwordRequired
    case wrongPassword
    case encryptedNeeds7Zip
    case passwordNotSupported(String)
    case notEnoughSpace(needed: Int64, free: Int64)
    case nothingToArchive
    case missingParts([String])
    case partsCutShort
    /// Split archive and no 7-Zip: the parts have to be joined into one file first.
    case splitNeedsJoin(ArchiveParts)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownFormat: "Sorvik doesn't know this kind of file."
        case .needsTool(let tool): "This needs \(tool). Install it with Homebrew: brew install \(tool == "7-Zip" ? "sevenzip" : tool)"
        case .passwordRequired: "This archive has a password. Type it to extract."
        case .wrongPassword: "Wrong password."
        case .encryptedNeeds7Zip: ArchiveWarning.encryptedNeeds7Zip.text
        case .passwordNotSupported(let format): "\(format) files can't have a password here. Use ZIP, or install 7-Zip for 7z."
        case .notEnoughSpace(let needed, let free):
            "Not enough space: needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)), \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free."
        case .nothingToArchive: "Choose files or folders to compress."
        case .missingParts(let names):
            "Some parts of this split archive are missing: \(names.prefix(5).joined(separator: ", "))\(names.count > 5 ? "…" : ""). Put all parts in the same folder."
        case .partsCutShort: "The last part of this split archive is missing or still downloading."
        case .splitNeedsJoin(let parts):
            "This archive is split into \(parts.parts.count) parts. macOS's own tools can't read it in pieces. Install 7-Zip (brew install sevenzip) to open it right away, or join the parts into one temp file first."
        case .failed(let why): why
        }
    }
}

// MARK: - Reading

public struct ArchiveReader: Sendable {
    public var tools: ArchiveTools

    public init(tools: ArchiveTools = .find()) { self.tools = tools }

    /// Lists `url`. Any part of a split archive opens the whole set; `joined` is a joined copy of it
    /// (from `ArchiveJoiner`), needed when 7-Zip isn't installed.
    public func list(_ url: URL, joined: URL? = nil) async throws -> ArchiveListing {
        guard let format = ArchiveFormat.detect(url) else { throw ArchiveError.unknownFormat }
        let parts = ArchiveParts.find(url)
        if let parts {
            if !parts.missing.isEmpty { throw ArchiveError.missingParts(parts.missing) }
            if parts.cutShort { throw ArchiveError.partsCutShort }
            if tools.sevenZip == nil && joined == nil {
                throw ArchiveJoiner.canJoin(parts) ? ArchiveError.splitNeedsJoin(parts) : ArchiveError.needsTool("7-Zip")
            }
        }
        let shown = parts?.first ?? url
        let url = joined ?? shown
        let size = parts?.totalSize ?? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        var listing = ArchiveListing(url: shown, format: format, entries: [], archiveSize: size, encrypted: false, sizesKnown: true,
                                     parts: parts, source: url)

        if let tool = format.requiredTool, !tools.has(tool) { throw ArchiveError.needsTool(tool.rawValue) }
        if format.isSingleFile {
            listing.entries = [ArchiveEntry(path: ArchiveFormat.baseName(url), kind: .file, size: 0, executable: false)]
            listing.sizesKnown = false
            return listing
        }
        if format == .appleArchive {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/aa"), ["list", "-i", url.path])
            guard result.exitCode == 0 else { throw ArchiveError.failed(Self.reason(result.stdout + result.stderr) ?? "Couldn't read the archive.") }
            listing.entries = result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.map {
                ArchiveEntry(path: $0, kind: .file, size: 0, executable: false)
            }
            listing.sizesKnown = false
            return listing
        }
        if let sevenZip = tools.sevenZip, format == .sevenZip || format == .rar || (parts != nil && joined == nil) {
            let result = try await ProcessRunner.run(sevenZip, ["l", "-slt", "-ba", "-p", url.path], environment: tools.environment)
            let text = result.stdout + result.stderr
            if text.contains("Wrong password") || text.contains("Can not open encrypted archive") {
                listing.encrypted = true
                return listing
            }
            let parsed = Self.parseSevenZip(result.stdout)
            guard result.exitCode == 0 || !parsed.entries.isEmpty else { throw ArchiveError.failed(Self.reason(text) ?? "Couldn't read the archive.") }
            listing.entries = parsed.entries
            listing.encrypted = parsed.encrypted
            listing.damaged = result.exitCode != 0
            return listing
        }
        // A dummy password stops bsdtar from asking for one forever; names are readable without it.
        let result = try await ProcessRunner.run(tools.bsdtar, ["-tvf", url.path, "--passphrase", "-"], environment: tools.environment)
        let text = result.stdout + result.stderr
        if result.exitCode != 0 {
            if text.lowercased().contains("encrypted") {
                listing.encrypted = true
                listing.entries = Self.parseBsdtar(result.stdout)
                return listing
            }
            // a damaged archive still lists everything before the damage
            let partial = Self.parseBsdtar(result.stdout)
            guard !partial.isEmpty else {
                let why = Self.reason(result.stderr) ?? "Couldn't read the archive."
                // libarchive misreads some valid 7z/RAR files (e.g. 7z with permissions on only some entries)
                if format == .sevenZip || format == .rar, tools.sevenZip == nil {
                    throw ArchiveError.failed("\(why). macOS's own tools can't read this \(format.title) file, but 7-Zip can. Install it with Homebrew: brew install sevenzip")
                }
                throw ArchiveError.failed(why)
            }
            listing.entries = partial
            listing.damaged = true
            if format == .zip { listing.encrypted = ZipInspector.isEncrypted(url) }
            return listing
        }
        listing.entries = Self.parseBsdtar(result.stdout)
        if format == .zip { listing.encrypted = ZipInspector.isEncrypted(url) }
        return listing
    }

    /// Parses `bsdtar -tv` lines: "-rw-r--r--  0 501  20  6 Dec  2 17:59 ./a.txt".
    static func parseBsdtar(_ text: String) -> [ArchiveEntry] {
        let regex = #/^([dlcbps\-hT][rwxsStT\-]{9})[@+.]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+\S+\s+\d+\s+\S+\s(.+)$/#
        var entries: [ArchiveEntry] = []
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            guard let m = line.wholeMatch(of: regex) else { continue }
            let mode = String(m.1)
            var name = String(m.3)
            var target: String?
            let kind: ArchiveEntry.Kind
            switch mode.first {
            case "d": kind = .folder
            case "l":
                kind = .link
                if let arrow = name.range(of: " -> ") {
                    target = String(name[arrow.upperBound...])
                    name = String(name[..<arrow.lowerBound])
                }
            case "h":
                kind = .file
                if let arrow = name.range(of: " link to ") { name = String(name[..<arrow.lowerBound]) }
            default: kind = .file
            }
            let path = clean(name)
            guard !path.isEmpty, path != ".", seen.insert(path).inserted else { continue }
            var raw = name
            while raw.hasSuffix("/") && raw.count > 1 { raw.removeLast() }
            entries.append(ArchiveEntry(path: path, kind: kind, size: Int64(m.2) ?? 0, linkTarget: target,
                                        executable: kind == .file && mode.contains("x"), archivePath: raw))
        }
        return entries
    }

    /// Parses `7zz l -slt -ba`: blocks of "Key = value" lines.
    static func parseSevenZip(_ text: String) -> (entries: [ArchiveEntry], encrypted: Bool) {
        var entries: [ArchiveEntry] = []
        var encrypted = false
        var block: [String: String] = [:]
        func flush() {
            defer { block = [:] }
            guard let path = block["Path"].map(clean), !path.isEmpty else { return }
            if block["Encrypted"] == "+" { encrypted = true }
            let folder = block["Folder"] == "+" || (block["Attributes"]?.hasPrefix("D") ?? false)
            let link = block["Symbolic Link"].flatMap { $0.isEmpty ? nil : $0 }
            let attributes = block["Attributes"] ?? ""
            entries.append(ArchiveEntry(path: path, kind: folder ? .folder : link != nil ? .link : .file,
                                        size: Int64(block["Size"] ?? "") ?? 0, linkTarget: link,
                                        executable: attributes.contains("-rwx") || attributes.range(of: #"x[r-]"#, options: .regularExpression) != nil))
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { flush(); continue }
            guard let eq = line.range(of: " = ") else { continue }
            let key = String(line[..<eq.lowerBound])
            if key == "Path", block["Path"] != nil { flush() }
            block[key] = String(line[eq.upperBound...])
        }
        flush()
        return (entries, encrypted)
    }

    static func clean(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        while p.hasSuffix("/") && p.count > 1 { p.removeLast() }
        return p
    }

    /// The useful part of a tool's error output.
    static func reason(_ text: String) -> String? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("Error exit delayed") }
        let picked = lines.last { $0.lowercased().contains("error") } ?? lines.last
        return picked?.replacingOccurrences(of: "bsdtar: ", with: "")
    }
}

/// Reads a ZIP's central directory to see whether any entry has a password.
enum ZipInspector {
    static func isEncrypted(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 22 else { return false }
        // The end record is in the last 64 KB + 22 bytes.
        let tail = min(size, 65_557)
        try? handle.seek(toOffset: size - tail)
        guard let data = try? handle.read(upToCount: Int(tail)) else { return false }
        let bytes = [UInt8](data)
        guard let end = stride(from: bytes.count - 22, through: 0, by: -1).first(where: {
            bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4b && bytes[$0 + 2] == 0x05 && bytes[$0 + 3] == 0x06
        }) else { return false }
        func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u16(b, i)) | UInt64(u16(b, i + 2)) << 16 }
        let count = u16(bytes, end + 10)
        let dirSize = u32(bytes, end + 12)
        var dirOffset = u32(bytes, end + 16)
        // split ZIP parts put together: the stored offset is per part, but the directory sits right before the end record
        let endAt = size - tail + UInt64(end)
        if dirSize <= endAt {
            let i = end - Int(dirSize)
            if i >= 0, bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x01, bytes[i + 3] == 0x02 { dirOffset = endAt - dirSize }
        }
        // ZIP64 archives put 0xFFFFFFFF here; read just the first entry then.
        guard dirOffset < size, dirSize < 64_000_000 else { return false }
        try? handle.seek(toOffset: dirOffset)
        guard let dirData = try? handle.read(upToCount: Int(min(dirSize, size - dirOffset))) else { return false }
        let dir = [UInt8](dirData)
        var i = 0
        for _ in 0..<max(count, 1) {
            guard i + 46 <= dir.count, dir[i] == 0x50, dir[i + 1] == 0x4b, dir[i + 2] == 0x01, dir[i + 3] == 0x02 else { break }
            if u16(dir, i + 8) & 1 == 1 { return true }
            i += 46 + u16(dir, i + 28) + u16(dir, i + 30) + u16(dir, i + 32)
        }
        return false
    }
}

// MARK: - Extracting

public struct ArchiveExtractor: Sendable {
    public var tools: ArchiveTools

    public init(tools: ArchiveTools = .find()) { self.tools = tools }

    /// Extracts into a new folder named after the archive, next to it (or in `parent`).
    /// The folder is made first and files land in it as they come out. A broken entry doesn't stop
    /// the rest: whatever came out is kept and the broken ones are listed in `failed`.
    /// `only` picks entries (paths as listed); nil means everything.
    public func extract(_ listing: ArchiveListing, into parent: URL? = nil, only: [String]? = nil, password: String? = nil,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ArchiveExtraction {
        let format = listing.format
        if let tool = format.requiredTool, !tools.has(tool) { throw ArchiveError.needsTool(tool.rawValue) }
        let usesSevenZip = tools.sevenZip != nil && (format == .sevenZip || format == .rar || listing.source == listing.parts?.first)
        if let parts = listing.parts, !usesSevenZip, listing.source == parts.first { throw ArchiveError.needsTool("7-Zip") }
        if listing.encrypted {
            if (format == .sevenZip || format == .rar) && !usesSevenZip { throw ArchiveError.encryptedNeeds7Zip }
            if password?.isEmpty ?? true { throw ArchiveError.passwordRequired }
        }
        let parent = parent ?? listing.url.deletingLastPathComponent()
        let fm = FileManager.default
        if listing.sizesKnown, let free = Self.freeSpace(parent), Self.expectedBytes(listing, only: only) > free {
            throw ArchiveError.notEnoughSpace(needed: Self.expectedBytes(listing, only: only), free: free)
        }

        let folder = Self.unique(parent.appendingPathComponent(ArchiveFormat.baseName(listing.url), isDirectory: true))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        // removed on cancel, wrong password or when nothing came out
        var keep = false
        defer { if !keep { try? fm.removeItem(at: folder) } }

        let env = tools.environment
        // tools report per file (or not at all), so one big file would stall the bar; bytes on disk keep it moving
        let bar = ProgressBar(progress)
        let progress: @Sendable (Double) -> Void = { bar.report($0) }
        let expected = listing.sizesKnown ? Self.expectedBytes(listing, only: only) : 0
        let watcher = expected > 0 ? Self.watchBytes(in: folder, expected: expected, report: progress) : nil
        defer { watcher?.cancel() }

        var failed = Set<String>()
        var trouble = ""
        switch format {
        case .gzip, .bzip2, .xz, .zstd:
            let out = folder.appendingPathComponent(ArchiveFormat.baseName(listing.url))
            let result = try await Self.decompressSingle(format, listing.source, to: out, tools: tools)
            try Self.check(result, format: format, usesSevenZip: false, staging: folder, picked: false)
        case .appleArchive:
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/aa"), ["extract", "-i", listing.source.path, "-d", folder.path])
            try Self.check(result, format: format, usesSevenZip: false, staging: folder, picked: false)
        default:
            let wanted = Self.wanted(listing, only: only)
            if usesSevenZip, let sevenZip = tools.sevenZip {
                // 7-Zip goes on past broken files by itself
                let result = try await ProcessRunner.run(sevenZip, ["x", listing.source.path, "-o" + folder.path, "-p" + (password ?? ""), "-y", "-bsp1", "-bso0", "-bse1"]
                    + (only ?? []), collectStdout: true, environment: env, mergeStderr: true) { line in
                    if let percent = line.firstMatch(of: #/(\d+)%/#).flatMap({ Double($0.1) }) { progress(percent / 100) }
                }
                try Self.checkPassword(result)
                if result.exitCode != 0 {
                    trouble = result.stdout + result.stderr
                    failed = Self.sevenZipFailures(trouble, known: Set(wanted.map(\.archivePath)))
                }
            } else {
                (failed, trouble) = try await extractWithBsdtar(listing, into: folder, only: only, wanted: wanted, password: password, progress: progress)
            }
            if !trouble.isEmpty { failed.formUnion(Self.incomplete(wanted, in: folder)) }
            for name in failed { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
        }
        watcher?.cancel()
        progress(1)

        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != ".DS_Store" }
        guard !items.isEmpty else {
            throw ArchiveError.failed(ArchiveReader.reason(trouble).map { "Nothing could be extracted: \($0)" } ?? "Nothing was extracted.")
        }
        keep = true
        Quarantine.copy(from: listing.url, to: folder)
        let byArchivePath = Dictionary(listing.entries.map { ($0.archivePath, $0.path) }, uniquingKeysWith: { a, _ in a })
        return ArchiveExtraction(url: folder, failed: failed.map { byArchivePath[$0] ?? $0 }.sorted())
    }

    /// bsdtar stops at the first entry it can't decompress, so this runs it again for what's left,
    /// skipping the broken ones, until a round brings nothing new. Returns broken names and the error text.
    private func extractWithBsdtar(_ listing: ArchiveListing, into folder: URL, only: [String]?, wanted: [ArchiveEntry], password: String?,
                                   progress: @escaping @Sendable (Double) -> Void) async throws -> (Set<String>, String) {
        let known = Set(wanted.map(\.archivePath))
        let total = Double(max(1, wanted.count))
        let counter = LineCounter()
        let log = ExtractLog(known: known)
        var trouble = ""
        let listFile = FileManager.default.temporaryDirectory.appendingPathComponent("sorvik-extract-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: listFile) }

        for round in 0..<200 {
            // a wrong or dummy password fails cleanly; no password at all makes bsdtar ask forever
            var args = ["-xvf", listing.source.path, "-C", folder.path, "--passphrase", password.flatMap { $0.isEmpty ? nil : $0 } ?? "-"]
            if round == 0 {
                if let only {
                    let byPath = Dictionary(listing.entries.map { ($0.path, $0.archivePath) }, uniquingKeysWith: { a, _ in a })
                    args += only.map { byPath[$0] ?? $0 }
                }
            } else {
                let left = log.remaining(wanted)
                if left.isEmpty { break }
                try Data(left.joined(separator: "\0").utf8).write(to: listFile)
                args += ["--null", "-T", listFile.path]
            }
            let before = log.doneCount
            let result = try await ProcessRunner.run(tools.bsdtar, args, environment: tools.environment, mergeStderr: true) { line in
                if log.record(line) { progress(min(1, Double(counter.next()) / total)) }
            }
            try Self.checkPassword(result)
            if result.exitCode == 0 || Self.onlySkippedUnsafe(result) { break }
            trouble += result.stdout + result.stderr
            if log.doneCount == before && round > 0 { break }
        }
        return (log.failed, trouble)
    }

    static func decompressSingle(_ format: ArchiveFormat, _ source: URL, to out: URL, tools: ArchiveTools) async throws -> ProcessResult {
        switch format {
        case .xz:
            return try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/compression_tool"), ["-decode", "-a", "lzma", "-i", source.path, "-o", out.path])
        case .zstd:
            guard let zstd = tools.zstd else { throw ArchiveError.needsTool("zstd") }
            return try await ProcessRunner.run(zstd, ["-d", "-q", "-o", out.path, source.path])
        default:
            // gzip and bzip2 write to stdout; `exec` lets a cancel stop the tool itself.
            let tool = format == .gzip ? "/usr/bin/gzip" : "/usr/bin/bzip2"
            return try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "exec \"$0\" -dc \"$1\" > \"$2\"", tool, source.path, out.path])
        }
    }

    /// Files and links to extract: everything, or what's inside the picked entries. Unsafe paths are skipped anyway.
    static func wanted(_ listing: ArchiveListing, only: [String]?) -> [ArchiveEntry] {
        let picked = only.map(Set.init)
        return listing.entries.filter { entry in
            guard entry.kind != .folder, !entry.isUnsafe else { return false }
            guard let picked else { return true }
            return picked.contains(entry.path) || picked.contains { entry.path.hasPrefix($0 + "/") }
        }
    }

    /// Files missing or shorter than the listing says, after a run that had errors.
    static func incomplete(_ wanted: [ArchiveEntry], in folder: URL) -> Set<String> {
        var out = Set<String>()
        for entry in wanted where entry.kind == .file {
            let url = folder.appendingPathComponent(entry.path)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { out.insert(entry.archivePath); continue }
            if Int64(size) < entry.size { out.insert(entry.archivePath) }
        }
        return out
    }

    /// "ERROR: Data Error : d/f.txt" lines from 7-Zip.
    static func sevenZipFailures(_ text: String, known: Set<String>) -> Set<String> {
        var out = Set<String>()
        for line in text.split(separator: "\n") where line.hasPrefix("ERROR:") {
            guard let sep = line.range(of: " : ") else { continue }
            let name = line[sep.upperBound...].trimmingCharacters(in: .whitespaces)
            if known.contains(name) { out.insert(name) }
        }
        return out
    }

    static func checkPassword(_ result: ProcessResult) throws {
        let lower = (result.stdout + result.stderr).lowercased()
        if lower.contains("incorrect passphrase") || lower.contains("wrong password") { throw ArchiveError.wrongPassword }
        if lower.contains("encrypted, but currently not supported") || lower.contains("encryption is not supported") {
            throw ArchiveError.encryptedNeeds7Zip
        }
        if lower.contains("passphrase required") { throw ArchiveError.passwordRequired }
    }

    /// bsdtar exits with an error after skipping `..` or absolute paths; that alone is fine.
    static func onlySkippedUnsafe(_ result: ProcessResult) -> Bool {
        errorLines(result.stdout + result.stderr).isEmpty
    }

    static func errorLines(_ text: String) -> [Substring] {
        text.split(separator: "\n").filter { line in
            let l = line.lowercased()
            guard l.contains("error") || l.contains(": ") else { return false }
            if line.hasPrefix("x ") && !l.contains(": ") { return false }
            return !(l.contains("path contains '..'") || l.contains("removing leading '/'") || l.contains("error exit delayed")
                     || l.contains("path is absolute"))
        }
    }

    /// For tools that do all or nothing (single files, Apple Archive).
    static func check(_ result: ProcessResult, format: ArchiveFormat, usesSevenZip: Bool, staging: URL, picked: Bool) throws {
        try checkPassword(result)
        guard result.exitCode != 0 else { return }
        let errors = errorLines(result.stdout + result.stderr)
        let hasOutput = ((try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty == false)
        if errors.isEmpty && hasOutput { return }
        throw ArchiveError.failed(ArchiveReader.reason(errors.map(String.init).joined(separator: "\n")) ?? "Couldn't extract (code \(result.exitCode)).")
    }

    static func freeSpace(_ folder: URL) -> Int64? {
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return nil }
        // "important usage" counts space macOS can purge, but is 0 on ExFAT and other non-APFS drives
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(values.volumeAvailableCapacity ?? 0)
        let best = max(important, plain)
        return best > 0 ? best : nil
    }

    /// "name", then "name 2", "name 3"… so nothing is ever overwritten.
    public static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        // Keep multi-part endings like ".tar.gz" together.
        let ending = ArchiveFormat.endings.first { name.lowercased().hasSuffix($0.0) && name.count > $0.0.count }?.0
            ?? (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
        let stem = String(name.dropLast(ending.count))
        var n = 2
        while true {
            let candidate = parent.appendingPathComponent("\(stem) \(n)\(ending)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

extension ArchiveExtractor {
    /// Bytes the picked entries (and everything inside picked folders) will take.
    static func expectedBytes(_ listing: ArchiveListing, only: [String]?) -> Int64 {
        guard let only else { return listing.expandedSize }
        let picked = Set(only)
        return listing.entries.reduce(0) { sum, entry in
            guard entry.kind == .file else { return sum }
            let inside = picked.contains(entry.path) || picked.contains { entry.path.hasPrefix($0 + "/") }
            return inside ? sum + entry.size : sum
        }
    }

    /// Checks how much has been written into `folder` a few times a second, until cancelled.
    static func watchBytes(in folder: URL, expected: Int64, report: @escaping @Sendable (Double) -> Void) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                report(min(0.99, Double(bytesWritten(in: folder)) / Double(expected)))
            }
        }
    }

    static func bytesWritten(in folder: URL) -> Int64 {
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}

/// Passes progress on, but never lets the bar go backwards when two sources report.
final class ProgressBar: @unchecked Sendable {
    private let lock = NSLock()
    private var shown = 0.0
    private let send: @Sendable (Double) -> Void
    init(_ send: @escaping @Sendable (Double) -> Void) { self.send = send }
    func report(_ value: Double) {
        lock.lock()
        guard value > shown else { lock.unlock(); return }
        shown = value
        lock.unlock()
        send(value)
    }
}

/// What an extraction made: the new folder, and entries that were broken and left out.
public struct ArchiveExtraction: Sendable, Equatable {
    public var url: URL
    /// Paths inside the archive that couldn't be extracted.
    public var failed: [String]
    public init(url: URL, failed: [String] = []) {
        self.url = url
        self.failed = failed
    }
}

/// Follows bsdtar's "x name" lines: which entries came out and which broke ("x name: error").
final class ExtractLog: @unchecked Sendable {
    private let lock = NSLock()
    private let known: Set<String>
    private var done = Set<String>()
    private var broken = Set<String>()
    init(known: Set<String>) { self.known = known }

    /// True for an "x" line, so the caller can move the bar.
    func record(_ line: String) -> Bool {
        guard line.hasPrefix("x ") else { return false }
        let rest = String(line.dropFirst(2))
        lock.lock(); defer { lock.unlock() }
        if known.contains(rest) {
            done.insert(rest)
            return true
        }
        // names can hold ": " too, so try each split
        var search = rest.startIndex..<rest.endIndex
        while let sep = rest.range(of: ": ", range: search) {
            let name = String(rest[..<sep.lowerBound])
            if known.contains(name) {
                broken.insert(name)
                done.remove(name)
                break
            }
            search = sep.upperBound..<rest.endIndex
        }
        return true
    }

    var doneCount: Int { lock.lock(); defer { lock.unlock() }; return done.count }
    var failed: Set<String> { lock.lock(); defer { lock.unlock() }; return broken }

    func remaining(_ wanted: [ArchiveEntry]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return wanted.map(\.archivePath).filter { !done.contains($0) && !broken.contains($0) }
    }
}

/// Counts progress lines from a tool's output, safely across threads.
final class LineCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return count
    }
}

/// Files from a downloaded archive keep the download's quarantine mark, like Archive Utility does,
/// so Gatekeeper still checks apps that came out of it.
enum Quarantine {
    static let name = "com.apple.quarantine"

    static func copy(from source: URL, to target: URL) {
        let size = getxattr(source.path, name, nil, 0, 0, 0)
        guard size > 0 else { return }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(source.path, name, &value, size, 0, 0) == size else { return }
        func mark(_ path: String) { _ = setxattr(path, name, value, size, 0, XATTR_NOFOLLOW) }
        mark(target.path)
        if let walker = FileManager.default.enumerator(atPath: target.path) {
            for case let sub as String in walker { mark(target.appendingPathComponent(sub).path) }
        }
    }
}

// MARK: - Creating

public struct ArchiveCreator: Sendable {
    public var tools: ArchiveTools

    public init(tools: ArchiveTools = .find()) { self.tools = tools }

    public struct Options: Sendable, Equatable {
        public var format: ArchiveFormat
        public var level: CompressionLevel
        public var password: String?
        /// Keeps Finder tags, extended attributes and resource forks ("._" files on other systems).
        public var keepMacDetails: Bool
        public init(format: ArchiveFormat = .zip, level: CompressionLevel = .normal, password: String? = nil, keepMacDetails: Bool = false) {
            self.format = format
            self.level = level
            self.password = password
            self.keepMacDetails = keepMacDetails
        }
    }

    /// Why these options can't be used, or nil.
    public func problem(_ options: Options) -> String? {
        if !ArchiveFormat.creatable.contains(options.format) { return "Sorvik can't create \(options.format.title) files." }
        if let tool = options.format.requiredTool, !tools.has(tool) { return "\(options.format.title) needs \(tool.rawValue). Install it with Homebrew: brew install \(tool.rawValue)" }
        if let password = options.password, !password.isEmpty {
            if options.format == .sevenZip && tools.sevenZip == nil { return "A 7z password needs 7-Zip. Install it with Homebrew: brew install sevenzip" }
            if options.format != .zip && options.format != .sevenZip { return "Only ZIP and 7z files can have a password." }
        }
        return nil
    }

    /// The archive's name: the item's name for one item, "Archive" for several.
    public static func defaultName(for items: [URL]) -> String {
        items.count == 1 ? items[0].lastPathComponent : "Archive"
    }

    /// Creates the archive next to the first item (or in `folder`) and returns it.
    public func create(_ items: [URL], name: String? = nil, in folder: URL? = nil, options: Options,
                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard !items.isEmpty else { throw ArchiveError.nothingToArchive }
        if let problem = problem(options) {
            if options.password?.isEmpty == false { throw ArchiveError.passwordNotSupported(options.format.title) }
            throw ArchiveError.failed(problem)
        }
        let fm = FileManager.default
        let folder = folder ?? items[0].deletingLastPathComponent()
        let base = (name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultName(for: items)
        let target = ArchiveExtractor.unique(folder.appendingPathComponent(base + "." + options.format.fileExtension))
        let partial = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).partial")
        defer { try? fm.removeItem(at: partial) }

        let total = Double(max(1, Self.count(items)))
        let counter = LineCounter()
        let password = options.password.flatMap { $0.isEmpty ? nil : $0 }
        let result: ProcessResult
        if options.format == .sevenZip, password != nil, let sevenZip = tools.sevenZip {
            // 7-Zip takes paths; run it from the items' folder so the archive has short names.
            result = try await ProcessRunner.run(sevenZip, ["a", "-t7z", "-mx=\(options.level.value(for: .sevenZip))", "-mhe=on",
                                                            "-p" + password!, "-bsp1", "-bso0", "-bse1", "-xr!.DS_Store", partial.path]
                                                 + items.map(\.path), environment: tools.environment, mergeStderr: true) { line in
                if let percent = line.firstMatch(of: #/(\d+)%/#).flatMap({ Double($0.1) }) { progress(percent / 100) }
            }
        } else {
            var args = ["-c", "-v", "-f", partial.path] + Self.formatArguments(options, password: password)
            if !options.keepMacDetails { args.append("--no-mac-metadata") }
            args += ["--exclude", ".DS_Store"]
            for item in items { args += ["-C", item.deletingLastPathComponent().path, item.lastPathComponent] }
            result = try await ProcessRunner.run(tools.bsdtar, args, environment: tools.environment, mergeStderr: true) { line in
                if line.hasPrefix("a ") { progress(min(1, Double(counter.next()) / total)) }
            }
        }
        guard result.exitCode == 0, fm.fileExists(atPath: partial.path) else {
            throw ArchiveError.failed(ArchiveReader.reason(result.stdout + result.stderr) ?? "Couldn't create the archive.")
        }
        try fm.moveItem(at: partial, to: target)
        progress(1)
        return target
    }

    static func formatArguments(_ options: Options, password: String?) -> [String] {
        let level = options.level.value(for: options.format)
        switch options.format {
        case .zip:
            var opts = "zip:compression-level=\(level)"
            if password != nil { opts += ",zip:encryption=aes256" }
            return ["--format", "zip", "--options", opts] + (password.map { ["--passphrase", $0] } ?? [])
        case .sevenZip: return ["--format", "7zip", "--options", "7zip:compression-level=\(level)"]
        case .tarGz: return ["-z", "--options", "gzip:compression-level=\(level)"]
        case .tarBz2: return ["-j", "--options", "bzip2:compression-level=\(level)"]
        case .tarXz: return ["-J", "--options", "xz:compression-level=\(level)"]
        case .tarZst: return ["--zstd", "--options", "zstd:compression-level=\(level)"]
        case .tarLz4: return ["--lz4"]
        default: return []
        }
    }

    /// Number of files and folders, for the progress bar.
    static func count(_ items: [URL]) -> Int {
        var n = 0
        for item in items {
            n += 1
            if let walker = FileManager.default.enumerator(atPath: item.path) {
                while walker.nextObject() != nil { n += 1 }
            }
        }
        return n
    }
}

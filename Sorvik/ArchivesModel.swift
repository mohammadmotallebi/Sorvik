import AppKit
import SorvikCore
import Observation
import UniformTypeIdentifiers

/// State for the Archives section: look inside and extract compressed files, or make new ones.
@MainActor
@Observable
final class ArchivesModel {
    enum Mode: String, CaseIterable, Identifiable {
        case open = "Open & Extract", create = "Create"
        var id: String { rawValue }
    }

    var mode: Mode = .open
    private(set) var tools = ArchiveTools.find()

    // Open & Extract
    private(set) var listing: ArchiveListing?
    private(set) var isReading = false
    private(set) var readError: String?
    /// A split archive that can be opened after joining its parts (no 7-Zip).
    private(set) var joinable: ArchiveParts?
    /// Temp folder holding the joined copy of a split archive; deleted when another archive opens.
    @ObservationIgnored private var joinedFolder: URL?
    var selection = Set<ArchiveEntry.ID>()
    var filter = ""
    var password = ""
    /// nil = next to the archive.
    var destination: URL?

    // Create
    private(set) var items: [URL] = []
    var options = ArchiveCreator.Options()
    var name = ""

    // Running work, shared by both tabs.
    private(set) var progress: Double?
    private(set) var busyText = ""
    /// `failed`: broken entries that were left out.
    private(set) var result: (url: URL, text: String, failed: [String])?
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Set by `AppState`: scans a folder or file; false when another scan is running.
    @ObservationIgnored var scanHandler: ((URL) -> Bool)?
    /// The last extraction couldn't be checked inside beforehand (password, zstd…): scan what came out.
    @ObservationIgnored private var scanAfterExtract = false
    /// Set by `AppState`: scans temp copies of files from inside an archive; false when another scan is running.
    @ObservationIgnored var scanInsideHandler: ((ArchiveScan, URL) -> Bool)?
    @ObservationIgnored var isScanRunning: () -> Bool = { false }
    /// Set by `AppState`: the size limit from Settings. Bigger files are skipped by a normal scan.
    @ObservationIgnored var sizeLimit: () -> Int64 = { 100 * 1024 * 1024 }
    /// Files being extracted to a temp folder to be scanned.
    @ObservationIgnored private var scanInside: (archive: URL, folder: URL)?

    var isBusy: Bool { progress != nil }

    var visibleEntries: [ArchiveEntry] {
        guard let listing else { return [] }
        let query = filter.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? listing.entries : listing.entries.filter { $0.path.localizedCaseInsensitiveContains(query) }
    }

    func refreshTools() { tools = ArchiveTools.find() }

    // MARK: Open

    func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = "Choose an archive"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        guard !isBusy else { return }
        if !autoExtract { extractQueue = [] }
        mode = .open
        removeJoinedCopy()
        joinable = nil
        listing = nil
        selection = []
        filter = ""
        password = ""
        destination = nil
        result = nil
        error = nil
        readError = nil
        refreshTools()
        read(url, joined: nil)
    }

    private func read(_ url: URL, joined: URL?) {
        isReading = true
        let tools = tools
        Task {
            do {
                let found = try await Task.detached { try await ArchiveReader(tools: tools).list(url, joined: joined) }.value
                listing = found
                FileLogger.shared.info("Archive opened: \(found.kind)\(found.viaSevenZip ? " (7-Zip)" : ""), \(found.entries.count) entries\(found.encrypted ? ", password" : "")"
                                       + (found.parts.map { ", \($0.parts.count) parts" } ?? ""))
            } catch {
                if case .splitNeedsJoin(let parts) = error as? ArchiveError { joinable = parts }
                // the joined copy is no use if it can't be read
                if joined != nil { removeJoinedCopy() }
                readError = (error as? ArchiveError) == .unknownFormat
                    ? "\(url.lastPathComponent) isn't an archive Sorvik can open."
                    : error.localizedDescription
                autoExtract = false
            }
            isReading = false
            autoExtractIfSafe()
            if readError != nil { extractNext() }
        }
    }

    // MARK: Extract from Finder

    /// Archives from Finder's "Extract with Sorvik", done one after another.
    @ObservationIgnored private var extractQueue: [URL] = []
    @ObservationIgnored private var autoExtract = false

    /// Opens each archive and extracts it next to itself. Stops and waits for the user when an archive
    /// needs a password or has a serious warning; the rest continue after that one is extracted.
    func quickExtract(_ urls: [URL]) {
        let archives = urls.filter { ArchiveFormat.looksLikeArchive($0) }
        guard !archives.isEmpty else {
            readError = "None of these are archives Sorvik can open."
            mode = .open
            return
        }
        extractQueue += archives
        if !isBusy && !isReading { extractNext() }
    }

    private func extractNext() {
        guard !extractQueue.isEmpty else { return }
        autoExtract = true
        open(extractQueue.removeFirst())
    }

    /// Called when a listing arrives.
    private func autoExtractIfSafe() {
        guard autoExtract, let listing else { return }
        autoExtract = false
        if listing.encrypted || listing.warnings.contains(where: \.isSerious) {
            FileLogger.shared.info("Archives: waiting for the user before extracting \(listing.url.lastPathComponent)")
            return
        }
        extract(picked: false)
    }

    // MARK: Split archives

    /// Joins the parts of a split archive into one temp file, then opens it. Only when 7-Zip isn't installed.
    func joinAndOpen() {
        guard let parts = joinable, !isBusy else { return }
        // 7-Zip installed since: it reads the parts as they are
        refreshTools()
        if tools.sevenZip != nil {
            open(parts.first)
            return
        }
        progress = 0
        busyText = "Joining \(parts.parts.count) parts…"
        result = nil
        error = nil
        FileLogger.shared.info("Archives: joining \(parts.parts.count) parts of \(parts.first.lastPathComponent)")
        task = Task {
            do {
                let job = Task.detached {
                    try await ArchiveJoiner.join(parts) { value in Task { @MainActor [weak self] in if self?.progress != nil { self?.progress = value } } }
                }
                let joined = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                joinedFolder = joined.deletingLastPathComponent()
                joinable = nil
                readError = nil
                progress = nil
                task = nil
                read(parts.first, joined: joined)
                return
            } catch is CancellationError {
                error = "Stopped. Nothing was left behind."
            } catch {
                self.error = error.localizedDescription
                FileLogger.shared.info("Archives: join failed: \(error.localizedDescription)")
            }
            progress = nil
            task = nil
        }
    }

    private func removeJoinedCopy() {
        guard let folder = joinedFolder else { return }
        joinedFolder = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func close() {
        guard !isBusy else { return }
        removeJoinedCopy()
        joinable = nil
        listing = nil
        readError = nil
        result = nil
        error = nil
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Extract to"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url
    }

    /// `picked` = only the selected entries.
    func extract(picked: Bool) {
        guard let listing, !isBusy else { return }
        let only = picked ? listing.entries.filter { selection.contains($0.id) }.map(\.path) : nil
        if picked && (only ?? []).isEmpty { return }
        let password = password.isEmpty ? nil : password
        let destination = destination
        let tools = tools
        scanAfterExtract = listing.needsScanAfterExtract
        start("Extracting \(listing.url.lastPathComponent)…") { report in
            let done = try await ArchiveExtractor(tools: tools).extract(listing, into: destination, only: only, password: password, progress: report)
            return (done.url, "Extracted to \(done.url.lastPathComponent)" + Self.brokenNote(done.failed), done.failed)
        }
    }

    // MARK: Scan inside

    /// The archive is over the size limit, so a normal scan would skip it.
    var isTooBigForScan: Bool {
        guard let listing else { return false }
        return listing.archiveSize > sizeLimit()
    }

    /// Extracts the picked files (or all) to a temp folder and scans them there. The copies are deleted after.
    func scanInside(picked: Bool) {
        guard let listing, !isBusy else { return }
        if isScanRunning() {
            error = "A scan is already running. Try again when it ends."
            return
        }
        let only = picked ? listing.entries.filter { selection.contains($0.id) }.map(\.path) : nil
        if picked && (only ?? []).isEmpty { return }
        let folder: URL
        do {
            folder = try ArchiveScan.makeFolder()
        } catch {
            self.error = "Couldn't make a temp folder: \(error.localizedDescription)"
            return
        }
        scanInside = (listing.url, folder)
        let password = password.isEmpty ? nil : password
        let tools = tools
        let count = only?.count ?? listing.entries.count
        start("Getting \(count == 1 ? "1 item" : "\(count) items") ready to scan…") { report in
            let done = try await ArchiveExtractor(tools: tools).extract(listing, into: folder, only: only, password: password, progress: report)
            return (done.url, "Scanning files from \(listing.url.lastPathComponent)", done.failed)
        }
    }

    // MARK: Create

    func chooseItems() {
        let panel = NSOpenPanel()
        panel.title = "Choose files or folders to compress"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func add(_ urls: [URL]) {
        mode = .create
        result = nil
        error = nil
        for url in urls where !items.contains(url) { items.append(url) }
    }

    func remove(_ url: URL) { items.removeAll { $0 == url } }

    func clearItems() {
        items = []
        name = ""
    }

    var defaultName: String { ArchiveCreator.defaultName(for: items) }

    var createProblem: String? {
        if items.isEmpty { return "Add files or folders first." }
        return ArchiveCreator(tools: tools).problem(options)
    }

    /// Password works for ZIP, and for 7z when 7-Zip is installed.
    var passwordAllowed: Bool {
        options.format == .zip || (options.format == .sevenZip && tools.sevenZip != nil)
    }

    func create() {
        guard createProblem == nil, !isBusy else { return }
        var chosen = options
        if !passwordAllowed { chosen.password = nil }
        let options = chosen
        let items = items
        let name = name
        let tools = tools
        start("Compressing \(items.count == 1 ? items[0].lastPathComponent : "\(items.count) items")…") { report in
            let url = try await ArchiveCreator(tools: tools).create(items, name: name, options: options, progress: report)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            return (url, "Created \(url.lastPathComponent)" + (size.map { " (\($0))" } ?? ""), [])
        }
    }

    // MARK: Shared

    /// ". 2 files were damaged and left out", or "".
    nonisolated static func brokenNote(_ failed: [String]) -> String {
        failed.isEmpty ? "" : ". \(failed.count == 1 ? "1 file was" : "\(failed.count) files were") damaged and left out"
    }

    private func start(_ text: String, work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> (URL, String, [String])) {
        progress = 0
        busyText = text
        result = nil
        error = nil
        FileLogger.shared.info("Archives: \(text)")
        task = Task {
            do {
                let job = Task.detached {
                    try await work { value in Task { @MainActor [weak self] in if self?.progress != nil { self?.progress = value } } }
                }
                // A detached task doesn't hear about cancel by itself.
                let (url, message, failed) = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                result = (url, message, failed)
                FileLogger.shared.info("Archives: \(message)")
                if let inside = scanInside {
                    scanInside = nil
                    let scan = ArchiveScan(archive: inside.archive, folder: inside.folder, extracted: url)
                    result = nil
                    if scanInsideHandler?(scan, url) != true {
                        scan.cleanUp()
                        error = "A scan is already running. Try again when it ends."
                    }
                } else if scanAfterExtract {
                    if scanHandler?(url) == true {
                        FileLogger.shared.info("Archives: scanning \(url.lastPathComponent) (couldn't be checked inside before)")
                    } else {
                        result = (url, message + ". A scan is already running: scan this when it ends.", failed)
                    }
                }
            } catch is CancellationError {
                error = "Stopped. Nothing was left behind."
            } catch {
                self.error = error.localizedDescription
                FileLogger.shared.info("Archives failed: \(error.localizedDescription)")
            }
            if let inside = scanInside {
                try? FileManager.default.removeItem(at: inside.folder)
                scanInside = nil
            }
            progress = nil
            task = nil
            scanAfterExtract = false
            // More archives from Finder: go on once this one worked.
            if result != nil { extractNext() }
        }
    }

    func cancel() { task?.cancel() }

    func dismissResult() {
        result = nil
        error = nil
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// Dropped files: an archive opens, anything else is added to Create.
    func handleDrop(_ urls: [URL]) -> Bool {
        guard !isBusy, !urls.isEmpty else { return false }
        if mode == .open, urls.count == 1, ArchiveFormat.looksLikeArchive(urls[0]) {
            open(urls[0])
        } else {
            add(urls)
        }
        return true
    }
}

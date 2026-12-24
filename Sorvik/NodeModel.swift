import AppKit
import Observation
import SorvikCore

/// State for the Node section: global npm, yarn and pnpm packages. Runs one command at a time.
@MainActor
@Observable
final class NodeModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case updates = "Updates"
        case find = "Find"
        case setup = "Setup"

        var id: String { rawValue }
    }

    /// An action waiting for the user's OK.
    struct Pending: Identifiable {
        let id = UUID()
        let action: NodeAction
        var preview: NodePreview?
        var problem: String?
    }

    /// Title of the action running now. The app delegate asks before quitting while this is set.
    private(set) static var runningTitle: String?

    private(set) var report: NodeReport?
    private(set) var problem: String?
    private(set) var isLoading = false
    private(set) var updates: NodeUpdates?
    private(set) var isCheckingUpdates = false
    private(set) var sizes: [String: Int64] = [:]

    var tab = Tab.installed
    var filter = ""
    var selectedUpdates: Set<String> = []

    var searchText = ""
    private(set) var searchResults: [NodeSearchResult]?
    private(set) var searchProblem: String?
    private(set) var isSearching = false

    var pending: Pending?
    var details: NodePackage?
    private(set) var running: NodeAction?
    private(set) var output: [String] = []
    private(set) var result: ToolResult?

    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    var shownPackages: [NodePackage] { (report?.packages ?? []).filter { $0.matches(filter) } }
    var updatable: [NodePackage] { (report?.packages ?? []).filter { newVersion(of: $0) != nil } }
    var pickedUpdates: [NodePackage] { updatable.filter { selectedUpdates.contains($0.id) } }

    /// Right after an update the last check is out of date, so compare again.
    func newVersion(of package: NodePackage) -> String? {
        updates?.versions[package.id].flatMap { Semver.isNewer($0, than: package.version) ? $0 : nil }
    }

    func isBigJump(_ package: NodePackage) -> Bool {
        newVersion(of: package).map { Semver.isBigJump(from: package.version, to: $0) } ?? false
    }

    func size(of package: NodePackage) -> Int64? { package.path.flatMap { sizes[$0] } }

    /// Short name for a tool. Says which Node when there is more than one npm.
    func label(_ tool: NodeTool) -> String {
        let same = (report?.tools ?? []).filter { $0.kind == tool.kind }
        guard same.count > 1, let node = tool.nodeVersion else { return tool.kind.rawValue }
        return "\(tool.kind.rawValue) · Node \(node.prefix { $0 != "." })"
    }

    // MARK: Reading

    /// Homebrew can update Node. Only matters when the list was already read.
    func refreshIfShown() {
        if report != nil { refresh() }
    }

    func refresh() {
        guard !isLoading else {
            // this load may have started before the last change
            reloadAgain = true
            return
        }
        isLoading = true
        Task {
            do {
                let fresh = try await NodePackages().load()
                report = fresh
                problem = nil
                FileLogger.shared.info("Node: \(fresh.installs.count) Node, \(fresh.tools.count) tools, \(fresh.packages.count) packages, \(fresh.notes.count) notes")
                if !reloadAgain {
                    checkUpdates(fresh)
                    measure(fresh)
                }
            } catch {
                problem = error.localizedDescription
                FileLogger.shared.info("Node: couldn't read packages: \(error.localizedDescription)")
            }
            isLoading = false
            if reloadAgain {
                reloadAgain = false
                refresh()
            }
        }
    }

    /// Needs the network, so it fills in after the list.
    private func checkUpdates(_ report: NodeReport) {
        updateTask?.cancel()
        isCheckingUpdates = true
        updateTask = Task {
            let fresh = await NodePackages().updates(for: report)
            guard !Task.isCancelled else { return }
            updates = fresh
            selectedUpdates.formIntersection(fresh.versions.keys)
            isCheckingUpdates = false
            FileLogger.shared.info("Node: \(fresh.versions.count) updates, \(fresh.problems.count) problems")
        }
    }

    private func measure(_ report: NodeReport) {
        sizeTask?.cancel()
        sizeTask = Task {
            if let fresh = try? await NodePackages().sizes(of: report), !Task.isCancelled { sizes = fresh }
        }
    }

    func search() {
        searchTask?.cancel()
        let text = searchText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let tools = report?.tools else {
            searchResults = nil
            searchProblem = nil
            isSearching = false
            return
        }
        isSearching = true
        searchProblem = nil
        searchTask = Task {
            do {
                let found = try await NodePackages().search(text, with: tools)
                guard !Task.isCancelled else { return }
                searchResults = found
            } catch {
                // a newer search took over
                guard !Task.isCancelled else { return }
                searchResults = nil
                searchProblem = error.localizedDescription
            }
            isSearching = false
        }
    }

    // MARK: Changing

    /// Shows what would happen and waits for OK.
    func ask(_ action: NodeAction) {
        guard running == nil else { return }
        previewTask?.cancel()
        let new = Pending(action: action)
        pending = new
        previewTask = Task {
            do {
                let preview = try await NodePackages().preview(action)
                if pending?.id == new.id { pending?.preview = preview }
            } catch {
                if pending?.id == new.id { pending?.problem = error.localizedDescription }
            }
        }
    }

    func dismissPending() {
        previewTask?.cancel()
        pending = nil
    }

    func confirmPending() {
        guard let action = pending?.action else { return }
        dismissPending()
        run(action)
    }

    private func run(_ action: NodeAction) {
        guard running == nil else { return }
        running = action
        Self.runningTitle = action.runningTitle
        output = []
        result = nil
        FileLogger.shared.info("Node: \(((try? action.commands()) ?? []).map(\.text).joined(separator: " && "))")
        runTask = Task {
            do {
                try await NodePackages().perform(action) { line in
                    await MainActor.run { [weak self] in self?.add(line) }
                }
                result = ToolResult(kind: .ok, text: action.doneTitle)
            } catch is CancellationError {
                result = ToolResult(kind: .note, text: "Stopped. If a package is half done, run the same action again.")
            } catch NodeError.needsPassword(let command) {
                result = ToolResult(kind: .note, text: NodeError.needsPassword(command: command).localizedDescription, command: command)
            } catch {
                result = ToolResult(kind: .failed, text: error.localizedDescription)
            }
            if let result { FileLogger.shared.info("Node: \(result.text)") }
            running = nil
            Self.runningTitle = nil
            runTask = nil
            refresh()
        }
    }

    private func add(_ line: String) {
        output.append(line)
        if output.count > 500 { output.removeFirst(output.count - 500) }
    }

    func stop() { runTask?.cancel() }

    func clearResult() {
        result = nil
        output = []
    }

    // MARK: Small helpers

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openHomepage(_ address: String?) {
        guard let url = address.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) else { return }
        NSWorkspace.shared.open(url)
    }

    func openOnNpm(_ name: String) { openHomepage("https://www.npmjs.com/package/\(name)") }
}

extension NodeAction {
    private func names(_ packages: [NodePackage]) -> String {
        packages.count == 1 ? packages[0].name : "\(packages.count) packages"
    }

    var question: String {
        switch self {
        case .install(let name, let tool): "Install \(name) with \(tool.kind.rawValue)?"
        case .uninstall(let p): "Uninstall \(p.name)?"
        case .update(let list): "Update \(names(list))?"
        case .cleanCache(let tool): "Clean the \(tool.kind.rawValue) cache?"
        }
    }

    var confirmTitle: String {
        switch self {
        case .install: "Install"
        case .uninstall: "Uninstall"
        case .update: "Update"
        case .cleanCache: "Clean"
        }
    }

    var runningTitle: String {
        switch self {
        case .install(let name, _): "Installing \(name)"
        case .uninstall(let p): "Uninstalling \(p.name)"
        case .update(let list): "Updating \(names(list))"
        case .cleanCache(let tool): "Cleaning the \(tool.kind.rawValue) cache"
        }
    }

    var doneTitle: String {
        switch self {
        case .install(let name, _): "Installed \(name)."
        case .uninstall(let p): "Uninstalled \(p.name)."
        case .update(let list): "Updated \(names(list))."
        case .cleanCache(let tool): "Cleaned the \(tool.kind.rawValue) cache."
        }
    }

    var removesThings: Bool {
        switch self {
        case .uninstall, .cleanCache: true
        case .install, .update: false
        }
    }

    /// The tools that will download and install something.
    var installingTools: [NodeTool] {
        switch self {
        case .install(_, let tool): [tool]
        case .update(let list): list.reduce(into: []) { if !$0.contains($1.tool) { $0.append($1.tool) } }
        case .uninstall, .cleanCache: []
        }
    }
}

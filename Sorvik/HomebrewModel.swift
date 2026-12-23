import AppKit
import Observation
import SorvikCore

/// State for the Homebrew section: installed packages, updates, search, services and upkeep.
/// Runs one brew command at a time.
@MainActor
@Observable
final class HomebrewModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case updates = "Updates"
        case find = "Find"
        case services = "Services"
        case upkeep = "Upkeep"

        var id: String { rawValue }
    }

    struct Result {
        enum Kind { case ok, note, failed }
        let kind: Kind
        let text: String
        /// Set when the user has to run it in Terminal.
        var command: String?
    }

    /// An action waiting for the user's OK, with brew's own list of what it would do.
    struct Pending: Identifiable {
        let id = UUID()
        let action: BrewAction
        var preview: BrewPreview?
        var problem: String?
    }

    /// Title of the action running now. The app delegate asks before quitting while this is set.
    private(set) static var runningTitle: String?

    private(set) var isInstalled = Homebrew() != nil
    private(set) var report: BrewReport?
    private(set) var problem: String?
    private(set) var isLoading = false
    private(set) var sizes: [String: Int64] = [:]

    var tab = Tab.installed
    var filter = ""
    var showDependencies = false
    var selectedUpdates: Set<String> = []

    var searchText = ""
    private(set) var searchResults: [BrewPackage]?
    private(set) var searchProblem: String?
    private(set) var isSearching = false

    var pending: Pending?
    var details: BrewPackage?
    private(set) var running: BrewAction?
    private(set) var output: [String] = []
    private(set) var result: Result?

    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored var packagesChanged: (() -> Void)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    var shownPackages: [BrewPackage] {
        (report?.packages ?? []).filter { (showDependencies || $0.installedOnRequest) && $0.matches(filter) }
    }

    var dependencyCount: Int { (report?.packages ?? []).filter { !$0.installedOnRequest }.count }

    /// Ticked packages that can still be updated.
    var pickedUpdates: [BrewPackage] { (report?.updatable ?? []).filter { selectedUpdates.contains($0.id) } }

    func installedCopy(of package: BrewPackage) -> BrewPackage? { report?.packages.first { $0.isSamePackage(as: package) } }

    // MARK: Reading

    func refresh() {
        guard !isLoading else {
            // this load may have started before the last change
            reloadAgain = true
            return
        }
        guard let brew = Homebrew() else {
            isInstalled = false
            report = nil
            return
        }
        isInstalled = true
        isLoading = true
        Task {
            do {
                let fresh = try await brew.load()
                report = fresh
                problem = nil
                selectedUpdates.formIntersection(fresh.updatable.map(\.id))
                FileLogger.shared.info("Homebrew: \(fresh.packages.count) packages, \(fresh.outdated.count) updates, \(fresh.services.count) services")
                measure(fresh.packages, with: brew)
            } catch {
                problem = error.localizedDescription
                FileLogger.shared.info("Homebrew: couldn't read packages: \(error.localizedDescription)")
            }
            isLoading = false
            if reloadAgain {
                reloadAgain = false
                refresh()
            }
        }
    }

    /// Sizes take longer than the list, so they fill in afterwards.
    private func measure(_ packages: [BrewPackage], with brew: Homebrew) {
        sizeTask?.cancel()
        sizeTask = Task {
            if let fresh = try? await brew.sizes(of: packages), !Task.isCancelled { sizes = fresh }
        }
    }

    func search() {
        searchTask?.cancel()
        let text = searchText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let brew = Homebrew() else {
            searchResults = nil
            searchProblem = nil
            isSearching = false
            return
        }
        isSearching = true
        searchProblem = nil
        searchTask = Task {
            do {
                let found = try await brew.search(text)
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

    /// Shows what the action would do and waits for OK. Small, easily undone actions run right away.
    func ask(_ action: BrewAction) {
        guard running == nil, let brew = Homebrew() else { return }
        guard action.canPreview else { return run(action) }
        previewTask?.cancel()
        let new = Pending(action: action)
        pending = new
        previewTask = Task {
            do {
                let preview = try await brew.preview(action)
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

    private func run(_ action: BrewAction) {
        guard running == nil, let brew = Homebrew() else { return }
        running = action
        Self.runningTitle = action.runningTitle
        output = []
        result = nil
        FileLogger.shared.info("Homebrew: \(action.terminalCommand)")
        runTask = Task {
            do {
                let clean = try await brew.perform(action) { line in
                    await MainActor.run { [weak self] in self?.add(line) }
                }
                result = clean ? Result(kind: .ok, text: action.doneTitle)
                    : Result(kind: .note, text: "brew doctor has some notes. If everything works, you can ignore them.")
            } catch is CancellationError {
                result = Result(kind: .note, text: "Stopped. If a package is half done, run the same action again.")
            } catch BrewError.needsPassword(let command) {
                result = Result(kind: .note, text: BrewError.needsPassword(command: command).localizedDescription, command: command)
            } catch {
                result = Result(kind: .failed, text: error.localizedDescription)
            }
            if let result { FileLogger.shared.info("Homebrew: \(result.text)") }
            running = nil
            Self.runningTitle = nil
            runTask = nil
            if action != .doctor {
                refresh()
                packagesChanged?()
            }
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

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Copies the command and opens Terminal, so the user pastes and runs it themselves.
    func copyAndOpenTerminal(_ command: String) {
        copy(command)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
    }

    func reveal(_ package: BrewPackage) {
        guard let path = package.paths.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openHomepage(_ package: BrewPackage) {
        guard let url = package.homepage.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) else { return }
        NSWorkspace.shared.open(url)
    }
}

extension BrewAction {
    private func names(_ packages: [BrewPackage]) -> String {
        packages.count == 1 ? packages[0].name : "\(packages.count) packages"
    }

    var question: String {
        switch self {
        case .install(let p): "Install \(p.name)?"
        case .uninstall(let p): "Uninstall \(p.name)?"
        case .upgrade(let list): "Update \(names(list))?"
        case .upgradeAll: "Update everything?"
        case .cleanup: "Clean up Homebrew?"
        case .autoremove: "Remove unused packages?"
        case .pin, .unpin, .service, .update, .doctor: runningTitle
        }
    }

    var confirmTitle: String {
        switch self {
        case .install: "Install"
        case .uninstall: "Uninstall"
        case .upgrade, .upgradeAll: "Update"
        case .cleanup: "Clean Up"
        case .autoremove: "Remove"
        case .pin, .unpin, .service, .update, .doctor: "Continue"
        }
    }

    var runningTitle: String {
        switch self {
        case .install(let p): "Installing \(p.name)"
        case .uninstall(let p): "Uninstalling \(p.name)"
        case .upgrade(let list): "Updating \(names(list))"
        case .upgradeAll: "Updating everything"
        case .pin(let p): "Holding \(p.name)"
        case .unpin(let p): "Allowing updates for \(p.name)"
        case .service(.start, let name): "Starting \(name)"
        case .service(.stop, let name): "Stopping \(name)"
        case .service(.restart, let name): "Restarting \(name)"
        case .update: "Checking for updates"
        case .cleanup: "Cleaning up"
        case .autoremove: "Removing unused packages"
        case .doctor: "Checking Homebrew"
        }
    }

    var doneTitle: String {
        switch self {
        case .install(let p): "Installed \(p.name)."
        case .uninstall(let p) where p.installedVersions.count > 1:
            "Uninstalled the newest version of \(p.name). Uninstall it again to remove an older one."
        case .uninstall(let p): "Uninstalled \(p.name)."
        case .upgrade(let list): "Updated \(names(list))."
        case .upgradeAll: "Everything is updated."
        case .pin(let p): "\(p.name) stays at this version."
        case .unpin(let p): "\(p.name) gets updates again."
        case .service(.start, let name): "Started \(name). It also starts when you log in."
        case .service(.stop, let name): "Stopped \(name). It no longer starts when you log in."
        case .service(.restart, let name): "Restarted \(name)."
        case .update: "The package list is up to date."
        case .cleanup: "Cleaned up."
        case .autoremove: "Removed unused packages."
        case .doctor: "Homebrew found no problems."
        }
    }

    var removesThings: Bool {
        switch self {
        case .uninstall, .cleanup, .autoremove: true
        default: false
        }
    }
}

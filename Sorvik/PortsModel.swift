import AppKit
import Observation
import SorvikCore

/// State for the Ports section: which program holds which port, and stopping one.
@MainActor
@Observable
final class PortsModel {
    struct StopRequest: Identifiable {
        let entry: PortEntry
        let force: Bool
        var id: String { "\(entry.id)|\(force)" }
    }

    struct Message {
        let title: String
        let text: String
    }

    private(set) var list: PortList?
    private(set) var isChecking = false
    /// The program being stopped.
    private(set) var stopping: PortEntry?
    /// Whether the port number in the search box is free; nil while checking, or when the search isn't a port.
    private(set) var availability: PortAvailability?
    var search = ""
    var openOnly = false
    var hideSystem = true
    var hideUDP = true
    var request: StopRequest?
    var message: Message?

    var searchedPort: UInt16? {
        guard let port = UInt16(search.trimmingCharacters(in: .whitespaces)), port > 0 else { return nil }
        return port
    }

    func refresh() {
        Task {
            await run()
            await checkSearchedPort()
        }
    }

    private func run() async {
        guard !isChecking else { return }
        isChecking = true
        let result = await Task.detached { await PortScanner().run() }.value
        list = result
        isChecking = false
        FileLogger.shared.info("Ports check: \(result.entries.count) ports\(result.problem.map { ", problem: \($0)" } ?? "")")
    }

    func holdsPort(_ port: UInt16) -> Bool {
        list?.entries.contains { $0.proto == "TCP" && $0.port == Int(port) } == true
    }

    /// Runs again whenever the search text changes.
    func checkSearchedPort() async {
        availability = nil
        guard let port = searchedPort else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        var result = await Task.detached { PortAvailability.check(port) }.value
        // the list is a snapshot: take a new one if it disagrees
        if list != nil, holdsPort(port) != (result == .inUse), result != .unknown {
            await run()
            result = await Task.detached { PortAvailability.check(port) }.value
        }
        guard !Task.isCancelled, searchedPort == port else { return }
        availability = result
    }

    func shown(_ list: PortList) -> [PortEntry] {
        list.shown(search: search, openOnly: openOnly, hideSystem: hideSystem, hideUDP: hideUDP)
    }

    /// What the confirmation says before anything is stopped.
    func warning(for request: StopRequest) -> String {
        let entry = request.entry
        var parts: [String] = []
        if request.force { parts.append("It is closed at once, without a chance to save. Unsaved work in it is lost.") }
        if let app = entry.partOf { parts.append("It is part of \(app), which may stop working properly.") }
        if let others = list?.otherPorts(of: entry), !others.isEmpty {
            let more = others.count > 6 ? " and \(others.count - 6) more" : ""
            parts.append("This also closes port\(others.count == 1 ? "" : "s") " + others.prefix(6).map(String.init).joined(separator: ", ") + more + ".")
        }
        if entry.isHomebrewService {
            parts.append("Homebrew runs it as a service, so it may start again. To keep it off, stop it in the Homebrew section.")
        } else if let job = entry.job {
            parts.append("macOS keeps it running in the background (\(job)), so it may start again.")
        }
        if let folder = entry.folder { parts.append("Folder: \(folder)") }
        return parts.isEmpty ? "Anything using it loses its connection." : parts.joined(separator: "\n\n")
    }

    func stop(_ request: StopRequest) {
        guard stopping == nil else { return }
        let entry = request.entry
        stopping = entry
        Task {
            let outcome = await Task.detached { await PortStopper().stop(entry, force: request.force) }.value
            stopping = nil
            FileLogger.shared.info("Ports: \(request.force ? "force stop" : "stop") \(entry.name) (\(entry.pid)) on \(entry.proto) \(entry.port): \(outcome)")
            await run()
            await checkSearchedPort()
            switch outcome {
            case .stopped: break
            case .startedAgain(let name, let pid):
                message = Message(title: "Port \(entry.port) is in use again", text: "\(entry.name) stopped, but \(name) (process \(pid)) is using the port now.")
            case .stillRunning where !request.force:
                self.request = StopRequest(entry: entry, force: true)
            case .stillRunning:
                message = Message(title: "\(entry.name) is still running", text: "macOS hasn't closed it yet. Check again in a moment.")
            case .changed:
                message = Message(title: "Nothing was stopped", text: "The program on port \(entry.port) changed since the list was made. The list is up to date now.")
            case .refused(let reason), .failed(let reason):
                message = Message(title: "Couldn't stop \(entry.name)", text: reason)
            }
        }
    }

    func openInBrowser(_ entry: PortEntry) {
        if let url = entry.webURL { NSWorkspace.shared.open(url) }
    }

    func reveal(_ entry: PortEntry) {
        guard let path = entry.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

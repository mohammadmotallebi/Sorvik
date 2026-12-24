import AppKit
import SorvikCore
import SwiftUI

/// Entry point. `--sorvik-elevated-scan` runs the headless root scan worker (launched by an
/// administrator scan behind the password prompt) instead of the app, and `--sorvik-background-scan`
/// runs one headless scheduled or Downloads scan (launched by launchd) and exits.
@main
enum SorvikMain {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if args.count > 1, args[1] == ElevatedScanWorker.flag {
            exit(ElevatedScanWorker.main(arguments: Array(args.dropFirst(2))))
        }
        if args.count > 1, args[1] == BackgroundScanWorker.flag {
            exit(BackgroundScanWorker.main(arguments: Array(args.dropFirst(2)), notifier: UserNotifier()))
        }
        SorvikApp.main()
    }
}

struct SorvikApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var state = AppState()

    var body: some Scene {
        // A single window. Closing it quits the app; no Sorvik process keeps running in the background.
        // (Optional background scans are started by launchd and exit when they finish.)
        Window("Sorvik", id: "main") {
            ContentView()
                .environment(state)
                .frame(minWidth: 980, minHeight: 640)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { state.updates.checkNow(); state.bringToFront() }
                    .disabled(state.updates.isBusy)
            }
            CommandMenu("Scan") {
                Button("Full Check") { state.scanFullCheck() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(state.isScanning)
                Divider()
                Button("Scan Applications") { state.scanApplications() }
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(state.isScanning)
                Button("Scan Startup Items") { state.scanStartupItems() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(state.isScanning)
                Button("Scan Running Processes") { state.scanRunningProcesses() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(state.isScanning)
                Button("Scan Browser Extensions") { state.scanBrowserExtensions() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(state.isScanning)
                Button("Scan Folders") { state.scanCustomFolders() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(state.isScanning || state.customFolders.isEmpty)
                Button("Scan File or Folder…") { state.chooseAndScan() }
                    .keyboardShortcut("o", modifiers: [.command])
                    .disabled(state.isScanning)
                Divider()
                Button("Uninstall an App…") {
                    state.selectedSection = .uninstall
                    state.uninstall.chooseApp()
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                Button("Find Big Folders and Files") {
                    state.selectedSection = .diskUsage
                    if state.diskUsage.report == nil { state.diskUsage.scan() }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(state.diskUsage.isScanning)
                Button("Show Drives") {
                    state.selectedSection = .drives
                    state.drives.refresh()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(state.drives.isChecking)
                Button("Open Archive…") {
                    state.selectedSection = .archives
                    state.archives.chooseArchive()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(state.archives.isBusy)
                Button("Show Homebrew") {
                    state.selectedSection = .homebrew
                    state.homebrew.refresh()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(state.homebrew.isLoading || state.homebrew.running != nil)
                Button("Show Node Packages") {
                    state.selectedSection = .node
                    state.node.refresh()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(state.node.isLoading || state.node.running != nil)
                Button("Check Security Settings") {
                    state.selectedSection = .security
                    state.security.refresh()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(state.security.isChecking)
                Button("Check Privacy Permissions") {
                    state.selectedSection = .privacy
                    state.privacy.refresh()
                }
                .keyboardShortcut("y", modifiers: [.command, .shift])
                .disabled(state.privacy.isChecking)
                Button("Check Network Activity") {
                    state.selectedSection = .network
                    state.network.refresh()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(state.network.isChecking)
                Button("Show Ports") {
                    state.selectedSection = .ports
                    state.ports.refresh()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(state.ports.isChecking || state.ports.stopping != nil)
                Button("Install an App…") {
                    state.selectedSection = .install
                    state.installer.choose(state: state)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(state.installer.isBusy)
                Button("Check Battery Usage") {
                    state.selectedSection = .battery
                    state.battery.refresh()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(state.battery.isChecking)
                Button("Show Monitor") { state.selectedSection = .monitor }
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                Button("Show System Information") {
                    state.selectedSection = .system
                    state.systemInfo.refresh()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(state.systemInfo.isChecking)
                Divider()
                Button("Cancel Scan") { state.cancelScan() }
                    .keyboardShortcut(".", modifiers: [.command])
                    .disabled(!state.isScanning)
                Divider()
                Button("Update Virus Database") { state.updateDatabase() }
                    .disabled(state.isScanning || state.freshclam?.running == true)
            }
        }

        Settings {
            SettingsView()
                .environment(state)
        }

        // Only there when "Show Sorvik in the menu bar" is on.

    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [any NSObjectProtocol] = []

    /// With the menu bar icon on, closing the window keeps Sorvik running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !SettingsStore.load().showInMenuBar
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NotificationCenter.default
        // Main window closed while living in the menu bar: hide the Dock icon too.
        windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object   // delivered on the main queue
            MainActor.assumeIsolated {
                guard Self.isMainWindow(window) else { return }
                if SettingsStore.load().showInMenuBar {
                    NSApp.setActivationPolicy(.accessory)
                    FileLogger.shared.info("Window closed: Sorvik stays in the menu bar")
                }
            }
        })
        // Main window back: show the Dock icon again.
        windowObservers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object   // delivered on the main queue
            MainActor.assumeIsolated {
                guard Self.isMainWindow(window) else { return }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                    FileLogger.shared.info("Window open again: Dock icon back")
                }
            }
        })
    }

    /// SwiftUI names the window after the scene id ("main"), sometimes with a suffix.
    @MainActor private static func isMainWindow(_ object: Any?) -> Bool {
        guard let window = object as? NSWindow else { return false }
        return window.identifier?.rawValue.hasPrefix("main") == true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Must be set before launch finishes, or a click on a notification that started the app is lost.
        NotificationRouter.shared.install()
        // Finder's right-click "Extract with Sorvik" / "Compress with Sorvik".
        NSApp.servicesProvider = FinderServiceProvider()
        NSUpdateDynamicServices()
    }

    /// Open With › Sorvik on an archive, or an archive dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        FinderRequests.shared.send(.open(urls))
    }

    /// Quitting stops brew and npm too, which can leave a package half installed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let tasks = [HomebrewModel.runningTitle, NodeModel.runningTitle].compactMap { $0 }
        guard !tasks.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Sorvik is still working"
        alert.informativeText = "\(tasks.joined(separator: ". ")). If you quit now, it stops and a package may be left half done."
        alert.addButton(withTitle: "Keep Sorvik Open")
        alert.addButton(withTitle: "Quit Anyway")
        // with only the menu bar icon showing, it would open behind other windows
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Child processes (clamscan, yara, freshclam…) are not killed automatically when we exit.
        ProcessRegistry.shared.terminateAll()
        // joined copies of split archives can be huge
        ArchiveJoiner.clearLeftovers()
        FileLogger.shared.info("Sorvik quit")
        FileLogger.shared.flush()
    }
}

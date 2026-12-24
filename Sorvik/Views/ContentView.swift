import SorvikCore
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var dropTargeted = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            // The selection value (tag) must be the OUTERMOST modifier on each row:
            // a modifier applied after it (e.g. .badge) hides it, and clicks then select nothing.
            List(selection: $state.selectedSection) {
                Section("Check") {
                    SidebarRow(title: "Scan", symbol: "shield.lefthalf.filled", color: .blue)
                        .tag(AppSection.scan)
                    SidebarRow(title: "Security", symbol: "lock.shield.fill", color: .indigo)
                        .tag(AppSection.security)
                    SidebarRow(title: "Privacy", symbol: "hand.raised.fill", color: .pink)
                        .tag(AppSection.privacy)
                    SidebarRow(title: "Network", symbol: "network", color: .green)
                        .tag(AppSection.network)
                    SidebarRow(title: "Ports", symbol: "powerplug.fill", color: .blue)
                        .tag(AppSection.ports)
                    SidebarRow(title: "Battery", symbol: "battery.75percent", color: .yellow)
                        .tag(AppSection.battery)
                    SidebarRow(title: "Monitor", symbol: "gauge.with.dots.needle.67percent", color: .red)
                        .tag(AppSection.monitor)
                    SidebarRow(title: "System", symbol: "laptopcomputer", color: .cyan)
                        .tag(AppSection.system)
                }
                Section("Apps & space") {
                    SidebarRow(title: "Install", symbol: "square.and.arrow.down.fill", color: .teal)
                        .tag(AppSection.install)
                    SidebarRow(title: "Uninstall", symbol: "trash.fill", color: .red)
                        .tag(AppSection.uninstall)
                    SidebarRow(title: "Disk Usage", symbol: "chart.pie.fill", color: .orange)
                        .tag(AppSection.diskUsage)
                    SidebarRow(title: "Drives", symbol: "externaldrive.fill", color: .mint)
                        .tag(AppSection.drives)
                    SidebarRow(title: "Archives", symbol: "doc.zipper", color: .brown)
                        .tag(AppSection.archives)
                    SidebarRow(title: "Homebrew", symbol: "mug.fill", color: .orange)
                        .tag(AppSection.homebrew)
                    SidebarRow(title: "Node", symbol: "hexagon.fill", color: .green)
                        .tag(AppSection.node)
                }
                Section("Records") {
                    SidebarRow(title: "History", symbol: "clock.fill", color: .gray)
                        .badge(state.history.count)
                        .tag(AppSection.history)
                    SidebarRow(title: "Quarantine", symbol: "archivebox.fill", color: .purple)
                        .badge(state.quarantined.count)
                        .tag(AppSection.quarantine)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter() }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
            .onChange(of: state.selectedSection) { _, newValue in
                // Clicking empty sidebar space deselects; keep a section selected.
                if newValue == nil { state.selectedSection = .scan }
            }
        } detail: {
            // The drop target lives on the detail area only: on macOS a drop destination that
            // covers the sidebar List can swallow its row clicks.
            Group {
                switch state.selectedSection ?? .scan {
                case .scan: ScanView()
                case .history: HistoryView()
                case .uninstall: UninstallView()
                case .diskUsage: DiskUsageView()
                case .drives: DrivesView()
                case .archives: ArchivesView()
                case .homebrew: HomebrewView()
                case .node: NodeView()
                case .security: SecurityView()
                case .privacy: PrivacyView()
                case .network: NetworkView()
                case .ports: PortsView()
                case .battery: BatteryView()
                case .monitor: MonitorView()
                case .system: SystemInfoView()
                case .install: InstallView()
                case .quarantine: QuarantineView()
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                // In the Uninstall section a dropped app opens in the uninstaller instead of being scanned.
                if state.selectedSection == .uninstall {
                    guard let app = urls.first(where: { $0.pathExtension.lowercased() == "app" }) else { return false }
                    state.uninstall.open(app)
                    return true
                }
                // In Disk Usage a dropped folder is measured.
                if state.selectedSection == .diskUsage {
                    guard !state.diskUsage.isScanning,
                          let folder = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) else { return false }
                    state.diskUsage.scan(folder)
                    return true
                }
                // In Archives a dropped archive opens; other files are added to Create.
                if state.selectedSection == .archives { return state.archives.handleDrop(urls) }
                if state.selectedSection == .install {
                    guard let url = urls.first(where: { InstallerKind.of($0) != nil }) else { return false }
                    state.installer.load(url, state: state)
                    return true
                }
                // These sections have nothing to drop onto.
                if [.security, .privacy, .network, .ports, .battery, .monitor, .system, .drives, .homebrew, .node, .quarantine].contains(state.selectedSection) { return false }
                guard !state.isScanning else { return false }
                state.scan(urls: urls)
                return true
            } isTargeted: { dropTargeted = $0 }
            .safeAreaInset(edge: .top, spacing: 0) { UpdateBanner() }
            .overlay {
                if dropTargeted {
                    DropOverlay(isScanning: state.selectedSection == .diskUsage ? state.diskUsage.isScanning : state.isScanning,
                                uninstallMode: state.selectedSection == .uninstall,
                                measureMode: state.selectedSection == .diskUsage,
                                archiveMode: state.selectedSection == .archives)
                }
            }
        }
        .toolbar {
            // Cancel is always at hand while a scan runs, whatever section is open.
            if state.isScanning {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        state.cancelScan()
                    } label: {
                        Label("Cancel Scan", systemImage: "xmark.circle")
                    }
                    .help("Stop the scan")
                }
            }
        }
        .onAppear {
            // Lets a notification click or the menu bar reopen this window after it was closed.
            state.openMainWindow = { [openWindow] in openWindow(id: "main") }
        }
        .sheet(item: $state.fdaPrompt) { prompt in
            FullDiskAccessSheet(paths: prompt.paths)
        }
        .sheet(item: $state.installHelp) { engine in
            InstallHelpSheet(engine: engine)
        }
        .sheet(isPresented: $state.showFreshclam) {
            FreshclamSheet()
        }
        .sheet(isPresented: Binding(get: { state.updates.showSheet }, set: { state.updates.showSheet = $0 })) {
            UpdateSheet()
        }
        .confirmationDialog(
            "Move to Trash?",
            isPresented: Binding(get: { state.pendingTrash != nil }, set: { if !$0 { state.pendingTrash = nil } }),
            presenting: state.pendingTrash
        ) { pending in
            Button("Move “\(pending.finding.fileName)” to Trash", role: .destructive) {
                state.confirmTrash(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("\(pending.finding.path)\n\nThe item goes to the Trash, where you can restore it. Sorvik never deletes anything permanently.")
        }
        .confirmationDialog(
            "Move to quarantine?",
            isPresented: Binding(get: { state.pendingQuarantine != nil }, set: { if !$0 { state.pendingQuarantine = nil } }),
            presenting: state.pendingQuarantine
        ) { pending in
            Button("Quarantine “\(pending.finding.fileName)”") {
                state.confirmQuarantine(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("\(pending.finding.path)\n\nThe item is moved into Sorvik's quarantine and locked, so it can't run or be opened. You can put it back exactly where it was from the Quarantine section.")
        }
        .confirmationDialog(
            "Delete permanently?",
            isPresented: Binding(get: { state.pendingQuarantineDelete != nil }, set: { if !$0 { state.pendingQuarantineDelete = nil } }),
            presenting: state.pendingQuarantineDelete
        ) { pending in
            Button(pending.items.count == 1 ? "Delete “\(pending.items[0].name)” Permanently" : "Delete \(pending.items.count) Items Permanently", role: .destructive) {
                state.confirmQuarantineDelete(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.items.count == 1
                 ? "\(pending.items[0].originalPath)\n\nThis can't be undone: the item does not go to the Trash."
                 : "Everything in quarantine is deleted. This can't be undone: the items do not go to the Trash.")
        }
        .confirmationDialog(
            "Remove orphaned startup item?",
            isPresented: Binding(get: { state.pendingOrphanRemoval != nil }, set: { if !$0 { state.pendingOrphanRemoval = nil } }),
            presenting: state.pendingOrphanRemoval
        ) { pending in
            Button("Stop and Move to Trash", role: .destructive) {
                state.confirmOrphanRemoval(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("\(pending.item.displayName) starts a program that no longer exists:\n\(pending.item.missingProgram)\n\nSorvik stops it and moves \(pending.item.plist.lastPathComponent) to the Trash, where you can restore it.\(pending.item.requiresAdmin ? " macOS will ask for your administrator password." : "")")
        }
        .alert(
            state.alert?.title ?? "",
            isPresented: Binding(get: { state.alert != nil }, set: { if !$0 { state.alert = nil } }),
            presenting: state.alert
        ) { _ in
            Button("OK") {}
        } message: { alert in
            Text(alert.message)
        }
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            IconTile(symbol: symbol, color: color, size: 20)
        }
    }
}

struct DropOverlay: View {
    let isScanning: Bool
    var uninstallMode = false
    var measureMode = false
    var archiveMode = false

    private var blocked: Bool { isScanning && !uninstallMode && !archiveMode }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(.background.opacity(0.85))
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .foregroundStyle(blocked ? Color.secondary : Color.accentColor)
            VStack(spacing: 12) {
                Image(systemName: blocked ? "hourglass" : (uninstallMode ? "trash.square" : archiveMode ? "doc.zipper" : (measureMode ? "chart.bar.doc.horizontal" : "arrow.down.doc")))
                    .font(.system(size: 48, weight: .light))
                Text(blocked ? (measureMode ? "Already measuring" : "A scan is already running")
                     : (uninstallMode ? "Drop an app to uninstall" : archiveMode ? "Drop to open or compress" : (measureMode ? "Drop a folder to measure" : "Drop to scan")))
                    .font(.title2.weight(.semibold))
            }
            .foregroundStyle(blocked ? Color.secondary : Color.accentColor)
        }
        .padding(24)
        .allowsHitTesting(false)
    }
}

/// Bottom of the sidebar: the version (with a hint when an update is out) and a link to the GitHub page.
private struct SidebarFooter: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 8) {
            if let release = state.updates.release, state.updates.canUpdateHere {
                Button {
                    state.updates.showSheet = true
                } label: {
                    Label("\(release.version.description) available", systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .help("You have \(state.updates.currentVersion). Click to see what's new.")
            } else {
                Button("Version \(state.updates.currentVersion)") { state.updates.checkNow() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Check for updates")
            }
            Spacer(minLength: 0)
            Link(destination: URL(string: "https://github.com/\(UpdateChecker.repo)")!) {
                Image("GitHubMark")
                    .resizable()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.secondary)
            }
            .help("Sorvik on GitHub")
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

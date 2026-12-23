import SorvikCore
import SwiftUI

/// The Homebrew section: installed packages, updates, search, services and upkeep.
struct HomebrewView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.homebrew
        VStack(spacing: 0) {
            header(model)
            Divider()
            if !model.isInstalled {
                SectionEmptyState(symbol: "mug.fill", color: .orange, title: "Homebrew isn't installed",
                                  message: "Homebrew installs command-line tools and apps. Follow the steps on brew.sh, then come back here.",
                                  buttonTitle: "Open brew.sh", action: { NSWorkspace.shared.open(URL(string: "https://brew.sh")!) })
            } else if model.report != nil {
                if model.running != nil || model.result != nil { BrewActivity(model: model) }
                Picker("Show", selection: $model.tab) {
                    ForEach(HomebrewModel.Tab.allCases) { Text(title($0, model)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(12)
                switch model.tab {
                case .installed: InstalledTab(model: model)
                case .updates: UpdatesTab(model: model)
                case .find: FindTab(model: model)
                case .services: ServicesTab(model: model)
                case .upkeep: UpkeepTab(model: model)
                }
            } else if let problem = model.problem {
                SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't read Homebrew",
                                  message: problem, isBusy: model.isLoading, buttonTitle: "Try Again", action: { model.refresh() })
            } else {
                SectionEmptyState(symbol: "mug.fill", color: .orange, title: "Reading packages…",
                                  message: "See what Homebrew installed, update it, and add or remove packages.",
                                  isBusy: model.isLoading, buttonTitle: "Show Packages", action: { model.refresh() })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Homebrew")
        .task {
            if model.report == nil { model.refresh() }
        }
        .sheet(item: $model.pending, onDismiss: { model.dismissPending() }) { BrewConfirmSheet(pending: $0, model: model) }
        .sheet(item: $model.details) { BrewDetailsSheet(package: $0, model: model) }
    }

    private func title(_ tab: HomebrewModel.Tab, _ model: HomebrewModel) -> String {
        let updates = model.report?.updatable.count ?? 0
        return tab == .updates && updates > 0 ? "Updates (\(updates))" : tab.rawValue
    }

    private func header(_ model: HomebrewModel) -> some View {
        var chips: [CountChip] = []
        if let report = model.report {
            let apps = report.packages.filter { $0.kind == .cask }.count
            let updates = report.updatable.count
            let running = report.services.filter { $0.status == .running }.count
            chips.append(CountChip(symbol: "shippingbox.fill", text: "\(report.packages.count) packages", color: .orange))
            chips.append(CountChip(symbol: "macwindow", text: "\(apps) apps", color: .blue, dimmed: apps == 0))
            chips.append(CountChip(symbol: "arrow.up.circle.fill", text: "\(updates) updates", color: .green, dimmed: updates == 0))
            chips.append(CountChip(symbol: "bolt.fill", text: "\(running) running", color: .purple, dimmed: running == 0))
        }
        var subtitle = "Tools and apps you installed with Homebrew."
        if let version = model.report?.version { subtitle += " Version \(version)." }
        return SectionHeader(title: "Homebrew", subtitle: subtitle, symbol: "mug.fill", color: .orange, chips: chips,
                             isBusy: model.isLoading) {
            Button {
                model.ask(.update)
            } label: {
                Label("Check for Updates", systemImage: "arrow.down.circle")
            }
            .help("Get the newest package list from Homebrew. Nothing is installed.")
            .disabled(!model.isInstalled || model.running != nil)
            Button {
                model.refresh()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .help("Read the list again")
            .disabled(model.isLoading || model.running != nil)
        }
    }
}

// MARK: - Running action

private struct BrewActivity: View {
    let model: HomebrewModel

    private var color: Color {
        switch model.result?.kind {
        case .ok: .green
        case .note: .blue
        case .failed: .orange
        case nil: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let running = model.running {
                    ProgressView().controlSize(.small)
                    Text(running.runningTitle + "…").font(.callout.weight(.semibold))
                } else if let result = model.result {
                    Image(systemName: result.kind == .ok ? "checkmark.circle.fill" : result.kind == .note ? "info.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(color)
                    // no fixedSize here: outside a scroll view it can push the window content off the top
                    Text(result.text).font(.callout.weight(.semibold)).lineLimit(1...4).help(result.text)
                }
                Spacer()
                if model.running != nil {
                    Button("Stop") { model.stop() }.buttonStyle(.glass)
                } else {
                    if let command = model.result?.command {
                        Button("Copy and Open Terminal") { model.copyAndOpenTerminal(command) }
                            .buttonStyle(.glass)
                            .help("Copies “\(command)”. Paste it in Terminal and press Return.")
                    }
                    Button("Done") { model.clearResult() }.buttonStyle(.glass)
                }
            }
            if !model.output.isEmpty {
                CodeBox {
                    ScrollView {
                        Text(model.output.suffix(200).joined(separator: "\n"))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 120)
                    .defaultScrollAnchor(.bottom)
                }
            }
        }
        .padding(14)
        .glassCard(tint: model.result == nil ? nil : color, radius: 16)
        .padding([.horizontal, .top], 12)
    }
}

// MARK: - Tabs

private struct InstalledTab: View {
    @Bindable var model: HomebrewModel

    var body: some View {
        let shown = model.shownPackages
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                TextField("Filter", text: $model.filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Toggle("Show dependencies (\(model.dependencyCount))", isOn: $model.showDependencies)
                    .toggleStyle(.checkbox)
                    .help("Packages that were only added because another one needs them")
                Spacer()
                Text("\(shown.count) shown").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding([.horizontal, .bottom], 12)
            if shown.isEmpty {
                SectionEmptyState(symbol: "shippingbox", color: .orange, title: "Nothing to show",
                                  message: model.filter.isEmpty ? "No packages installed yet. Look for one under Find." : "No installed package matches “\(model.filter)”.")
            } else {
                List(shown) { BrewRow(package: $0, model: model) }.listStyle(.inset)
            }
        }
    }
}

private struct UpdatesTab: View {
    @Bindable var model: HomebrewModel

    var body: some View {
        let updates = model.report?.outdated ?? []
        if updates.isEmpty {
            SectionEmptyState(symbol: "checkmark.circle.fill", color: .green, title: "Nothing to update",
                              message: "Use Check for Updates to get the newest list from Homebrew.")
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("Held packages are skipped. Apps that update themselves aren't listed.")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Update Selected (\(model.pickedUpdates.count))") { model.ask(.upgrade(model.pickedUpdates)) }
                        .buttonStyle(.glass)
                        .disabled(model.pickedUpdates.isEmpty || model.running != nil)
                    Button("Update All") { model.ask(.upgradeAll) }
                        .buttonStyle(.glassProminent)
                        .disabled(model.report?.updatable.isEmpty != false || model.running != nil)
                }
                .font(.callout)
                .padding([.horizontal, .bottom], 12)
                List(updates) { package in
                    HStack(spacing: 10) {
                        Toggle("Select \(package.name)", isOn: Binding(
                            get: { model.selectedUpdates.contains(package.id) },
                            set: { on in
                                if on { model.selectedUpdates.insert(package.id) } else { model.selectedUpdates.remove(package.id) }
                            }))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .disabled(package.isPinned)
                        BrewRow(package: package, model: model)
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

private struct FindTab: View {
    @Bindable var model: HomebrewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Package or app name", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.search() }
                Button("Search") { model.search() }
                    .buttonStyle(.glass)
                    .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding([.horizontal, .bottom], 12)
            if model.isSearching {
                SectionEmptyState(symbol: "magnifyingglass", color: .orange, title: "Searching…", message: "Looking through Homebrew's packages.", isBusy: true)
            } else if let problem = model.searchProblem {
                SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Search didn't work", message: problem,
                                  buttonTitle: "Try Again", action: { model.search() })
            } else if let results = model.searchResults {
                if results.isEmpty {
                    SectionEmptyState(symbol: "magnifyingglass", color: .orange, title: "Nothing found", message: "Try a shorter name.")
                } else {
                    List(results) { BrewRow(package: model.installedCopy(of: $0) ?? $0, model: model) }.listStyle(.inset)
                }
            } else {
                SectionEmptyState(symbol: "magnifyingglass", color: .orange, title: "Find a package",
                                  message: "Search by name. You see what gets installed before anything happens.")
            }
        }
    }
}

private struct ServicesTab: View {
    let model: HomebrewModel

    var body: some View {
        let services = model.report?.services ?? []
        if let problem = model.report?.servicesProblem {
            SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't read services", message: problem,
                              buttonTitle: "Try Again", action: { model.refresh() })
        } else if services.isEmpty {
            SectionEmptyState(symbol: "bolt.slash", color: .orange, title: "No services",
                              message: "Packages that run in the background, like databases, show up here.")
        } else {
            VStack(spacing: 0) {
                List(services) { ServiceRow(service: $0, model: model) }.listStyle(.inset)
                Divider()
                SectionFootnote(text: "Start also makes a service open when you log in. Stop turns that off.")
            }
        }
    }
}

private struct ServiceRow: View {
    let service: BrewService
    let model: HomebrewModel

    private var color: Color {
        switch service.status {
        case .running: .green
        case .stopped: .secondary
        case .failed: .orange
        }
    }

    private var statusText: String {
        var text = switch service.status {
        case .running: "Running"
        case .stopped: "Not running"
        case .failed: "Stopped with an error" + (service.exitCode.map { " (code \($0))" } ?? "")
        }
        if service.startsAutomatically { text += service.runsAsRoot ? " · starts with your Mac" : " · starts at login" }
        return text
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(service.name).font(.body.weight(.medium))
                    if service.runsAsRoot { BrewBadge(text: "runs as root", color: .orange) }
                }
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if service.runsAsRoot {
                Menu("In Terminal") {
                    ForEach([BrewServiceCommand.start, .stop, .restart], id: \.self) { command in
                        Button(command.rawValue.capitalized) { model.copyAndOpenTerminal("sudo brew services \(command.rawValue) \(service.name)") }
                    }
                }
                .fixedSize()
                .help("This one needs your password. Sorvik copies the command and opens Terminal.")
            } else {
                Group {
                    if service.status == .running {
                        Button("Restart") { model.ask(.service(.restart, service.name)) }
                        Button("Stop") { model.ask(.service(.stop, service.name)) }
                    } else {
                        Button("Start") { model.ask(.service(.start, service.name)) }
                        if service.startsAutomatically {
                            Button("Turn Off") { model.ask(.service(.stop, service.name)) }
                                .help("Don't start it at login")
                        }
                    }
                }
                .buttonStyle(.glass)
                .disabled(model.running != nil)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct UpkeepTab: View {
    let model: HomebrewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                card("sparkles", .teal, "Clean up", "Deletes old versions and old downloads. You see the list first.", "Clean Up…", .cleanup)
                card("shippingbox.and.arrow.backward", .orange, "Remove unused packages",
                     "Packages that came along with something you no longer have.", "Look for Them…", .autoremove)
                card("stethoscope", .blue, "Check Homebrew", "Runs brew doctor, which looks for problems. It changes nothing.", "Check", .doctor)
            }
            .padding(20)
        }
    }

    private func card(_ symbol: String, _ color: Color, _ title: String, _ text: String, _ button: String, _ action: BrewAction) -> some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button(button) { model.ask(action) }
                .buttonStyle(.glass)
                .disabled(model.running != nil)
        }
        .padding(16)
        .glassCard(radius: 16)
    }
}

// MARK: - Rows

private struct BrewBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

private struct BrewRow: View {
    let package: BrewPackage
    let model: HomebrewModel

    private var version: String {
        guard let installed = package.installedVersion else { return package.latestVersion ?? "" }
        if package.isOutdated, let latest = package.latestVersion { return "\(installed) → \(latest)" }
        return installed
    }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: package.kind == .cask ? "macwindow" : "terminal.fill", color: package.kind == .cask ? .blue : .gray, size: 26)
                .help(package.kind.title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(package.displayName ?? package.name).font(.body.weight(.medium))
                    if package.isPinned { BrewBadge(text: "held", color: .purple) }
                    if package.isDeprecated { BrewBadge(text: "no longer supported", color: .orange) }
                    if package.isIgnored { BrewBadge(text: "tap not trusted", color: .orange) }
                }
                Text(package.isIgnored ? "Homebrew ignores this one until you trust where it came from." : package.summary ?? package.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(version).font(.callout.monospacedDigit()).foregroundStyle(package.isOutdated ? .green : .secondary).lineLimit(1)
                if let size = model.sizes[package.id] {
                    Text(size.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !package.isInstalled {
                Button("Install…") { model.ask(.install(package)) }
                    .buttonStyle(.glass)
                    .disabled(model.running != nil)
            }
            Menu {
                BrewMenu(package: package, model: model)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(package.name)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu { BrewMenu(package: package, model: model) }
    }
}

private struct BrewMenu: View {
    let package: BrewPackage
    let model: HomebrewModel

    var body: some View {
        Button("Details") { model.details = package }
        if package.homepage != nil { Button("Open Website") { model.openHomepage(package) } }
        if !package.paths.isEmpty { Button("Reveal in Finder") { model.reveal(package) } }
        Button("Copy Name") { model.copy(package.fullName) }
        // brew refuses to touch packages from taps it doesn't trust
        if package.isInstalled, !package.isIgnored {
            Divider()
            Group {
                if package.isOutdated, !package.isPinned { Button("Update…") { model.ask(.upgrade([package])) } }
                if package.isPinned {
                    Button("Allow Updates") { model.ask(.unpin(package)) }
                } else {
                    Button("Hold This Version") { model.ask(.pin(package)) }
                }
                Button("Uninstall…", role: .destructive) { model.ask(.uninstall(package)) }
            }
            .disabled(model.running != nil)
        }
    }
}

// MARK: - Sheets

private struct BrewConfirmSheet: View {
    let pending: HomebrewModel.Pending
    let model: HomebrewModel

    /// The sheet's item is a copy; the model has the one that gets the preview.
    private var current: HomebrewModel.Pending { model.pending ?? pending }
    private var problem: String? { current.problem ?? current.preview?.problem }
    private var isLoading: Bool { current.preview == nil && current.problem == nil }

    private var nothingToDo: Bool {
        guard current.preview?.isEmpty == true else { return false }
        return current.action == .cleanup || current.action == .autoremove
    }

    private var subtitle: String {
        if isLoading { return "Asking Homebrew what this would do…" }
        if problem != nil { return "Homebrew can't do this." }
        if nothingToDo { return "There is nothing to remove." }
        if case .uninstall(let p) = current.action, p.kind == .cask { return "The app is removed. Its settings stay on your Mac." }
        if case .uninstall(let p) = current.action, p.installedVersions.count > 1 {
            return "You have \(p.installedVersions.count) versions. Only the one listed here is removed."
        }
        return "This is what Homebrew says it would do."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(symbol: current.action.removesThings ? "trash.fill" : "mug.fill",
                        color: current.action.removesThings ? .red : .orange,
                        title: current.action.question, subtitle: subtitle, isBusy: isLoading)
            if let text = problem ?? current.preview?.text, !text.isEmpty {
                CodeBox {
                    ScrollView {
                        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 220)
                }
            }
            HStack {
                Spacer()
                Button(problem != nil || nothingToDo ? "Close" : "Cancel") { model.dismissPending() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                if problem == nil, !nothingToDo {
                    Button(current.action.confirmTitle) { model.confirmPending() }
                        .buttonStyle(.glassProminent)
                        .tint(current.action.removesThings ? .red : nil)
                        .disabled(isLoading)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}

private struct BrewDetailsSheet: View {
    let package: BrewPackage
    let model: HomebrewModel
    @Environment(\.dismiss) private var dismiss

    private var facts: [(String, String)] {
        var rows: [(String, String)] = [("Kind", package.kind.title), ("Name", package.fullName)]
        if package.isInstalled { rows.append(("Installed", package.installedVersions.joined(separator: ", "))) }
        if let latest = package.latestVersion { rows.append(("Newest", latest)) }
        if let size = model.sizes[package.id] { rows.append(("Size", size.formatted(.byteCount(style: .file)))) }
        if let date = package.installedAt { rows.append(("Since", date.formatted(date: .abbreviated, time: .omitted))) }
        if let tap = package.tap { rows.append(("From", tap)) }
        if let license = package.license { rows.append(("License", license)) }
        if package.updatesItself { rows.append(("Updates", "The app updates itself")) }
        if !package.dependencies.isEmpty { rows.append(("Needs", package.dependencies.joined(separator: ", "))) }
        if !package.neededBy.isEmpty { rows.append(("Needed by", package.neededBy.joined(separator: ", "))) }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(symbol: package.kind == .cask ? "macwindow" : "terminal.fill", color: package.kind == .cask ? .blue : .gray,
                        title: package.displayName ?? package.name, subtitle: package.summary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
                        ForEach(facts, id: \.0) { fact in
                            GridRow {
                                Text(fact.0).foregroundStyle(.secondary)
                                Text(fact.1).textSelection(.enabled)
                            }
                        }
                    }
                    if let caveats = package.caveats, !caveats.isEmpty {
                        Text("Notes from Homebrew").font(.headline)
                        CodeBox { Text(caveats).textSelection(.enabled) }
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 280)
            HStack {
                if package.homepage != nil { Button("Open Website") { model.openHomepage(package) }.buttonStyle(.glass) }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}

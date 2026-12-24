import SorvikCore
import SwiftUI

/// The Node section: global npm, yarn and pnpm packages, updates, search, and the setup of Node itself.
struct NodeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.node
        VStack(spacing: 0) {
            header(model)
            Divider()
            if let report = model.report {
                if report.tools.isEmpty, report.installs.isEmpty {
                    SectionEmptyState(symbol: "hexagon.fill", color: .green, title: "Node isn't installed",
                                      message: "Sorvik looked in the usual places and didn't find Node, npm, yarn or pnpm. You can get Node from nodejs.org or Homebrew.",
                                      isBusy: model.isLoading, buttonTitle: "Look Again", action: { model.refresh() })
                } else {
                    ToolActivityCard(runningTitle: model.running?.runningTitle, result: model.result, output: model.output,
                                     stop: { model.stop() }, done: { model.clearResult() }, openTerminal: { TerminalHelp.copyAndOpen($0) })
                    Picker("Show", selection: $model.tab) {
                        ForEach(NodeModel.Tab.allCases) { Text(title($0, model)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(12)
                    switch model.tab {
                    case .installed: InstalledTab(model: model)
                    case .updates: UpdatesTab(model: model)
                    case .find: FindTab(model: model)
                    case .setup: SetupTab(model: model, report: report)
                    }
                }
            } else if let problem = model.problem {
                SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't read Node packages",
                                  message: problem, isBusy: model.isLoading, buttonTitle: "Try Again", action: { model.refresh() })
            } else {
                SectionEmptyState(symbol: "hexagon.fill", color: .green, title: "Reading packages…",
                                  message: "See the tools you installed with npm, yarn and pnpm.",
                                  isBusy: model.isLoading, buttonTitle: "Show Packages", action: { model.refresh() })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Node")
        .task {
            if model.report == nil { model.refresh() }
        }
        .sheet(item: $model.pending, onDismiss: { model.dismissPending() }) { NodeConfirmSheet(pending: $0, model: model) }
        .sheet(item: $model.details) { NodeDetailsSheet(package: $0, model: model) }
    }

    private func title(_ tab: NodeModel.Tab, _ model: NodeModel) -> String {
        tab == .updates && !model.updatable.isEmpty ? "Updates (\(model.updatable.count))" : tab.rawValue
    }

    private func header(_ model: NodeModel) -> some View {
        var chips: [CountChip] = []
        if let report = model.report {
            let updates = model.updatable.count
            chips.append(CountChip(symbol: "shippingbox.fill", text: "\(report.packages.count) packages", color: .green, dimmed: report.packages.isEmpty))
            chips.append(CountChip(symbol: "arrow.up.circle.fill", text: "\(updates) updates", color: .blue, dimmed: updates == 0))
            chips.append(CountChip(symbol: "hexagon.fill", text: report.installs.count == 1 ? "1 Node" : "\(report.installs.count) Nodes",
                                   color: .orange, dimmed: report.installs.count < 2))
        }
        return SectionHeader(title: "Node", subtitle: "Global npm, yarn and pnpm packages. Your projects aren't touched.",
                             symbol: "hexagon.fill", color: .green, chips: chips, isBusy: model.isLoading || model.isCheckingUpdates) {
            Button {
                model.refresh()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .help("Read the list again and check for updates")
            .disabled(model.isLoading || model.running != nil)
        }
    }
}

// MARK: - Tabs

private struct InstalledTab: View {
    @Bindable var model: NodeModel

    var body: some View {
        let shown = model.shownPackages
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                TextField("Filter", text: $model.filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                Text("\(shown.count) shown").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding([.horizontal, .bottom], 12)
            if shown.isEmpty {
                SectionEmptyState(symbol: "shippingbox", color: .green, title: "Nothing to show",
                                  message: model.filter.isEmpty ? "No global packages yet. Look for one under Find." : "No installed package matches “\(model.filter)”.")
            } else {
                List(shown) { NodeRow(package: $0, model: model) }.listStyle(.inset)
            }
        }
    }
}

private struct UpdatesTab: View {
    @Bindable var model: NodeModel

    var body: some View {
        let updates = model.updatable
        let problems = model.updates?.problems ?? []
        VStack(spacing: 0) {
            if updates.isEmpty {
                if model.isCheckingUpdates {
                    SectionEmptyState(symbol: "arrow.up.circle", color: .green, title: "Checking for updates…",
                                      message: "Asking the npm registry for newer versions.", isBusy: true)
                } else if !problems.isEmpty {
                    SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't check for updates",
                                      message: problems.joined(separator: "\n"), buttonTitle: "Try Again", action: { model.refresh() })
                } else {
                    SectionEmptyState(symbol: "checkmark.circle.fill", color: .green, title: "Nothing to update",
                                      message: "Every global package is at its newest version.")
                }
            } else {
                HStack(spacing: 10) {
                    Text("npm itself is updated together with Node.").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Update Selected (\(model.pickedUpdates.count))") { model.ask(.update(model.pickedUpdates)) }
                        .buttonStyle(.glass)
                        .disabled(model.pickedUpdates.isEmpty || model.running != nil)
                    Button("Update All") { model.ask(.update(updates)) }
                        .buttonStyle(.glassProminent)
                        .disabled(model.running != nil)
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
                        NodeRow(package: package, model: model)
                    }
                }
                .listStyle(.inset)
                if !problems.isEmpty {
                    Divider()
                    SectionFootnote(text: "Not everything could be checked. " + problems.joined(separator: " "))
                }
            }
        }
    }
}

private struct FindTab: View {
    @Bindable var model: NodeModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Package name", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.search() }
                Button("Search") { model.search() }
                    .buttonStyle(.glass)
                    .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding([.horizontal, .bottom], 12)
            if model.isSearching {
                SectionEmptyState(symbol: "magnifyingglass", color: .green, title: "Searching…", message: "Asking the npm registry.", isBusy: true)
            } else if let problem = model.searchProblem {
                SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Search didn't work", message: problem,
                                  buttonTitle: "Try Again", action: { model.search() })
            } else if let results = model.searchResults {
                if results.isEmpty {
                    SectionEmptyState(symbol: "magnifyingglass", color: .green, title: "Nothing found", message: "Try a shorter name.")
                } else {
                    List(results) { SearchRow(found: $0, model: model) }.listStyle(.inset)
                    Divider()
                    SectionFootnote(text: "Anyone can publish on npm. Check the exact name before you install.")
                }
            } else {
                SectionEmptyState(symbol: "magnifyingglass", color: .green, title: "Find a package",
                                  message: "Search the npm registry. You see what will run before anything happens.")
            }
        }
    }
}

private struct SearchRow: View {
    let found: NodeSearchResult
    let model: NodeModel

    private var origin: String {
        [found.publisher.map { "by \($0)" }, found.date.map { "updated \($0.formatted(date: .abbreviated, time: .omitted))" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let tools = model.report?.tools ?? []
        let installed = (model.report?.packages ?? []).contains { $0.name == found.name }
        HStack(spacing: 10) {
            IconTile(symbol: "shippingbox.fill", color: .green, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(found.name).font(.body.weight(.medium))
                    if installed { TextBadge(text: "installed", color: .green) }
                }
                if let summary = found.summary { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if !origin.isEmpty { Text(origin).font(.caption).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 12)
            Text(found.version).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            Menu("Install…") {
                ForEach(tools) { tool in
                    Button("With \(model.label(tool))") { model.ask(.install(found.name, tool)) }
                }
            }
            .fixedSize()
            .disabled(model.running != nil || tools.isEmpty)
            Menu {
                menu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(found.name)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Open on npmjs.com") { model.openOnNpm(found.name) }
        if found.homepage != nil { Button("Open Website") { model.openHomepage(found.homepage) } }
        Button("Copy Name") { TerminalHelp.copy(found.name) }
    }
}

private struct SetupTab: View {
    let model: NodeModel
    let report: NodeReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Node")
                ForEach(report.installs) { install in
                    card("hexagon.fill", .green, "Node \(install.version)", install.path) {
                        Button("Reveal") { model.reveal(install.path) }.buttonStyle(.glass)
                    }
                }
                if report.installs.count > 1 {
                    Text("You have more than one Node. Terminal uses the one that comes first in its PATH; type “which node” to see it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                SectionTitle("Tools")
                ForEach(report.tools) { tool in
                    card("terminal.fill", .gray, "\(model.label(tool)), version \(tool.version)", tool.root.path) {
                        if !tool.canWrite { TextBadge(text: "needs password", color: .orange) }
                    }
                }
                ForEach(report.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                if !report.caches.isEmpty { SectionTitle("Caches") }
                ForEach(report.caches) { cache in
                    card("internaldrive.fill", .teal, title(cache), text(cache)) {
                        Button("Clean…") { model.ask(.cleanCache(cache.tool)) }
                            .buttonStyle(.glass)
                            .disabled(model.running != nil)
                    }
                }
            }
            .padding(20)
        }
    }

    private func title(_ cache: NodeCache) -> String {
        let name = cache.tool.kind == .pnpm ? "pnpm store" : "\(cache.tool.kind.rawValue) cache"
        return name + (model.sizes[cache.path].map { ", \($0.formatted(.byteCount(style: .file)))" } ?? "")
    }

    private func text(_ cache: NodeCache) -> String {
        cache.tool.kind == .pnpm ? "Cleaning removes only what no project uses, so it may free less than this."
            : "Downloads kept to make installs faster. They come back when needed."
    }

    private func card(_ symbol: String, _ color: Color, _ title: String, _ text: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer()
            trailing()
        }
        .padding(14)
        .glassCard(radius: 16)
    }
}

// MARK: - Rows

private struct NodeRow: View {
    let package: NodePackage
    let model: NodeModel

    var body: some View {
        let new = model.newVersion(of: package)
        let copies = model.report?.otherCopies(of: package) ?? []
        HStack(spacing: 10) {
            IconTile(symbol: "terminal.fill", color: package.isPartOfNode ? .gray : .green, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(package.name).font(.body.weight(.medium))
                    TextBadge(text: model.label(package.tool), color: .blue)
                    if package.isPartOfNode { TextBadge(text: "part of Node", color: .gray) }
                    if package.isLinked { TextBadge(text: "linked folder", color: .purple) }
                    if !copies.isEmpty {
                        TextBadge(text: "installed \(copies.count + 1) times", color: .orange)
                            .help("Also with " + copies.map { "\(model.label($0.tool)) (\($0.version))" }.joined(separator: ", "))
                    }
                    if model.isBigJump(package) {
                        TextBadge(text: "big update", color: .orange).help("A new main version. Some things may work differently.")
                    }
                }
                Text(package.summary ?? package.path ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(new.map { "\(package.version) → \($0)" } ?? package.version)
                    .font(.callout.monospacedDigit()).foregroundStyle(new == nil ? Color.secondary : .green).lineLimit(1)
                if let size = model.size(of: package) {
                    Text(size.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
                }
            }
            Menu {
                NodeMenu(package: package, model: model)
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
        .contextMenu { NodeMenu(package: package, model: model) }
    }
}

private struct NodeMenu: View {
    let package: NodePackage
    let model: NodeModel

    var body: some View {
        Button("Details") { model.details = package }
        if !package.isLinked, !package.isCustom { Button("Open on npmjs.com") { model.openOnNpm(package.name) } }
        if let path = package.path { Button("Reveal in Finder") { model.reveal(path) } }
        Button("Copy Name") { TerminalHelp.copy(package.name) }
        if !package.isPartOfNode {
            Divider()
            Group {
                if model.newVersion(of: package) != nil { Button("Update…") { model.ask(.update([package])) } }
                Button("Uninstall…", role: .destructive) { model.ask(.uninstall(package)) }
            }
            .disabled(model.running != nil)
        }
    }
}

// MARK: - Sheets

private struct NodeConfirmSheet: View {
    let pending: NodeModel.Pending
    let model: NodeModel

    /// The sheet's item is a copy; the model has the one that gets the preview.
    private var current: NodeModel.Pending { model.pending ?? pending }
    private var problem: String? { current.problem ?? current.preview?.problem }
    private var isLoading: Bool { current.preview == nil && current.problem == nil }
    private var terminalCommand: String? { problem == nil ? current.preview?.terminalCommand : nil }

    private var subtitle: String {
        if isLoading { return "Looking at what this would do…" }
        if problem != nil { return "This can't be done." }
        if terminalCommand != nil { return "This folder needs your password, so it has to run in Terminal." }
        if case .cleanCache = current.action { return "Your packages stay. Later installs may download things again." }
        return "This is what will run."
    }

    private var notes: [String] {
        guard let preview = current.preview, problem == nil else { return [] }
        var notes = preview.notes
        if case .update(let list) = current.action {
            let big = list.filter(model.isBigJump).map(\.name)
            if !big.isEmpty { notes.append("Big update: \(big.joined(separator: ", ")). Some things may work differently.") }
        }
        if case .uninstall(let package) = current.action {
            let copies = model.report?.otherCopies(of: package) ?? []
            if !copies.isEmpty { notes.append("Only this copy is removed. \(package.name) stays with \(copies.map { model.label($0.tool) }.joined(separator: ", ")).") }
            if package.tool.kind == .pnpm, package.tool.majorVersion >= 11 {
                notes.append("pnpm also removes packages that were installed in the same command as this one.")
            }
            if package.isLinked { notes.append("Only the link is removed. The folder it points to stays.") }
        }
        if case .update = current.action { notes.append("Updates come from the npm registry, also for packages you installed from somewhere else.") }
        let tools = current.action.installingTools
        if tools.contains(where: { !$0.skipsInstallScripts }) {
            notes.append("Packages can run their own scripts while they install. Only install what you trust.")
        }
        for tool in tools where tool.skipsInstallScripts {
            notes.append("\(tool.kind.rawValue) \(tool.version) skips install scripts unless you allowed them. A package that needs one may not work right away.")
        }
        if tools.contains(where: { $0.kind != .npm }) {
            notes.append("Only npm can list the changes in advance.")
        }
        if tools.contains(where: { $0.kind == .pnpm }) {
            notes.append("If Terminal can't find the new command, run “pnpm setup” there once.")
        }
        return notes
    }

    private var text: String {
        if let problem { return problem }
        guard let preview = current.preview else { return "" }
        if let terminalCommand { return terminalCommand }
        return (preview.commands.map { "$ " + $0 } + (preview.changes.isEmpty ? [] : [""] + preview.changes)).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(symbol: current.action.removesThings ? "trash.fill" : "hexagon.fill",
                        color: current.action.removesThings ? .red : .green,
                        title: current.action.question, subtitle: subtitle, isBusy: isLoading)
            if !text.isEmpty {
                CodeBox {
                    ScrollView {
                        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: (current.preview?.changes.count ?? 0) > 3 ? 200 : 80)
                }
            }
            ForEach(notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(problem != nil ? "Close" : "Cancel") { model.dismissPending() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                if let terminalCommand {
                    Button("Copy and Open Terminal") {
                        TerminalHelp.copyAndOpen(terminalCommand)
                        model.dismissPending()
                    }
                    .buttonStyle(.glassProminent)
                } else if problem == nil {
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

private struct NodeDetailsSheet: View {
    let package: NodePackage
    let model: NodeModel
    @Environment(\.dismiss) private var dismiss

    private var facts: [(String, String)] {
        var rows = [("Installed", package.version)]
        if let new = model.newVersion(of: package) { rows.append(("Newest", new)) }
        rows.append(("With", "\(package.tool.kind.rawValue) \(package.tool.version)" + (package.tool.nodeVersion.map { ", Node \($0)" } ?? "")))
        if !package.commands.isEmpty { rows.append(("Commands", package.commands.joined(separator: ", "))) }
        if let size = model.size(of: package) { rows.append(("Size", size.formatted(.byteCount(style: .file)))) }
        if let license = package.license { rows.append(("License", license)) }
        if let path = package.path { rows.append(("Folder", path)) }
        if package.isCustom { rows.append(("Updates", "Not from the npm registry under this name, so Sorvik doesn't update it")) }
        let copies = model.report?.otherCopies(of: package) ?? []
        if !copies.isEmpty { rows.append(("Also with", copies.map { "\(model.label($0.tool)) (\($0.version))" }.joined(separator: ", "))) }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(symbol: "shippingbox.fill", color: .green, title: package.name, subtitle: package.summary)
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
                    ForEach(facts, id: \.0) { fact in
                        GridRow {
                            Text(fact.0).foregroundStyle(.secondary)
                            Text(fact.1).textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            HStack {
                if package.homepage != nil { Button("Open Website") { model.openHomepage(package.homepage) }.buttonStyle(.glass) }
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

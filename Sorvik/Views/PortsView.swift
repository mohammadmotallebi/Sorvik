import SorvikCore
import SwiftUI

/// The Ports section: which program is using which port, with a way to stop it.
struct PortsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.ports
        VStack(spacing: 0) {
            header(model)
            Divider()
            if let list = model.list {
                content(list, model: model)
            } else {
                SectionEmptyState(
                    symbol: "powerplug.fill", color: .blue,
                    title: model.isChecking ? "Looking at ports…" : "Ports",
                    message: "Shows which programs are using a port on this Mac, and lets you stop one to free its port.",
                    isBusy: model.isChecking, buttonTitle: "Check Ports", action: { model.refresh() })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Ports")
        .task {
            if model.list == nil { model.refresh() }
        }
        .task(id: model.search) { await model.checkSearchedPort() }
        .confirmationDialog(
            model.request.map { "\($0.force ? "Force stop" : "Stop") \($0.entry.name)?" } ?? "",
            isPresented: Binding(get: { model.request != nil }, set: { if !$0 { model.request = nil } }),
            presenting: model.request
        ) { request in
            Button(request.force ? "Force Stop" : "Stop", role: .destructive) { model.stop(request) }
            if request.entry.isHomebrewService {
                Button("Open Homebrew") { state.selectedSection = .homebrew }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text((request.force ? "\(request.entry.name) didn't stop when asked.\n\n" : "")
                 + "Port \(String(request.entry.port)), process \(String(request.entry.pid)).\n\n" + model.warning(for: request))
        }
        .alert(
            model.message?.title ?? "",
            isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } }),
            presenting: model.message
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(message.text)
        }
    }

    @ViewBuilder
    private func content(_ list: PortList, model: PortsModel) -> some View {
        if let problem = list.problem {
            SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't check ports", message: problem,
                              buttonTitle: "Try Again", action: { model.refresh() })
        } else {
            let shown = model.shown(list)
            searchBar(model, count: shown.count)
            if shown.isEmpty {
                let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
                SectionEmptyState(symbol: searching ? "magnifyingglass" : "powerplug", color: .blue,
                                  title: searching ? "No match" : "No ports in use",
                                  message: searching ? "None of the programs Sorvik can see match your search." : "Nothing to show with these filters.")
            } else {
                List(shown) { entry in
                    PortRow(entry: entry, model: model)
                }
                .listStyle(.inset)
            }
            Divider()
            SectionFootnote(text: "A snapshot of this moment. Only your own programs are listed, not those of other users or the system administrator. A firewall may still block ports marked as open to other computers.")
        }
    }

    private func searchBar(_ model: PortsModel, count: Int) -> some View {
        @Bindable var model = model
        return HStack(spacing: 14) {
            TextField("Port, program or folder", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .help("Type a port number to see if it is free. Search also finds hidden rows.")
            if let port = model.searchedPort, let availability = model.availability {
                PortAvailabilityLabel(port: port, availability: availability, isListed: model.holdsPort(port))
            }
            Spacer()
            Text("\(count) shown").foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(12)
    }

    private func header(_ model: PortsModel) -> some View {
        @Bindable var model = model
        let list = model.list.flatMap { $0.problem == nil ? $0 : nil }
        var subtitle = model.isChecking ? "Checking…" : model.list == nil ? "Not checked yet" : "Couldn't check"
        var chips: [CountChip] = []
        if let list {
            let tcp = list.entries.filter { $0.proto == "TCP" }
            let open = tcp.filter { $0.openToOthers && !$0.isSystem }.count
            subtitle = "See what is using a port, and stop it. Taken \(list.takenAt.formatted(date: .omitted, time: .standard))."
            chips.append(CountChip(symbol: "powerplug.fill", text: "\(tcp.count) TCP port\(tcp.count == 1 ? "" : "s")", color: .blue))
            if open > 0 { chips.append(CountChip(symbol: "person.2.fill", text: "\(open) open to other computers", color: .orange)) }
        }
        return SectionHeader(title: "Ports", subtitle: subtitle, symbol: "powerplug.fill", color: .blue, chips: chips,
                             isBusy: model.isChecking || model.stopping != nil) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open to others only", isOn: $model.openOnly)
                Toggle("Hide macOS", isOn: $model.hideSystem)
                    .help("Hide ports used by macOS itself")
                Toggle("Hide UDP", isOn: $model.hideUDP)
                    .help("UDP ports are mostly used to find other devices nearby")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            Button {
                model.refresh()
            } label: {
                Label("Check Again", systemImage: "arrow.clockwise")
            }
            .disabled(model.isChecking || model.stopping != nil)
        }
    }
}

private struct PortAvailabilityLabel: View {
    let port: UInt16
    let availability: PortAvailability
    let isListed: Bool

    var body: some View {
        switch availability {
        case .free:
            Label("Port \(String(port)) is free", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .inUse:
            Label(isListed ? "Port \(String(port)) is in use" : "Port \(String(port)) is in use by a program Sorvik can't see", systemImage: "xmark.circle.fill")
                .foregroundStyle(.orange)
                .help(isListed ? "" : "It probably belongs to another user or the system administrator.")
        case .unknown:
            Label("Can't tell if port \(String(port)) is free", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

private struct PortRow: View {
    let entry: PortEntry
    let model: PortsModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(String(entry.port))
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                Text(entry.proto).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 62, alignment: .leading)

            Group {
                if let path = entry.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: iconPath(path))).resizable()
                } else {
                    Image(systemName: "questionmark.app.dashed").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name).font(.body.weight(.medium))
                    if let app = entry.partOf { Text("in \(app)").foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if let service = entry.usualService {
                badge(service, color: .secondary).help("What usually runs on this port")
            }
            badge(entry.openToOthers ? "Open to other computers" : "This Mac only",
                  color: entry.openToOthers && entry.proto == "TCP" && !entry.isSystem ? .orange : .secondary)
            if entry.webURL != nil {
                Button { model.openInBrowser(entry) } label: { Image(systemName: "safari") }
                    .buttonStyle(.borderless)
                    .help("Open \(entry.address) in your browser")
            }
            if model.stopping?.id == entry.id {
                ProgressView().controlSize(.small).frame(width: 50)
            } else {
                Button("Stop…") { model.request = .init(entry: entry, force: false) }
                    .controlSize(.small)
                    .disabled(entry.block != nil || model.stopping != nil)
                    .help(entry.block?.reason ?? "Stop this program and free the port")
                    .frame(width: 50)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            if entry.webURL != nil { Button("Open in Browser") { model.openInBrowser(entry) } }
            Button("Copy Address") { model.copy(entry.address) }
            Button("Copy Process ID") { model.copy(String(entry.pid)) }
            if let path = entry.path {
                Button("Copy Path") { model.copy(path) }
                Button("Show in Finder") { model.reveal(entry) }
            }
        }
    }

    private var details: String {
        var parts: [String] = []
        if let file = entry.fileName, file != entry.name { parts.append(file) }
        parts.append("process \(entry.pid)")
        if entry.processCount > 1 { parts.append("\(entry.processCount) processes share it") }
        if entry.isHomebrewService { parts.append("Homebrew service") }
        if entry.fileReplaced { parts.append("updated since it started") }
        if let folder = entry.folder { parts.append((folder as NSString).abbreviatingWithTildeInPath) }
        return parts.joined(separator: " · ")
    }

    /// The outer app's icon for a helper inside it.
    private func iconPath(_ path: String) -> String {
        PersistenceScanner.enclosingApp(of: path)?.path ?? path
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

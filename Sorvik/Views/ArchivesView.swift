import SorvikCore
import SwiftUI

/// The Archives section: open and extract compressed files, or make new ones.
struct ArchivesView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.archives
        VStack(spacing: 0) {
            Group {
                header(model)
                Divider()
            }
            .layoutPriority(1)
            Picker("", selection: $model.mode) {
                ForEach(ArchivesModel.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .padding(.vertical, 10)
            .disabled(model.isBusy)
            .layoutPriority(1)
            if model.isBusy || model.result != nil || model.error != nil {
                StatusBar().padding(.horizontal, 20).padding(.bottom, 10)
            }
            switch model.mode {
            case .open: OpenPane()
            case .create: CreatePane()
            }
        }
        // Top-aligned: if anything is too tall, the bottom gives way, never the header.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("Archives")
        .onAppear { model.refreshTools() }
    }

    private func header(_ model: ArchivesModel) -> some View {
        var chips = [CountChip(symbol: "checkmark.circle.fill", text: "ZIP, 7z, RAR, tar and more", color: .green)]
        chips.append(CountChip(symbol: model.tools.sevenZip != nil ? "lock.open.fill" : "lock.fill",
                               text: model.tools.sevenZip != nil ? "7-Zip installed" : "No 7-Zip", color: .brown,
                               dimmed: model.tools.sevenZip == nil))
        return SectionHeader(title: "Archives", subtitle: "Look inside, extract and create compressed files. Scan before you open.",
                             symbol: "doc.zipper", color: .brown, chips: chips, isBusy: model.isBusy) {
            Button {
                model.chooseArchive()
            } label: {
                Label("Open Archive…", systemImage: "folder")
            }
            .disabled(model.isBusy)
            Button {
                model.chooseItems()
            } label: {
                Label("Compress…", systemImage: "plus")
            }
            .disabled(model.isBusy)
        }
    }
}

// MARK: - Progress and result

private struct StatusBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let model = state.archives
        HStack(spacing: 12) {
            if let progress = model.progress {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.busyText).font(.callout.weight(.semibold))
                    ProgressView(value: progress)
                }
                Button("Stop") { model.cancel() }.buttonStyle(.glass)
            } else if let result = model.result {
                Image(systemName: result.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(result.failed.isEmpty ? .green : .orange)
                Text(result.text).font(.callout.weight(.semibold)).lineLimit(2)
                    .help(result.failed.isEmpty ? result.text : "Left out:\n" + result.failed.prefix(20).joined(separator: "\n")
                          + (result.failed.count > 20 ? "\n…and \(result.failed.count - 20) more" : ""))
                Spacer()
                Button("Show in Finder") { model.reveal(result.url) }
                Button("Scan It") { state.scan(urls: [result.url]) }
                    .help("Scan what came out for malware")
                Button("Done") { model.dismissResult() }
            } else if let error = model.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.callout).lineLimit(1...3).help(error)
                Spacer()
                Button("Done") { model.dismissResult() }
            }
        }
        .buttonStyle(.glass)
        .padding(12)
        .glassCard(tint: model.error != nil || model.result?.failed.isEmpty == false ? .orange : model.result != nil ? .green : nil, radius: 14)
    }
}

// MARK: - Open & Extract

private struct OpenPane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let model = state.archives
        if let listing = model.listing {
            ListingView(listing: listing)
        } else if let error = model.readError, let parts = model.joinable {
            SectionEmptyState(symbol: "square.stack.3d.up.fill", color: .brown, title: "Split archive",
                              message: error + " Joining needs \(ByteCountFormatter.string(fromByteCount: parts.totalSize, countStyle: .file)) free for a while; the copy is deleted when you close it.",
                              buttonTitle: "Join Parts and Open", action: { model.joinAndOpen() })
            .disabled(model.isBusy)
        } else if let error = model.readError {
            SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Couldn't open it",
                              message: error, buttonTitle: "Choose Another…", action: { model.chooseArchive() })
        } else {
            SectionEmptyState(symbol: "doc.zipper", color: .brown,
                              title: model.isReading ? "Reading…" : "Drop an archive here",
                              message: model.tools.sevenZip != nil
                                  ? "ZIP, 7z, RAR, tar (.gz, .xz, .bz2, .zst), ISO, CAB, WIM, ARJ, .deb, .rpm, Windows installers, disk images, split archives and more. Files with a wrong or missing ending open too. See what's inside before anything is extracted."
                                  : "ZIP, 7z, RAR, tar (.gz, .xz, .bz2, .zst), ISO, cpio, XAR, CAB, LHA, .deb, .rpm, Apple Archive and split archives. Install 7-Zip (brew install sevenzip) to open more kinds, like WIM, ARJ and newer ZIPs. See what's inside before anything is extracted.",
                              isBusy: model.isReading, buttonTitle: "Choose Archive…", action: { model.chooseArchive() })
        }
    }
}

private struct ListingView: View {
    @Environment(AppState.self) private var state
    let listing: ArchiveListing

    var body: some View {
        @Bindable var model = state.archives
        VStack(alignment: .leading, spacing: 12) {
            summary(model)
            let blocked = listing.encrypted && model.tools.sevenZip == nil && [.sevenZip, .rar].contains(listing.format)
            // Can't be extracted here: don't promise a scan after extracting.
            let warnings = blocked
                ? listing.warnings.filter { if case .scannedAfterExtract = $0 { false } else { true } } + [ArchiveWarning.encryptedNeeds7Zip]
                : listing.warnings
            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        Label(warning.text, systemImage: warning.isSerious ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .font(.callout)
                            .foregroundStyle(warning.isSerious ? Color.orange : Color.secondary)
                            // Not fixedSize: outside a ScrollView that makes the window's minimum height huge.
                            .lineLimit(1...3)
                            .help(warning.text)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(tint: warnings.contains(where: \.isSerious) ? .orange : nil, radius: 14)
            }
            controls(model)
            Table(model.visibleEntries, selection: $model.selection) {
                TableColumn("Name") { entry in
                    HStack(spacing: 6) {
                        Image(systemName: icon(entry)).foregroundStyle(entry.isUnsafe ? Color.orange : .secondary).frame(width: 16)
                        Text(entry.path).lineLimit(1).truncationMode(.middle)
                        if let target = entry.linkTarget {
                            Text("→ \(target)").foregroundStyle(entry.linkLeavesFolder ? Color.orange : .secondary).lineLimit(1)
                        }
                    }
                    .help(entry.isUnsafe ? "Would land outside the folder; skipped" : entry.path)
                }
                TableColumn("Size") { entry in
                    Text(entry.kind == .file && listing.sizesKnown ? ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file) : "—")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90, max: 120)
            }
            // The table fills what's left and scrolls; it must not ask for its full height.
            .frame(minHeight: 120, idealHeight: 240, maxHeight: .infinity)
            .layoutPriority(-1)
            .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter names")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func icon(_ entry: ArchiveEntry) -> String {
        switch entry.kind {
        case .folder: "folder"
        case .link: "arrowshape.turn.up.right"
        case .file: entry.isRunnableFile ? "terminal" : "doc"
        }
    }

    private func summary(_ model: ArchivesModel) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: listing.encrypted ? "lock.doc.fill" : "doc.zipper", color: .brown, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(listing.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isTooBigForScan || listing.needsScanAfterExtract {
                // A normal scan would skip it (too big) or can't look inside (password, zstd…).
                Button {
                    model.scanInside(picked: false)
                } label: {
                    Label("Scan Contents", systemImage: "shield.lefthalf.filled")
                }
                .help(model.isTooBigForScan
                      ? "Too big for a normal scan. Makes a temp copy of the files, scans them, then deletes the copy."
                      : "A normal scan can't look inside this one. Makes a temp copy of the files, scans them, then deletes the copy.")
                .disabled(model.isBusy || state.isScanning || (listing.encrypted && model.password.isEmpty))
            } else {
                Button {
                    state.scan(urls: [listing.url])
                } label: {
                    Label("Scan Archive", systemImage: "shield.lefthalf.filled")
                }
                .help("Scan the archive for malware before extracting")
            }
            Button {
                model.reveal(listing.url)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help("Show in Finder")
            Button {
                model.close()
            } label: {
                Image(systemName: "xmark")
            }
            .help("Close")
            .disabled(model.isBusy)
        }
        .buttonStyle(.glass)
        .padding(14)
        .glassCard(radius: 16)
    }

    private var details: String {
        var parts = [listing.kind, ByteCountFormatter.string(fromByteCount: listing.archiveSize, countStyle: .file)]
        let files = listing.files.count
        parts.append("\(files) file\(files == 1 ? "" : "s")")
        if listing.sizesKnown { parts.append("\(ByteCountFormatter.string(fromByteCount: listing.expandedSize, countStyle: .file)) when extracted") }
        if let split = listing.parts { parts.append("\(split.parts.count) parts") }
        if listing.encrypted { parts.append("password") }
        return parts.joined(separator: " · ")
    }

    private func controls(_ model: ArchivesModel) -> some View {
        @Bindable var model = model
        let needsPassword = listing.encrypted
        let blocked = needsPassword && model.tools.sevenZip == nil && [.sevenZip, .rar].contains(listing.format)
        return HStack(spacing: 10) {
            if needsPassword && !blocked {
                SecureField("Password", text: $model.password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            Menu {
                Button("Next to the archive") { model.destination = nil }
                Button("Choose Folder…") { model.chooseDestination() }
            } label: {
                Label(model.destination.map { "To \($0.lastPathComponent)" } ?? "Next to the archive", systemImage: "folder")
            }
            .fixedSize()
            .help(model.destination?.path ?? listing.url.deletingLastPathComponent().path)
            Spacer()
            let missingPassword = needsPassword && model.password.isEmpty
            Button("Scan Selected (\(model.selection.count))") { model.scanInside(picked: true) }
                .disabled(model.isBusy || state.isScanning || blocked || missingPassword || model.selection.isEmpty || listing.format.isSingleFile || listing.format == .appleArchive)
                .help("Scans just these files. Makes a temp copy, scans it, then deletes the copy.")
            Button("Extract Selected (\(model.selection.count))") { model.extract(picked: true) }
                .disabled(model.isBusy || blocked || missingPassword || model.selection.isEmpty || listing.format.isSingleFile || listing.format == .appleArchive)
            Button("Extract All") { model.extract(picked: false) }
                .buttonStyle(.glassProminent)
                .disabled(model.isBusy || blocked || missingPassword)
        }
        .buttonStyle(.glass)
    }
}

// MARK: - Create

private struct CreatePane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.archives
        if model.items.isEmpty {
            SectionEmptyState(symbol: "plus.rectangle.on.folder", color: .brown, title: "Drop files or folders to compress",
                              message: "Make a ZIP, 7z or tar file. ZIP files can have a password.",
                              buttonTitle: "Choose Files…", action: { model.chooseItems() })
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    itemsCard(model)
                    optionsCard(model)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
    }

    private func itemsCard(_ model: ArchivesModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(model.items.count) item\(model.items.count == 1 ? "" : "s")").font(.headline)
                Spacer()
                Button("Add…") { model.chooseItems() }
                Button("Clear") { model.clearItems() }
            }
            .buttonStyle(.glass)
            .disabled(model.isBusy)
            ForEach(model.items, id: \.self) { url in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                    Text(url.lastPathComponent).lineLimit(1)
                    Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button {
                        model.remove(url)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isBusy)
                }
            }
        }
        .padding(14)
        .glassCard(radius: 16)
    }

    private func optionsCard(_ model: ArchivesModel) -> some View {
        @Bindable var model = model
        let available = ArchiveFormat.creatable.filter { $0.requiredTool == nil || model.tools.has(.zstd) }
        return VStack(alignment: .leading, spacing: 12) {
            Form {
                TextField("Name", text: $model.name, prompt: Text(model.defaultName))
                Picker("Format", selection: $model.options.format) {
                    ForEach(available) { Text("\($0.title) (.\($0.fileExtension))").tag($0) }
                }
                Text(model.options.format.hint).font(.caption).foregroundStyle(.secondary)
                Picker("Compression", selection: $model.options.level) {
                    ForEach(CompressionLevel.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.passwordAllowed {
                    SecureField("Password (optional)", text: Binding(get: { model.options.password ?? "" },
                                                                     set: { model.options.password = $0.isEmpty ? nil : $0 }))
                } else {
                    LabeledContent("Password") {
                        Text(model.options.format == .sevenZip ? "Needs 7-Zip (brew install sevenzip)" : "Only ZIP and 7z can have one")
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Keep Mac file details", isOn: $model.options.keepMacDetails)
                    .help("Finder tags and extended attributes. Other systems show them as extra \"._\" files.")
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                if let problem = model.createProblem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else {
                    Text("Saved next to \(model.items[0].lastPathComponent). Never replaces an existing file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Create") { model.create() }
                    .buttonStyle(.glassProminent)
                    .disabled(model.isBusy || model.createProblem != nil)
            }
        }
        .padding(14)
        .glassCard(radius: 16)
    }
}

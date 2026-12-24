import Foundation

// Manages global npm, yarn and pnpm packages by running the user's own tools. Projects are never touched.

public enum NodeToolKind: String, Sendable, CaseIterable {
    case npm, yarn, pnpm
}

/// One tool together with the global folder it manages. Two Nodes can share a folder, or have one each.
public struct NodeTool: Identifiable, Sendable, Hashable {
    public let kind: NodeToolKind
    public let executable: URL
    public let version: String
    /// Version of the Node it runs on, without the "v".
    public let nodeVersion: String?
    /// The global node_modules folder, or yarn's global folder.
    public let root: URL
    public let cache: URL?
    /// False when its packages or commands go into a folder of root, so changes need the password.
    public let canWrite: Bool

    public var id: String { "\(kind.rawValue):\(root.path)" }
    public var folder: URL { executable.deletingLastPathComponent() }
    public var majorVersion: Int { Semver(version)?.numbers.first ?? 0 }

    /// npm 12 and pnpm 10 skip the scripts packages want to run while installing.
    public var skipsInstallScripts: Bool {
        switch kind {
        case .npm: majorVersion >= 12
        case .pnpm: majorVersion >= 10
        case .yarn: false
        }
    }
}

public struct NodeInstall: Identifiable, Sendable, Hashable {
    public let version: String
    public let path: String
    public var id: String { path }
}

public struct NodePackage: Identifiable, Sendable, Hashable {
    public let name: String
    public let version: String
    public let tool: NodeTool
    public var path: String?
    public var summary: String?
    public var homepage: String?
    public var license: String?
    /// Commands it adds to Terminal.
    public var commands: [String] = []
    /// Points to a folder on this Mac (`npm link`).
    public var isLinked = false
    /// Known not to come from the npm registry under its own name, so "latest" could be something else entirely.
    /// npm doesn't note where a global package came from, so one installed from git under its own name isn't noticed.
    public var isCustom = false

    public init(name: String, version: String, tool: NodeTool) {
        self.name = name
        self.version = version
        self.tool = tool
    }

    public var id: String { "\(tool.id):\(name)" }
    /// npm and corepack come with Node, and yarn and pnpm can depend on corepack. Sorvik leaves them alone.
    public var isPartOfNode: Bool { NodeAction.partsOfNode.contains(name) && tool.kind == .npm }
    public var canUpdate: Bool { !isPartOfNode && !isLinked && !isCustom }

    public func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(text) || summary?.localizedCaseInsensitiveContains(text) == true
    }
}

public struct NodeSearchResult: Identifiable, Sendable, Hashable {
    public let name: String
    public let version: String
    public let summary: String?
    public let publisher: String?
    public let date: Date?
    public let homepage: String?
    public var id: String { name }
}

public struct NodeCache: Identifiable, Sendable, Hashable {
    public let tool: NodeTool
    public let path: String
    public var id: String { path }
}

public struct NodeReport: Sendable {
    public var installs: [NodeInstall] = []
    public var tools: [NodeTool] = []
    public var packages: [NodePackage] = []
    /// Tools that didn't answer, or that have no global packages.
    public var notes: [String] = []

    public init() {}

    /// The same package installed by another tool or for another Node.
    public func otherCopies(of package: NodePackage) -> [NodePackage] {
        guard !package.isPartOfNode else { return [] }
        return packages.filter { $0.name == package.name && $0.id != package.id }
    }

    /// Two npms usually share one cache.
    public var caches: [NodeCache] {
        var seen: Set<String> = []
        return tools.compactMap { tool in
            guard let path = tool.cache?.path, FileManager.default.fileExists(atPath: path), seen.insert(path).inserted else { return nil }
            return NodeCache(tool: tool, path: path)
        }
    }
}

/// Newest version per package id, and what couldn't be checked.
public struct NodeUpdates: Sendable, Equatable {
    public var versions: [String: String] = [:]
    public var problems: [String] = []

    public init() {}
}

public enum NodeError: Error, LocalizedError, Equatable {
    case badName(String)
    case nothingSelected
    case partOfNode(String)
    case cantUpdate(String)
    case noNpm
    case needsPassword(command: String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .badName(let name): "“\(name)” isn't a valid package name."
        case .nothingSelected: "No package was selected."
        case .partOfNode(let name): "\(name) is part of Node. Update Node to update it."
        case .cantUpdate(let name): "\(name) didn't come from the npm registry, so Sorvik can't update it."
        case .noNpm: "Searching needs npm, and Sorvik didn't find it."
        case .needsPassword: "This folder needs your password, so it has to run in Terminal."
        case .failed(let why): why
        }
    }
}

public struct NodeCommand: Sendable, Equatable {
    public let tool: NodeTool
    public let arguments: [String]

    public var text: String { ([tool.kind.rawValue] + arguments).joined(separator: " ") }

    /// Plain `npm` in Terminal can be the one of another Node, so put the right folder first.
    public var terminalText: String {
        "\(tool.canWrite ? "" : "sudo ")env PATH=\"\(tool.folder.path):$PATH\" \(text)"
    }
}

public enum NodeAction: Sendable, Equatable {
    case install(String, NodeTool)
    case uninstall(NodePackage)
    case update([NodePackage])
    case cleanCache(NodeTool)

    static let partsOfNode: Set<String> = ["npm", "corepack"]

    /// One command per tool. Never `--force`, except for npm's cache where it is required.
    public func commands() throws -> [NodeCommand] {
        switch self {
        case .install(let name, let tool):
            return [Self.add([try Self.changeable(name, tool)], tool)]
        case .uninstall(let package):
            let name = try Self.changeable(package.name, package.tool)
            let arguments = switch package.tool.kind {
            case .npm: ["uninstall", "-g", name]
            case .yarn: ["global", "remove", name]
            case .pnpm: ["remove", "-g", name]
            }
            return [NodeCommand(tool: package.tool, arguments: arguments)]
        case .update(let packages):
            guard !packages.isEmpty else { throw NodeError.nothingSelected }
            var tools: [NodeTool] = []
            for package in packages where !tools.contains(package.tool) { tools.append(package.tool) }
            return try tools.map { tool in
                Self.add(try packages.filter { $0.tool == tool }.map { package in
                    let name = try Self.changeable(package.name, tool)
                    guard package.canUpdate else { throw NodeError.cantUpdate(name) }
                    return name
                }, tool)
            }
        case .cleanCache(let tool):
            let arguments = switch tool.kind {
            case .npm: ["cache", "clean", "--force"]
            case .yarn: ["cache", "clean"]
            case .pnpm: ["store", "prune"]
            }
            return [NodeCommand(tool: tool, arguments: arguments)]
        }
    }

    private static func add(_ names: [String], _ tool: NodeTool) -> NodeCommand {
        let arguments = switch tool.kind {
        case .npm: ["install", "-g"]
        case .yarn: ["global", "add"]
        case .pnpm: ["add", "-g"]
        }
        return NodeCommand(tool: tool, arguments: arguments + names.map { $0 + "@latest" })
    }

    private static func changeable(_ name: String, _ tool: NodeTool) throws -> String {
        guard isValid(name) else { throw NodeError.badName(name) }
        guard tool.kind != .npm || !partsOfNode.contains(name) else { throw NodeError.partOfNode(name) }
        return name
    }

    /// Only registry names. npm would take "user/repo", an address or a path too, and install from there.
    static func isValid(_ name: String) -> Bool {
        name.wholeMatch(of: /(@[A-Za-z0-9~_][A-Za-z0-9._~\-]*\/)?[A-Za-z0-9~_][A-Za-z0-9._~\-]*/) != nil
    }
}

public struct NodePreview: Sendable, Equatable {
    /// The commands that will run.
    public var commands: [String] = []
    /// What npm says it would change. yarn and pnpm can't tell in advance.
    public var changes: [String] = []
    public var notes: [String] = []
    public var problem: String?
    /// Set when it can only run in Terminal, with the password.
    public var terminalCommand: String?
}

public struct NodePackages: Sendable {
    let home: URL
    let folders: [URL]
    let workFolder: URL
    let baseEnvironment: [String: String]

    public init() {
        let home = AppPaths.home
        self.init(home: home, folders: Self.usualFolders(home: home))
    }

    init(home: URL, folders: [URL], environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        self.folders = folders
        self.baseEnvironment = environment
        // An empty folder: the tools read settings from the folder they run in and the ones above it.
        workFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Sorvik-node", isDirectory: true)
    }

    /// Where Node and its tools usually live, the ones Terminal is most likely to use first.
    static func usualFolders(home: URL) -> [URL] {
        func versions(_ parent: String, _ tail: String, prefix: String = "") -> [URL] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).filter { $0.hasPrefix(prefix) && !$0.hasPrefix(".") }
            return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { URL(fileURLWithPath: "\(parent)/\($0)/\(tail)") }
        }
        let h = home.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"].map { URL(fileURLWithPath: $0) }
            + versions("\(h)/.nvm/versions/node", "bin")
            + versions("\(h)/Library/Application Support/fnm/node-versions", "installation/bin")
            + versions("\(h)/.local/share/fnm/node-versions", "installation/bin")
            + versions("\(h)/.asdf/installs/nodejs", "bin")
            + versions("\(h)/.local/share/mise/installs/node", "bin")
            + versions("/opt/homebrew/opt", "bin", prefix: "node@") + versions("/usr/local/opt", "bin", prefix: "node@")
            + ["Library/pnpm/bin", "Library/pnpm", ".yarn/bin", ".local/bin"].map { home.appendingPathComponent($0) }
    }

    private static func isProgram(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    // MARK: Running

    /// The tools start with `env node`, so the folder they are in has to come first.
    func environment(for executable: URL, reading: Bool) -> [String: String] {
        var env = baseEnvironment
        let pnpmHome = env["PNPM_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home.appendingPathComponent("Library/pnpm").path
        let nodeFolders = folders.filter { Self.isProgram($0.appendingPathComponent("node")) }.map(\.path)
        env["PATH"] = ([executable.deletingLastPathComponent().path] + nodeFolders
            + ["\(pnpmHome)/bin", pnpmHome, "/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        env["PNPM_HOME"] = pnpmHome
        env["HOME"] = home.path
        env["NO_COLOR"] = "1"
        env["LC_ALL"] = "en_US.UTF-8"
        env["npm_config_update_notifier"] = "false"
        env["npm_config_fund"] = "false"
        // Corepack would download yarn or pnpm just because Sorvik looked at them.
        env["COREPACK_ENABLE_NETWORK"] = "0"
        env["COREPACK_ENABLE_PROJECT_SPEC"] = "0"
        env["SKIP_YARN_COREPACK_CHECK"] = "1"
        if reading {
            // don't keep the screen waiting for minutes when offline
            env["npm_config_fetch_retries"] = "1"
            env["npm_config_fetch_timeout"] = "30000"
        }
        return env
    }

    private func read(_ executable: URL, _ arguments: [String]) async throws -> ProcessResult {
        AppPaths.ensure(workFolder)
        return try await ProcessRunner.run(executable, arguments, environment: environment(for: executable, reading: true),
                                           currentDirectory: workFolder, stopsChildren: true)
    }

    /// First line of the answer, or an error with the tool's own words.
    private func ask(_ executable: URL, _ arguments: [String]) async throws -> String {
        let result = try await read(executable, arguments)
        guard result.exitCode == 0, let line = result.stdout.split(separator: "\n").last else {
            throw NodeError.failed(Self.errorText(result))
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Reading

    /// Everything that is installed. Works offline.
    public func load() async throws -> NodeReport {
        var report = NodeReport()
        var seen: Set<String> = []
        for folder in folders {
            let node = folder.appendingPathComponent("node")
            guard Self.isProgram(node), seen.insert(node.resolvingSymlinksInPath().path).inserted else { continue }
            if let version = try? await ask(node, ["--version"]) {
                report.installs.append(NodeInstall(version: version.replacingOccurrences(of: "v", with: ""), path: node.path))
            }
        }
        try Task.checkCancellation()

        var candidates: [(NodeToolKind, URL)] = []
        seen = []
        for kind in NodeToolKind.allCases {
            for folder in folders {
                let program = folder.appendingPathComponent(kind.rawValue)
                if Self.isProgram(program), seen.insert(program.resolvingSymlinksInPath().path).inserted { candidates.append((kind, program)) }
            }
        }
        let found = await withTaskGroup(of: (Int, Result<NodeTool, Error>).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    do { return (index, .success(try await describe(candidate.0, candidate.1))) } catch { return (index, .failure(error)) }
                }
            }
            var all: [(Int, Result<NodeTool, Error>)] = []
            for await one in group { all.append(one) }
            return all.sorted { $0.0 < $1.0 }
        }
        try Task.checkCancellation()
        for (index, result) in found {
            switch result {
            case .success(let tool):
                if !report.tools.contains(where: { $0.id == tool.id }) { report.tools.append(tool) }
            case .failure(let error):
                report.notes.append("\(candidates[index].0.rawValue) (\(candidates[index].1.path)): \(error.localizedDescription)")
            }
        }
        for tool in report.tools {
            do {
                report.packages += try await packages(of: tool)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.notes.append("\(tool.kind.rawValue) (\(tool.executable.path)): \(error.localizedDescription)")
            }
        }
        report.packages.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return report
    }

    private func describe(_ kind: NodeToolKind, _ executable: URL) async throws -> NodeTool {
        let version = try await ask(executable, ["--version"])
        if kind == .yarn, (Semver(version)?.numbers.first ?? 0) >= 2 {
            throw NodeError.failed("Yarn \(version) has no global packages.")
        }
        let root = switch kind {
        case .npm, .pnpm: try await ask(executable, ["root", "-g"])
        case .yarn: try await ask(executable, ["global", "dir"])
        }
        guard root.hasPrefix("/") else { throw NodeError.failed("Couldn't find its global folder.") }
        var cache = switch kind {
        case .npm: try? await ask(executable, ["config", "get", "cache"])
        case .yarn: try? await ask(executable, ["cache", "dir"])
        case .pnpm: try? await ask(executable, ["store", "path"])
        }
        // yarn keeps packages in the home folder, but can put its commands in /usr/local/bin
        let commands = switch kind {
        case .npm: URL(fileURLWithPath: root).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin").path
        case .yarn: try? await ask(executable, ["global", "bin"])
        case .pnpm: try? await ask(executable, ["bin", "-g"])
        }
        // the clean command only empties this part
        if kind == .npm { cache = cache.map { $0 + "/_cacache" } }
        let node = URL(fileURLWithPath: "/usr/bin/env")
        let nodeVersion = try? await ProcessRunner.run(node, ["node", "--version"], environment: environment(for: executable, reading: true),
                                                       currentDirectory: workFolder)
        return NodeTool(kind: kind, executable: executable, version: version,
                        nodeVersion: nodeVersion.flatMap { $0.exitCode == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "v", with: "") : nil },
                        root: URL(fileURLWithPath: root).standardizedFileURL,
                        cache: cache.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil },
                        canWrite: Self.canWrite(root) && (commands.map(Self.canWrite) ?? true))
    }

    /// Checks the folder, or the closest one above it that exists.
    static func canWrite(_ path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return FileManager.default.isWritableFile(atPath: url.path)
    }

    private func packages(of tool: NodeTool) async throws -> [NodePackage] {
        switch tool.kind {
        case .npm:
            return Self.namesIn(tool.root).compactMap { Self.readPackage($0, at: tool.root.appendingPathComponent($0), tool) }
        case .yarn:
            guard let json = Self.object(at: tool.root.appendingPathComponent("package.json")) else { return [] }
            let wanted = json["dependencies"] as? [String: String] ?? [:]
            return wanted.compactMap { name, range in
                var package = Self.readPackage(name, at: tool.root.appendingPathComponent("node_modules/\(name)"), tool)
                if !Self.isRegistryRange(range) { package?.isCustom = true }
                return package
            }
        case .pnpm:
            let result = try await read(tool.executable, ["ls", "-g", "--depth=0", "--json"])
            guard let list = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]] else {
                throw NodeError.failed(Self.errorText(result))
            }
            // pnpm 11 keeps every install in its own folder and lists them one by one
            return list.flatMap { $0["dependencies"] as? [String: [String: Any]] ?? [:] }.compactMap { name, info in
                let path = info["path"] as? String ?? tool.root.appendingPathComponent(name).path
                let version = info["version"] as? String ?? ""
                var package = Self.readPackage(name, at: URL(fileURLWithPath: path), tool) ?? NodePackage(name: name, version: version, tool: tool)
                // here every package is a link into pnpm's store
                package.isLinked = version.hasPrefix("link:")
                if Semver(version) == nil { package.isCustom = true }
                return package
            }
        }
    }

    private static func namesIn(_ root: URL) -> [String] {
        let files = FileManager.default
        return ((try? files.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.flatMap { name -> [String] in
            guard name.hasPrefix("@") else { return [name] }
            let inside = (try? files.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)) ?? []
            return inside.filter { !$0.hasPrefix(".") }.map { "\(name)/\($0)" }
        }
    }

    private static func object(at url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func readPackage(_ name: String, at folder: URL, _ tool: NodeTool) -> NodePackage? {
        guard let json = object(at: folder.appendingPathComponent("package.json")) else { return nil }
        var package = NodePackage(name: name, version: json["version"] as? String ?? "?", tool: tool)
        package.path = folder.path
        package.summary = json["description"] as? String
        package.homepage = json["homepage"] as? String
        package.license = json["license"] as? String
        if let bin = json["bin"] as? [String: Any] {
            package.commands = bin.keys.sorted()
        } else if json["bin"] is String {
            package.commands = [(name as NSString).lastPathComponent]
        }
        package.isLinked = (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) != nil
        // installed under another name: "name@latest" would be a different package
        package.isCustom = (json["name"] as? String).map { $0 != name } ?? true
        return package
    }

    /// "^1.2.3" or "latest", not an address or a path.
    static func isRegistryRange(_ range: String) -> Bool {
        !range.contains("/") && !range.contains(":")
    }

    /// Asks the registry for newer versions. Returns what it found even when one tool fails.
    public func updates(for report: NodeReport) async -> NodeUpdates {
        await withTaskGroup(of: NodeUpdates.self) { group in
            for tool in report.tools {
                // pnpm fails when it has no packages at all
                let mine = report.packages.filter { $0.tool == tool && $0.canUpdate }
                guard !mine.isEmpty else { continue }
                group.addTask {
                    var updates = NodeUpdates()
                    do {
                        let latest = try await latestVersions(tool)
                        for package in mine {
                            if let version = latest[package.name], Semver.isNewer(version, than: package.version) { updates.versions[package.id] = version }
                        }
                    } catch {
                        updates.problems = ["\(tool.kind.rawValue): \(error.localizedDescription)"]
                    }
                    return updates
                }
            }
            var all = NodeUpdates()
            for await one in group {
                all.versions.merge(one.versions) { a, _ in a }
                all.problems += one.problems
            }
            all.problems.sort()
            return all
        }
    }

    /// These commands exit with 1 when there are updates, so what they print decides.
    private func latestVersions(_ tool: NodeTool) async throws -> [String: String] {
        let arguments = switch tool.kind {
        case .npm: ["outdated", "-g", "--json"]
        case .yarn: ["outdated", "--json", "--cwd", tool.root.path]
        case .pnpm: ["outdated", "-g", "--format", "json"]
        }
        let result = try await read(tool.executable, arguments)
        let latest = tool.kind == .yarn ? Self.parseYarnOutdated(result.stdout) : Self.parseOutdated(result.stdout)
        if let latest { return latest }
        let nothing = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if result.exitCode == 0, nothing || tool.kind == .yarn { return [:] }
        throw NodeError.failed(Self.errorText(result))
    }

    static func parseOutdated(_ json: String) -> [String: String]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        if let error = root["error"] as? [String: Any], error["code"] != nil { return nil }
        return root.compactMapValues { value in
            // npm gives a list when a package is there more than once
            let entry = value as? [String: Any] ?? (value as? [[String: Any]])?.first
            return entry?["latest"] as? String
        }
    }

    /// yarn prints one JSON object per line; the table has the versions.
    static func parseYarnOutdated(_ output: String) -> [String: String]? {
        for line in output.split(separator: "\n") {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], entry["type"] as? String == "table",
                  let table = entry["data"] as? [String: Any], let head = table["head"] as? [String], let body = table["body"] as? [[String]],
                  let name = head.firstIndex(of: "Package"), let latest = head.firstIndex(of: "Latest") else { continue }
            var versions: [String: String] = [:]
            for row in body where row.count > max(name, latest) { versions[row[name]] = row[latest] }
            return versions
        }
        return nil
    }

    public func search(_ text: String, with tools: [NodeTool]) async throws -> [NodeSearchResult] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        guard !text.hasPrefix("-") else { throw NodeError.badName(text) }
        guard let npm = tools.first(where: { $0.kind == .npm }) else { throw NodeError.noNpm }
        let result = try await read(npm.executable, ["search", "--json", "--searchlimit=40", text])
        guard result.exitCode == 0, let list = Self.parseSearch(result.stdout) else { throw NodeError.failed(Self.errorText(result)) }
        let exact: (NodeSearchResult) -> Bool = { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        return list.filter(exact) + list.filter { !exact($0) }
    }

    static func parseSearch(_ json: String) -> [NodeSearchResult]? {
        guard let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return list.compactMap { entry in
            guard let name = entry["name"] as? String, NodeAction.isValid(name) else { return nil }
            return NodeSearchResult(name: name, version: entry["version"] as? String ?? "", summary: entry["description"] as? String,
                                    publisher: (entry["publisher"] as? [String: Any])?["username"] as? String,
                                    date: (entry["date"] as? String).flatMap { try? dates.parse($0) },
                                    homepage: (entry["links"] as? [String: Any])?["homepage"] as? String)
        }
    }

    /// Size per path, for npm packages and the caches. yarn and pnpm share files between packages, so a size would mislead.
    public func sizes(of report: NodeReport) async throws -> [String: Int64] {
        let packages = report.packages.filter { $0.tool.kind == .npm && !$0.isLinked }.compactMap(\.path)
        return try await FolderSize.measure(packages + report.caches.map(\.path))
    }

    // MARK: Changing

    public func preview(_ action: NodeAction) async throws -> NodePreview {
        let commands = try action.commands()
        var preview = NodePreview(commands: commands.map(\.text))
        if commands.contains(where: { !$0.tool.canWrite }), !action.isCacheClean {
            preview.terminalCommand = commands.map(\.terminalText).joined(separator: " && ")
        }
        if case .cleanCache = action { return preview }
        for command in commands where command.tool.kind == .npm {
            let result = try await read(command.tool.executable, command.arguments + ["--dry-run"])
            guard result.exitCode == 0 else {
                preview.problem = Self.errorText(result)
                return preview
            }
            preview.changes += Self.parseChanges(result.stdout, first: Self.names(in: action))
            if result.stderr.contains("EBADENGINE") {
                preview.notes.append("npm warns that something here wants a different Node version than \(command.tool.nodeVersion ?? "yours"). It may not work.")
            }
        }
        return preview
    }

    private static func names(in action: NodeAction) -> Set<String> {
        switch action {
        case .install(let name, _): [name]
        case .uninstall(let package): [package.name]
        case .update(let packages): Set(packages.map(\.name))
        case .cleanCache: []
        }
    }

    /// Reads lines like "change eslint 9.30.1 => 10.17.0". npm also lists packages that stay the same; those are left out.
    static func parseChanges(_ output: String, first: Set<String>) -> [String] {
        var main: [String] = [], other: [String] = []
        for line in output.split(separator: "\n") {
            guard let match = line.wholeMatch(of: /(add|change|remove) (\S+) (\S+)(?: => (\S+))?\s*/) else { continue }
            if let new = match.4, new == match.3 { continue }
            let text = "\(match.1) \(match.2) \(match.3)" + (match.4.map { " → \($0)" } ?? "")
            if first.contains(String(match.2)) { main.append(text) } else { other.append(text) }
        }
        return main + other
    }

    public func perform(_ action: NodeAction, onLine: @escaping @Sendable (String) async -> Void) async throws {
        AppPaths.ensure(workFolder)
        let commands = try action.commands()
        for command in commands {
            let result = try await ProcessRunner.run(
                command.tool.executable, command.arguments, environment: environment(for: command.tool.executable, reading: false),
                currentDirectory: workFolder, mergeStderr: true, stopsChildren: true, onStdoutLine: onLine)
            guard result.exitCode != 0 else { continue }
            if !command.tool.canWrite, result.stdout.contains("EACCES") || result.stdout.contains("EPERM") {
                throw NodeError.needsPassword(command: command.terminalText)
            }
            throw NodeError.failed(Self.errorText(result))
        }
    }

    /// The tool's own error, without the prefixes and the log file line.
    static func errorText(_ result: ProcessResult) -> String {
        let lines = (result.stderr + "\n" + result.stdout).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let errors = lines.compactMap { line -> String? in
            guard let match = line.wholeMatch(of: /(?:npm (?:error|ERR!)|error|ERROR|ERR_PNPM_\w+)\s+(.+)/) else { return nil }
            let text = String(match.1)
            let isNoise = text.hasPrefix("code ") || text.contains("complete log of this run")
                || text.wholeMatch(of: /(?:E?[A-Z0-9]+|4\d\d)/) != nil
            return isNoise ? nil : text
        }
        if !errors.isEmpty { return errors.prefix(4).joined(separator: "\n") }
        return lines.last { !$0.isEmpty && !"{}[]".contains($0) } ?? "It stopped with code \(result.exitCode)."
    }
}

extension NodeAction {
    var isCacheClean: Bool { if case .cleanCache = self { true } else { false } }
}

/// Just enough of semantic versioning to tell newer from older.
public struct Semver: Sendable, Equatable {
    public let numbers: [Int]
    public let prerelease: String?

    public init?(_ text: String) {
        guard let match = text.wholeMatch(of: /v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.\-]+))?(?:\+.*)?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        numbers = [major, minor, patch]
        prerelease = match.4.map(String.init)
    }

    /// False when either one isn't a version.
    public static func isNewer(_ new: String, than old: String) -> Bool {
        guard let new = Semver(new), let old = Semver(old) else { return false }
        if new.numbers != old.numbers { return old.numbers.lexicographicallyPrecedes(new.numbers) }
        switch (new.prerelease, old.prerelease) {
        case (nil, .some): return true
        case (let a?, let b?): return a.compare(b, options: .numeric) == .orderedDescending
        default: return false
        }
    }

    /// A jump that may break things: 1.x to 2.x, or 0.1 to 0.2.
    public static func isBigJump(from old: String, to new: String) -> Bool {
        guard let new = Semver(new), let old = Semver(old) else { return false }
        return new.numbers[0] != old.numbers[0] || (new.numbers[0] == 0 && new.numbers[1] != old.numbers[1])
    }
}

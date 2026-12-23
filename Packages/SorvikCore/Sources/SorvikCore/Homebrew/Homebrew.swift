import Foundation

// Manages Homebrew packages by running the user's own `brew`. Nothing here installs Homebrew itself.

public enum BrewKind: String, Sendable, CaseIterable {
    case formula, cask

    var flag: String { "--" + rawValue }
    public var title: String { self == .formula ? "Command-line tool" : "App" }
}

public struct BrewPackage: Identifiable, Sendable, Hashable {
    public let kind: BrewKind
    /// Short name, e.g. "jq".
    public let name: String
    /// Name with its tap for third-party packages, e.g. "mongodb/brew/mongosh". This is what brew is given.
    public let fullName: String
    public var displayName: String?
    public var summary: String?
    public var homepage: String?
    public var license: String?
    public var tap: String?
    public var caveats: String?
    public var installedVersions: [String] = []
    public var latestVersion: String?
    public var isOutdated = false
    public var isPinned = false
    public var isDeprecated = false
    /// The app updates itself, so brew doesn't list updates for it.
    public var updatesItself = false
    /// False when it only came along because something else needs it.
    public var installedOnRequest = true
    public var installedAt: Date?
    public var dependencies: [String] = []
    /// Installed packages that need this one.
    public var neededBy: [String] = []
    /// Files and folders that make up the package, used for its size.
    public var paths: [String] = []
    /// Homebrew ignores the package because its tap isn't trusted, so only the name and version are known.
    public var isIgnored = false

    public var id: String { "\(kind.rawValue):\(fullName)" }
    public var isInstalled: Bool { !installedVersions.isEmpty }
    public var installedVersion: String? { installedVersions.last }

    public init(kind: BrewKind, name: String, fullName: String? = nil) {
        self.kind = kind
        self.name = name
        self.fullName = fullName ?? name
    }

    /// Packages Homebrew ignores are only known by their short name.
    public func isSamePackage(as other: BrewPackage) -> Bool {
        guard kind == other.kind else { return false }
        return fullName == other.fullName || (isIgnored && name == other.name)
    }

    public func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        return [name, displayName, summary].contains { $0?.localizedCaseInsensitiveContains(text) == true }
    }
}

public struct BrewService: Identifiable, Sendable, Hashable {
    public enum Status: String, Sendable { case running, stopped, failed }

    public let name: String
    public let status: Status
    /// Starts by itself at login (or at boot for root services).
    public let startsAutomatically: Bool
    /// Set up with sudo. Starting or stopping it needs the password, so that is done in Terminal.
    public let runsAsRoot: Bool
    public let exitCode: Int?

    public var id: String { name }
}

public struct BrewReport: Sendable {
    public var version: String?
    public var packages: [BrewPackage] = []
    public var services: [BrewService] = []
    /// Couldn't read the services, while the packages are fine.
    public var servicesProblem: String?

    public init() {}

    public var outdated: [BrewPackage] { packages.filter(\.isOutdated) }
    /// What "Update All" changes: held packages stay as they are.
    public var updatable: [BrewPackage] { outdated.filter { !$0.isPinned } }
}

public enum BrewError: Error, LocalizedError, Equatable {
    case notInstalled
    case badName(String)
    case nothingSelected
    case needsPassword(command: String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Homebrew isn't installed on this Mac."
        case .badName(let name): "“\(name)” isn't a valid package name."
        case .nothingSelected: "No package was selected."
        case .needsPassword: "This needs your password, and Homebrew only asks for it in Terminal."
        case .failed(let why): why
        }
    }
}

public enum BrewServiceCommand: String, Sendable {
    case start, stop, restart
}

/// Something that changes packages or services.
public enum BrewAction: Sendable, Equatable {
    case install(BrewPackage)
    case uninstall(BrewPackage)
    case upgrade([BrewPackage])
    case upgradeAll
    case pin(BrewPackage)
    case unpin(BrewPackage)
    case service(BrewServiceCommand, String)
    case update
    case cleanup
    case autoremove
    case doctor

    /// One brew call per entry: a formula and a cask can share a name, so the two kinds never mix in one call.
    public func commands() throws -> [[String]] {
        switch self {
        case .install(let p): [["install", p.kind.flag, try Self.checked(p.fullName)]]
        case .uninstall(let p): [["uninstall", p.kind.flag, try Self.checked(p.fullName)]]
        case .upgrade(let packages): try Self.upgrades(packages)
        case .upgradeAll: [["upgrade"]]
        case .pin(let p): [["pin", p.kind.flag, try Self.checked(p.fullName)]]
        case .unpin(let p): [["unpin", p.kind.flag, try Self.checked(p.fullName)]]
        case .service(let command, let name): [["services", command.rawValue, try Self.checked(name)]]
        case .update: [["update"]]
        case .cleanup: [["cleanup"]]
        case .autoremove: [["autoremove"]]
        case .doctor: [["doctor"]]
        }
    }

    /// `brew upgrade` without names updates everything, so an empty list must never get that far.
    private static func upgrades(_ packages: [BrewPackage]) throws -> [[String]] {
        guard !packages.isEmpty else { throw BrewError.nothingSelected }
        return try BrewKind.allCases.compactMap { kind in
            let names = try packages.filter { $0.kind == kind }.map { try checked($0.fullName) }
            return names.isEmpty ? nil : ["upgrade", kind.flag] + names
        }
    }

    /// Actions that can say what they would do first.
    public var canPreview: Bool {
        switch self {
        case .install, .uninstall, .upgrade, .upgradeAll, .cleanup, .autoremove: true
        case .pin, .unpin, .service, .update, .doctor: false
        }
    }

    /// What to paste into Terminal to do the same by hand.
    public var terminalCommand: String {
        ((try? commands()) ?? []).map { (["brew"] + $0).joined(separator: " ") }.joined(separator: " && ")
    }

    static func checked(_ name: String) throws -> String {
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9@._+\/\-]*/) != nil else { throw BrewError.badName(name) }
        return name
    }
}

/// What an action would do, in brew's own words.
public struct BrewPreview: Sendable, Equatable {
    public let text: String
    /// Set when brew refuses, e.g. another package still needs this one.
    public let problem: String?

    public var isEmpty: Bool { text.isEmpty && problem == nil }
}

public struct Homebrew: Sendable {
    public let brew: URL
    let launchDaemons: URL
    let isRootServiceRunning: @Sendable (String) async -> Bool

    public init?() {
        guard let path = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile) else { return nil }
        self.init(brew: URL(fileURLWithPath: path))
    }

    init(brew: URL, launchDaemons: URL = URL(fileURLWithPath: "/Library/LaunchDaemons"),
         isRootServiceRunning: (@Sendable (String) async -> Bool)? = nil) {
        self.brew = brew
        self.launchDaemons = launchDaemons
        self.isRootServiceRunning = isRootServiceRunning ?? { label in
            let result = try? await ProcessRunner.run(URL(fileURLWithPath: "/bin/launchctl"), ["print", "system/\(label)"])
            return result?.stdout.contains("state = running") == true
        }
    }

    public var prefix: URL { brew.deletingLastPathComponent().deletingLastPathComponent() }

    /// brew can't ask questions here. Cleaning up and removing unused packages have their own buttons,
    /// so install, update and uninstall must not do them on the side.
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(prefix.path)/bin:\(prefix.path)/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        for key in ["NO_ASK", "NO_AUTO_UPDATE", "NO_COLOR", "NO_EMOJI", "NO_ENV_HINTS", "NO_AUTOREMOVE", "NO_INSTALL_CLEANUP"] {
            env["HOMEBREW_" + key] = "1"
        }
        env["LC_ALL"] = "en_US.UTF-8"
        return env
    }

    private func read(_ arguments: [String]) async throws -> ProcessResult {
        try await ProcessRunner.run(brew, arguments, environment: environment, stopsChildren: true)
    }

    // MARK: Reading

    public func load() async throws -> BrewReport {
        async let info = read(["info", "--json=v2", "--installed"])
        async let services = read(["services", "list", "--json"])
        async let version = read(["--version"])

        var report = BrewReport()
        let infoResult = try await info
        guard let packages = Self.parseInfo(infoResult.stdout) else {
            throw BrewError.failed(Self.errorText(infoResult))
        }
        report.packages = addIgnored(to: withPaths(packages))
        report.version = (try? await version)?.stdout.split(separator: "\n").first
            .map { $0.replacingOccurrences(of: "Homebrew ", with: "") }
        do {
            let result = try await services
            if let list = Self.parseServices(result.stdout) {
                report.services = await resolve(list)
            } else {
                report.servicesProblem = Self.errorText(result)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            report.servicesProblem = error.localizedDescription
        }
        return report
    }

    /// Formulae and casks whose name matches, with descriptions when brew has them.
    public func search(_ text: String, limit: Int = 40) async throws -> [BrewPackage] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        guard !text.hasPrefix("-") else { throw BrewError.badName(text) }
        async let formulae = searchNames(text, .formula, limit)
        async let casks = searchNames(text, .cask, limit)
        let found = try await (formulae, casks)
        async let a = details(found.0, .formula)
        async let b = details(found.1, .cask)
        let exact: (BrewPackage) -> Bool = { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        let all = try await a + b
        return all.filter(exact) + all.filter { !exact($0) }
    }

    private func searchNames(_ text: String, _ kind: BrewKind, _ limit: Int) async throws -> [String] {
        let result = try await read(["search", kind.flag, text])
        if result.exitCode != 0 {
            // brew also fails when nothing matches
            if result.stderr.contains("No formula") || result.stderr.contains("No cask") { return [] }
            throw BrewError.failed(Self.errorText(result))
        }
        let names = result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return Array(names.filter { (try? BrewAction.checked($0)) != nil }.prefix(limit))
    }

    private func details(_ names: [String], _ kind: BrewKind) async throws -> [BrewPackage] {
        guard !names.isEmpty else { return [] }
        let result = try await read(["info", "--json=v2", kind.flag] + names)
        let known = Self.parseInfo(result.stdout) ?? []
        guard known.isEmpty else { return known }
        // One package brew can't read (often from an untrusted tap) fails the whole call.
        // Try again without the tap ones, and show the rest by name.
        let plain = names.filter { !$0.contains("/") }
        let readable = plain.isEmpty || plain.count == names.count ? [] : try await details(plain, kind)
        let missing = names.filter { name in !readable.contains { $0.fullName == name } }
        return readable + missing.map { BrewPackage(kind: kind, name: ($0 as NSString).lastPathComponent, fullName: $0) }
    }

    /// Size on disk per package id.
    public func sizes(of packages: [BrewPackage]) async throws -> [String: Int64] {
        let paths = packages.flatMap(\.paths)
        guard !paths.isEmpty else { return [:] }
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/du"), ["-sk"] + paths)
        var bytes: [String: Int64] = [:]
        for line in result.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            bytes[String(parts[1])] = kb * 1024
        }
        var sizes: [String: Int64] = [:]
        for package in packages {
            let known = package.paths.compactMap { bytes[$0] }
            if !known.isEmpty { sizes[package.id] = known.reduce(0, +) }
        }
        return sizes
    }

    // MARK: Changing

    public func preview(_ action: BrewAction) async throws -> BrewPreview {
        var text: [String] = []
        for command in try action.commands() {
            let result = try await read([command[0], "--dry-run"] + command.dropFirst())
            if result.exitCode != 0 { return BrewPreview(text: "", problem: Self.errorText(result)) }
            text.append(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return BrewPreview(text: text.filter { !$0.isEmpty }.joined(separator: "\n"), problem: nil)
    }

    /// Runs the action. Returns false when `doctor` found something to report; other failures throw.
    @discardableResult
    public func perform(_ action: BrewAction, onLine: @escaping @Sendable (String) async -> Void) async throws -> Bool {
        for command in try action.commands() {
            let result = try await ProcessRunner.run(
                brew, command, environment: environment, mergeStderr: true, stopsChildren: true, onStdoutLine: onLine)
            guard result.exitCode != 0 else { continue }
            if action == .doctor, !result.stdout.contains("Error:") { return false }
            if Self.needsPassword(result.stdout) { throw BrewError.needsPassword(command: action.terminalCommand) }
            throw BrewError.failed(Self.errorText(result))
        }
        return true
    }

    static func needsPassword(_ output: String) -> Bool {
        output.contains("sudo: a terminal is required") || output.contains("sudo: a password is required")
            || output.contains("sudo: no tty present")
    }

    /// The part after "Error:", without the warnings brew prints before it.
    static func errorText(_ result: ProcessResult) -> String {
        let lines = (result.stderr.isEmpty ? result.stdout : result.stderr)
            .split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let start = lines.firstIndex(where: { $0.hasPrefix("Error:") }) {
            return lines[start...].prefix(6).joined(separator: "\n").replacingOccurrences(of: "Error: ", with: "")
        }
        return lines.last ?? "Homebrew stopped with code \(result.exitCode)."
    }

    // MARK: Parsing

    /// Reads `brew info --json=v2`. Field by field, so a change in one of them doesn't lose the list.
    static func parseInfo(_ json: String) -> [BrewPackage]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        let formulae = (root["formulae"] as? [[String: Any]] ?? []).compactMap(formula)
        let casks = (root["casks"] as? [[String: Any]] ?? []).compactMap(cask)
        return fillNeededBy(formulae + casks)
    }

    private static func formula(_ f: [String: Any]) -> BrewPackage? {
        guard let name = f["name"] as? String else { return nil }
        var p = BrewPackage(kind: .formula, name: name, fullName: f["full_name"] as? String)
        fillCommon(&p, f)
        p.license = f["license"] as? String
        if let stable = (f["versions"] as? [String: Any])?["stable"] as? String {
            let revision = f["revision"] as? Int ?? 0
            p.latestVersion = revision > 0 ? "\(stable)_\(revision)" : stable
        }
        let installed = f["installed"] as? [[String: Any]] ?? []
        p.installedVersions = installed.compactMap { $0["version"] as? String }
        p.installedOnRequest = installed.isEmpty || installed.contains { $0["installed_on_request"] as? Bool ?? true }
        p.installedAt = (installed.last?["time"] as? Double).map(Date.init(timeIntervalSince1970:))
        if let runtime = installed.last?["runtime_dependencies"] as? [[String: Any]] {
            p.dependencies = runtime.filter { $0["declared_directly"] as? Bool ?? true }.compactMap { $0["full_name"] as? String }
        } else {
            p.dependencies = f["dependencies"] as? [String] ?? []
        }
        return p
    }

    private static func cask(_ c: [String: Any]) -> BrewPackage? {
        guard let token = c["token"] as? String else { return nil }
        var p = BrewPackage(kind: .cask, name: token, fullName: c["full_token"] as? String)
        fillCommon(&p, c)
        p.displayName = (c["name"] as? [String])?.first
        p.latestVersion = c["version"] as? String
        p.installedVersions = (c["installed"] as? String).map { [$0] } ?? []
        p.updatesItself = c["auto_updates"] as? Bool ?? false
        p.installedAt = (c["installed_time"] as? Double).map(Date.init(timeIntervalSince1970:))
        let needs = c["depends_on"] as? [String: Any] ?? [:]
        p.dependencies = (needs["formula"] as? [String] ?? []) + (needs["cask"] as? [String] ?? [])
        p.paths = (c["artifacts"] as? [[String: Any]] ?? []).compactMap { $0["app"] == nil ? nil : $0["target"] as? String }
        return p
    }

    private static func fillCommon(_ p: inout BrewPackage, _ d: [String: Any]) {
        p.summary = d["desc"] as? String
        p.homepage = d["homepage"] as? String
        p.tap = d["tap"] as? String
        p.caveats = d["caveats"] as? String
        p.isOutdated = d["outdated"] as? Bool ?? false
        p.isPinned = d["pinned"] as? Bool ?? false
        p.isDeprecated = (d["deprecated"] as? Bool ?? false) || (d["disabled"] as? Bool ?? false)
    }

    private static func fillNeededBy(_ packages: [BrewPackage]) -> [BrewPackage] {
        var users: [String: [String]] = [:]
        for package in packages where package.isInstalled {
            for dependency in package.dependencies { users[dependency, default: []].append(package.name) }
        }
        return packages.map { package in
            var package = package
            // a cask can share its name with the formula that is really needed
            if package.kind == .formula { package.neededBy = (users[package.fullName] ?? []).sorted() }
            return package
        }
    }

    private func withPaths(_ packages: [BrewPackage]) -> [BrewPackage] {
        packages.map { package in
            var package = package
            let folder = package.kind == .formula ? "Cellar" : "Caskroom"
            package.paths.append(prefix.appendingPathComponent("\(folder)/\(package.name)").path)
            package.paths = package.paths.filter(FileManager.default.fileExists)
            return package
        }
    }

    /// Homebrew leaves packages from taps it doesn't trust out of its list. They're still on the disk, so show them.
    private func addIgnored(to packages: [BrewPackage]) -> [BrewPackage] {
        var all = packages
        for (kind, folder) in [(BrewKind.formula, "Cellar"), (.cask, "Caskroom")] {
            let known = Set(packages.filter { $0.kind == kind }.map(\.name))
            let root = prefix.appendingPathComponent(folder)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            where !name.hasPrefix(".") && !known.contains(name) {
                let path = root.appendingPathComponent(name).path
                let versions = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }
                guard !versions.isEmpty else { continue }
                var package = BrewPackage(kind: kind, name: name)
                package.installedVersions = versions.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
                package.isIgnored = true
                package.paths = [path]
                all.append(package)
            }
        }
        return all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct RawService: Equatable {
        let name: String
        let status: String
        let user: String?
        let exitCode: Int?
    }

    static func parseServices(_ json: String) -> [RawService]? {
        guard let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        return list.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            return RawService(name: name, status: entry["status"] as? String ?? "none",
                              user: entry["user"] as? String, exitCode: entry["exit_code"] as? Int)
        }
    }

    /// brew says "none" for services started with sudo, even while they run. Check those with launchd.
    private func resolve(_ list: [RawService]) async -> [BrewService] {
        var services: [BrewService] = []
        for raw in list {
            let label = ["sh.brew.", "homebrew.mxcl."].map { $0 + raw.name }.first {
                FileManager.default.fileExists(atPath: launchDaemons.appendingPathComponent($0 + ".plist").path)
            }
            if let label {
                services.append(BrewService(name: raw.name, status: await isRootServiceRunning(label) ? .running : .stopped,
                                            startsAutomatically: true, runsAsRoot: true, exitCode: nil))
                continue
            }
            let status: BrewService.Status = switch raw.status {
            case "started", "scheduled": .running
            case "error": .failed
            default: .stopped
            }
            services.append(BrewService(name: raw.name, status: status, startsAutomatically: raw.status != "none",
                                        runsAsRoot: raw.user == "root", exitCode: raw.exitCode))
        }
        return services
    }
}

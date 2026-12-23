import Foundation
import Testing
@testable import SorvikCore

/// Everything here runs a fake `brew` script in a temp folder. The real one is only read, by the opt-in probe.
@Suite struct HomebrewTests {
    let dir: TempDir
    var log: URL { dir.url.appendingPathComponent("calls.txt") }

    init() throws { dir = try TempDir() }

    /// A brew that notes its arguments, then runs `body`.
    func fake(_ body: String, runningAsRoot: Set<String> = []) throws -> Homebrew {
        let script = try dir.write("bin/brew", "#!/bin/bash\necho \"$*\" >> '\(log.path)'\n\(body)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Homebrew(brew: script, launchDaemons: dir.url.appendingPathComponent("LaunchDaemons"),
                        isRootServiceRunning: { runningAsRoot.contains($0) })
    }

    func calls() -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    static let info = """
    {"formulae":[
      {"name":"jq","full_name":"jq","tap":"homebrew/core","desc":"JSON processor","versions":{"stable":"1.8.2"},"revision":1,
       "outdated":true,"pinned":false,
       "installed":[{"version":"1.8.1","time":1791442161,"installed_on_request":true,
         "runtime_dependencies":[{"full_name":"oniguruma","declared_directly":true},{"full_name":"deep","declared_directly":false}]}]},
      {"name":"oniguruma","full_name":"oniguruma","versions":{"stable":"6.9"},"outdated":true,"pinned":true,
       "installed":[{"version":"6.8","installed_on_request":false,"runtime_dependencies":[]}]},
      {"name":"docker","full_name":"docker","versions":{"stable":"1"},"installed":[{"version":"1","installed_on_request":true}]}],
     "casks":[
      {"token":"docker","full_token":"docker","name":["Docker Desktop"],"version":"5","installed":"4","outdated":false,"auto_updates":true,
       "depends_on":{"macos":{}},"artifacts":[{"app":["Docker.app"],"target":"/Applications/Docker.app"},{"zap":[]}]}]}
    """

    // MARK: Reading

    @Test func readsFormulaeAndCasks() throws {
        let packages = try #require(Homebrew.parseInfo(Self.info))
        let jq = try #require(packages.first { $0.name == "jq" })
        #expect(jq.installedVersion == "1.8.1")
        #expect(jq.latestVersion == "1.8.2_1")
        #expect(jq.isOutdated)
        #expect(jq.dependencies == ["oniguruma"])
        let dependency = try #require(packages.first { $0.name == "oniguruma" })
        #expect(dependency.neededBy == ["jq"])
        #expect(!dependency.installedOnRequest)
        #expect(dependency.isPinned)

        let dockers = packages.filter { $0.name == "docker" }
        #expect(Set(dockers.map(\.id)).count == 2)
        let cask = try #require(dockers.first { $0.kind == .cask })
        #expect(cask.displayName == "Docker Desktop")
        #expect(cask.installedVersion == "4")
        #expect(cask.updatesItself)
        #expect(cask.paths == ["/Applications/Docker.app"])
        #expect(Homebrew.parseInfo("Error: nope") == nil)
    }

    @Test func loadsPackagesServicesAndIgnoredOnes() async throws {
        try dir.write("info.json", Self.info)
        try dir.write("services.json", """
        [{"name":"redis","status":"started","user":"me","exit_code":null},
         {"name":"mysql","status":"error","user":"me","exit_code":1},
         {"name":"nginx","status":"none","user":"root","exit_code":null},
         {"name":"php","status":"none","user":"root","exit_code":null},
         {"name":"clamav","status":"none","user":null,"exit_code":null}]
        """)
        try dir.write("LaunchDaemons/homebrew.mxcl.nginx.plist", "")
        try dir.write("LaunchDaemons/sh.brew.php.plist", "")
        try dir.write("Cellar/jq/1.8.1/bin/jq", String(repeating: "x", count: 20_000))
        try dir.write("Cellar/mongosh/2.9/bin/mongosh", "x")
        try dir.write("Cellar/mongosh/2.10/bin/mongosh", "x")
        let brew = try fake("""
        case "$1" in
          info) echo "Warning: noise" >&2; cat '\(dir.url.path)/info.json';;
          services) cat '\(dir.url.path)/services.json';;
          --version) echo "Homebrew 7.0.21";;
        esac
        """, runningAsRoot: ["homebrew.mxcl.nginx"])
        let report = try await brew.load()
        #expect(report.version == "7.0.21")
        #expect(report.outdated.count == 2)
        #expect(report.updatable.map(\.name) == ["jq"])

        let ignored = try #require(report.packages.first { $0.name == "mongosh" })
        #expect(ignored.isIgnored)
        #expect(ignored.installedVersion == "2.10")

        let services = Dictionary(uniqueKeysWithValues: report.services.map { ($0.name, $0) })
        #expect(services["redis"]?.status == .running)
        #expect(services["mysql"]?.status == .failed)
        #expect(services["nginx"]?.status == .running)
        #expect(services["nginx"]?.runsAsRoot == true)
        #expect(services["php"]?.status == .stopped)
        #expect(services["php"]?.runsAsRoot == true)
        #expect(services["clamav"]?.runsAsRoot == false)

        let sizes = try await brew.sizes(of: report.packages)
        #expect((sizes["formula:jq"] ?? 0) >= 20_000)
    }

    @Test func unreadableListIsAnError() async throws {
        let brew = try fake("echo 'Warning: old' >&2; echo 'Error: broken tap' >&2; exit 1")
        await #expect(throws: BrewError.failed("broken tap")) { try await brew.load() }
    }

    @Test func searchPutsTheExactNameFirst() async throws {
        try dir.write("info.json", """
        {"formulae":[{"name":"ajq","full_name":"ajq","installed":[]},{"name":"jq","full_name":"jq","desc":"JSON","installed":[]}],"casks":[]}
        """)
        let brew = try fake("""
        case "$1 $2" in
          "search --formula") printf '==> Formulae\\najq\\njq\\n';;
          "search --cask") echo 'Error: No casks found for "jq".' >&2; exit 1;;
          "info --json=v2") cat '\(dir.url.path)/info.json';;
        esac
        """)
        let found = try await brew.search(" jq ")
        #expect(found.map(\.name) == ["jq", "ajq"])
        #expect(calls().contains("info --json=v2 --formula ajq jq"))
        await #expect(throws: BrewError.badName("--eval")) { try await brew.search("--eval") }
    }

    @Test func untrustedTapsDontHideOtherResults() async throws {
        let brew = try fake("""
        case "$*" in
          "search --formula mongo") printf 'mongosh\\na/b/mongo\\n';;
          search*) echo 'Error: No casks found' >&2; exit 1;;
          *a/b/mongo*) echo 'Error: not trusted' >&2; exit 1;;
          info*) echo '{"formulae":[{"name":"mongosh","full_name":"mongosh","desc":"Shell","installed":[]}],"casks":[]}';;
        esac
        """)
        let found = try await brew.search("mongo")
        #expect(found.map(\.fullName) == ["a/b/mongo", "mongosh"])
        #expect(found.last?.summary == "Shell")

        var onDisk = BrewPackage(kind: .formula, name: "mongo")
        onDisk.isIgnored = true
        #expect(onDisk.isSamePackage(as: found[0]))
        #expect(!onDisk.isSamePackage(as: BrewPackage(kind: .cask, name: "mongo")))
        #expect(!BrewPackage(kind: .formula, name: "mongo").isSamePackage(as: found[0]))
    }

    // MARK: Commands

    @Test func commandsNameTheKind() throws {
        let jq = BrewPackage(kind: .formula, name: "jq")
        let app = BrewPackage(kind: .cask, name: "docker")
        let tapped = BrewPackage(kind: .formula, name: "x", fullName: "a/b/x")
        #expect(try BrewAction.install(app).commands() == [["install", "--cask", "docker"]])
        #expect(try BrewAction.uninstall(tapped).commands() == [["uninstall", "--formula", "a/b/x"]])
        #expect(try BrewAction.upgrade([app, jq]).commands() == [["upgrade", "--formula", "jq"], ["upgrade", "--cask", "docker"]])
        #expect(try BrewAction.upgradeAll.commands() == [["upgrade"]])
        #expect(try BrewAction.service(.restart, "php@8.3").commands() == [["services", "restart", "php@8.3"]])
        #expect(BrewAction.upgrade([jq, app]).terminalCommand == "brew upgrade --formula jq && brew upgrade --cask docker")
    }

    @Test func refusesEmptyAndOddNames() {
        #expect(throws: BrewError.nothingSelected) { try BrewAction.upgrade([]).commands() }
        for name in ["--force", "", "a b", "a;b", "$(x)"] {
            #expect(throws: BrewError.badName(name)) { try BrewAction.install(BrewPackage(kind: .formula, name: name)).commands() }
        }
    }

    @Test func neverAsksOrCleansUpOnTheSide() async throws {
        let brew = try fake("env | grep ^HOMEBREW_NO")
        let lines = LineBox()
        try await brew.perform(.upgradeAll) { await lines.add($0) }
        let seen = await lines.lines
        for key in ["ASK", "AUTO_UPDATE", "AUTOREMOVE", "INSTALL_CLEANUP"] { #expect(seen.contains("HOMEBREW_NO_\(key)=1")) }
    }

    @Test func previewIsADryRun() async throws {
        let brew = try fake("echo 'Would uninstall jq'; echo 'Warning: noise' >&2")
        let preview = try await brew.preview(.uninstall(BrewPackage(kind: .formula, name: "jq")))
        #expect(preview == BrewPreview(text: "Would uninstall jq", problem: nil))
        #expect(calls() == ["uninstall --dry-run --formula jq"])
    }

    @Test func previewSaysWhyBrewRefuses() async throws {
        let brew = try fake("echo 'Error: Refusing to uninstall' >&2; echo 'because it is required by php' >&2; exit 1")
        let preview = try await brew.preview(.uninstall(BrewPackage(kind: .formula, name: "openssl@3")))
        #expect(preview.problem == "Refusing to uninstall\nbecause it is required by php")
    }

    @Test func doctorWarningsAreNotAFailure() async throws {
        let brew = try fake("echo 'Warning: something old'; exit 1")
        let fine = try await brew.perform(.doctor) { _ in }
        #expect(!fine)
        await #expect(throws: BrewError.self) { try await brew.perform(.cleanup) { _ in } }
    }

    @Test func passwordGoesToTerminal() async throws {
        let brew = try fake("echo 'sudo: a terminal is required to read the password' >&2; exit 1")
        let app = BrewPackage(kind: .cask, name: "vpn")
        await #expect(throws: BrewError.needsPassword(command: "brew install --cask vpn")) {
            try await brew.perform(.install(app)) { _ in }
        }
    }

    @Test func stopAlsoStopsWhatBrewStarted() async throws {
        let pidFile = dir.url.appendingPathComponent("child.pid")
        let brew = try fake("/bin/sleep 60 & echo $! > '\(pidFile.path)'; echo ready; wait")
        let started = Date()
        let task = Task { try await brew.perform(.upgradeAll) { _ in } }
        var child: pid_t?
        while child == nil, Date().timeIntervalSince(started) < 10 {
            try await Task.sleep(for: .milliseconds(50))
            child = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let pid = try #require(child)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 30)
        var alive = true
        for _ in 0..<40 where alive {
            alive = kill(pid, 0) == 0
            if alive { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(!alive)
    }

    @Test func knowsBothServiceNames() {
        #expect(PersistenceScanner.packageManagerLabels.contains("sh.brew."))
        #expect(PersistenceScanner.packageManagerLabels.contains("homebrew.mxcl."))
    }

    /// Only reads: SORVIK_BREW_PROBE=1 swift test --filter realHomebrewProbe
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORVIK_BREW_PROBE"] != nil))
    func realHomebrewProbe() async throws {
        let brew = try #require(Homebrew())
        let clock = ContinuousClock()
        var start = clock.now
        func lap(_ step: String) { print("  \(step): \(clock.now - start)"); start = clock.now }
        let report = try await brew.load()
        lap("load")
        let sizes = try await brew.sizes(of: report.packages)
        lap("sizes")
        print("version \(report.version ?? "?"), \(report.packages.count) packages, \(report.outdated.count) outdated, \(sizes.count) sizes")
        print("ignored:", report.packages.filter(\.isIgnored).map(\.name))
        for s in report.services { print(s.name, s.status, s.runsAsRoot ? "root" : "user", s.startsAutomatically) }
        let found = try await brew.search("ripgrep")
        lap("search")
        print("search:", found.map { "\($0.name) \($0.latestVersion ?? "-")" })
        for action in [BrewAction.upgradeAll, .cleanup, .autoremove] {
            let preview = try await brew.preview(action)
            lap(action.terminalCommand)
            print(preview.text.split(separator: "\n").count, "lines", preview.problem ?? "")
        }
    }
}

private actor LineBox {
    var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
}

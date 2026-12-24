import Foundation
import Testing
@testable import SorvikCore

/// Everything here runs fake tools in a temp folder. The real ones are only read, by the opt-in probe.
@Suite struct NodePackagesTests {
    let dir: TempDir
    var log: URL { dir.url.appendingPathComponent("calls.txt") }

    init() throws { dir = try TempDir() }

    /// A program that notes how it was called, then runs `body`.
    func fake(_ path: String, _ body: String) throws {
        let script = try dir.write(path, """
        #!/bin/bash
        echo "\(path) $*" >> '\(log.path)'
        echo "${PATH%%:*}|$PWD|$COREPACK_ENABLE_NETWORK" >> '\(dir.url.path)/env.txt'
        \(body)

        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    func fakeNpm(_ folder: String, root: String, version: String = "11.20.0", extra: String = "") throws {
        try fake("\(folder)/node", "echo v26.13.0")
        try fake("\(folder)/npm", """
        case "$*" in
          --version) echo \(version);;
          "root -g") echo '\(dir.url.path)/\(root)';;
          "config get cache") echo '\(dir.url.path)/cache';;
          \(extra)
        esac
        """)
    }

    func manager(_ folders: String...) -> NodePackages {
        NodePackages(home: dir.url, folders: folders.map { dir.url.appendingPathComponent($0) }, environment: [:])
    }

    func calls() -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func tool(_ kind: NodeToolKind = .npm, version: String = "11.0.0", canWrite: Bool = true) -> NodeTool {
        NodeTool(kind: kind, executable: dir.url.appendingPathComponent("bin/\(kind.rawValue)"), version: version, nodeVersion: "26.0.0",
                 root: dir.url.appendingPathComponent("root-\(kind.rawValue)"), cache: nil, canWrite: canWrite)
    }

    // MARK: Reading

    @Test func readsNpmPackagesFromTheFolder() async throws {
        try fakeNpm("bin", root: "lib/node_modules")
        try dir.write("lib/node_modules/eslint/package.json", #"{"name":"eslint","version":"9.30.1","description":"Linter","bin":{"eslint":"x"}}"#)
        try dir.write("lib/node_modules/@tauri-apps/cli/package.json", #"{"name":"@tauri-apps/cli","version":"2.5.0","bin":"x"}"#)
        try dir.write("lib/node_modules/npm/package.json", #"{"name":"npm","version":"11.20.0"}"#)
        try dir.write("lib/node_modules/alias/package.json", #"{"name":"other","version":"1.0.0"}"#)
        try dir.write("lib/node_modules/.hidden/package.json", "{}")
        try dir.write("project/package.json", #"{"name":"mine","version":"0.1.0"}"#)
        try FileManager.default.createSymbolicLink(at: dir.url.appendingPathComponent("lib/node_modules/mine"),
                                                   withDestinationURL: dir.url.appendingPathComponent("project"))
        try dir.write("cache/_cacache/x", "x")

        let report = try await manager("bin").load()
        let packages = Dictionary(uniqueKeysWithValues: report.packages.map { ($0.name, $0) })
        #expect(Set(packages.keys) == ["eslint", "@tauri-apps/cli", "npm", "alias", "mine"])
        #expect(packages["eslint"]?.summary == "Linter")
        #expect(packages["@tauri-apps/cli"]?.commands == ["cli"])
        #expect(packages["npm"]?.canUpdate == false)
        #expect(packages["alias"]?.isCustom == true)
        #expect(packages["mine"]?.isLinked == true)
        #expect(report.installs.map(\.version) == ["26.13.0"])
        #expect(report.caches.map(\.path) == [dir.url.path + "/cache/_cacache"])
        #expect(report.notes.isEmpty)
    }

    @Test func npmsSharingAFolderAreListedOnce() async throws {
        try fakeNpm("a", root: "lib/node_modules")
        try fakeNpm("b", root: "lib/node_modules")
        try fakeNpm("c", root: "other/node_modules")
        for root in ["lib", "other"] { try dir.write("\(root)/node_modules/jest/package.json", #"{"name":"jest","version":"1.0.0"}"#) }
        let report = try await manager("a", "b", "c").load()
        #expect(report.installs.count == 3)
        #expect(report.tools.map(\.executable.path) == [dir.url.path + "/a/npm", dir.url.path + "/c/npm"])
        #expect(report.packages.count == 2)
        #expect(report.otherCopies(of: report.packages[0]).count == 1)
    }

    @Test func eachToolRunsWithItsOwnNodeInAnEmptyFolder() async throws {
        try fakeNpm("a", root: "one")
        try fakeNpm("b", root: "two")
        let node = manager("a", "b")
        _ = try await node.load()
        let lines = try String(contentsOf: dir.url.appendingPathComponent("env.txt"), encoding: .utf8).split(separator: "\n")
        let folders = Set(lines.map { $0.split(separator: "|")[0] })
        #expect(folders == [Substring(dir.url.path + "/a"), Substring(dir.url.path + "/b")])
        #expect(lines.allSatisfy { $0.contains("/Sorvik-node|0") })
    }

    @Test func readsYarnAndPnpm() async throws {
        try fake("bin/node", "echo v22.0.0")
        try fake("bin/yarn", """
        case "$*" in
          --version) echo 1.22.22;;
          "global dir") echo '\(dir.url.path)/yarn';;
          outdated*) echo '{"type":"info","data":"x"}'
            echo '{"type":"table","data":{"head":["Package","Current","Wanted","Latest"],"body":[["f7","8.0.4","8.0.4","9.0.2"]]}}'; exit 1;;
        esac
        """)
        try dir.write("yarn/package.json", #"{"dependencies":{"f7":"^8.0.4","forked":"git+https://example.com/x.git"}}"#)
        try dir.write("yarn/node_modules/f7/package.json", #"{"name":"f7","version":"8.0.4"}"#)
        try dir.write("yarn/node_modules/forked/package.json", #"{"name":"forked","version":"1.0.0"}"#)
        try dir.write("yarn/node_modules/helper/package.json", #"{"name":"helper","version":"1.0.0"}"#)
        try fake("bin/pnpm", """
        case "$*" in
          --version) echo 11.1.0;;
          "root -g") echo '\(dir.url.path)/pnpm';;
          ls*) echo '[{"dependencies":{"tsx":{"version":"4.0.0"}}},{"dependencies":{"local":{"version":"link:../x"}}}]';;
          outdated*) echo '{"tsx":{"current":"4.0.0","latest":"4.1.0"}}'; exit 1;;
        esac
        """)
        let node = manager("bin")
        let report = try await node.load()
        #expect(report.packages.map(\.name) == ["f7", "forked", "local", "tsx"])
        #expect(report.packages.filter(\.canUpdate).map(\.name) == ["f7", "tsx"])
        let updates = await node.updates(for: report)
        #expect(Set(updates.versions.values) == ["9.0.2", "4.1.0"])
        #expect(updates.problems.isEmpty)
    }

    @Test func pnpmWithoutPackagesIsNotAskedForUpdates() async throws {
        try fake("bin/pnpm", """
        case "$*" in
          --version) echo 9.14.4;;
          "root -g") echo '\(dir.url.path)/pnpm';;
          ls*) echo '[{"path":"x","private":false}]';;
          *) exit 1;;
        esac
        """)
        let node = manager("bin")
        let updates = await node.updates(for: try await node.load())
        #expect(updates == NodeUpdates())
        #expect(!calls().contains { $0.contains("outdated") })
    }

    @Test func newYarnAndBrokenToolsBecomeNotes() async throws {
        try fakeNpm("bin", root: "lib")
        try fake("bin/yarn", "echo 4.1.0")
        try fake("bin/pnpm", "echo ' ERROR  no network' >&2; exit 1")
        let report = try await manager("bin").load()
        #expect(report.tools.map(\.kind) == [.npm])
        #expect(report.notes.count == 2)
        #expect(report.notes.contains { $0.contains("no global packages") })
        #expect(report.notes.contains { $0.contains("no network") })
    }

    @Test func updatesAreOnlyNewerVersions() async throws {
        try fakeNpm("bin", root: "lib", extra: """
        "outdated -g --json") echo '{"a":{"latest":"2.0.0"},"beta":{"latest":"1.0.0"},"npm":{"latest":"12.0.0"},"twice":[{"latest":"3.0.0"}]}'; exit 1;;
        """)
        for (name, version) in [("a", "1.0.0"), ("beta", "2.0.0-beta.1"), ("npm", "11.0.0"), ("twice", "1.0.0")] {
            try dir.write("lib/\(name)/package.json", #"{"name":"\#(name)","version":"\#(version)"}"#)
        }
        let node = manager("bin")
        let report = try await node.load()
        let updates = await node.updates(for: report)
        let names = Set(report.packages.filter { updates.versions[$0.id] != nil }.map(\.name))
        #expect(names == ["a", "twice"])
    }

    @Test func offlineUpdateCheckKeepsTheList() async throws {
        try fakeNpm("bin", root: "lib", extra: """
        "outdated -g --json") echo '{"error":{"code":"ENOTFOUND","summary":"x"}}'; echo 'npm error code ENOTFOUND' >&2; echo 'npm error network request failed' >&2; exit 1;;
        """)
        try dir.write("lib/a/package.json", #"{"name":"a","version":"1.0.0"}"#)
        let node = manager("bin")
        let report = try await node.load()
        #expect(report.packages.count == 1)
        let updates = await node.updates(for: report)
        #expect(updates.versions.isEmpty)
        #expect(updates.problems == ["npm: network request failed"])
    }

    @Test func searchPutsTheExactNameFirst() async throws {
        try fakeNpm("bin", root: "lib", extra: """
        search*) echo '[{"name":"eslint-x","version":"1.0.0"},{"name":"x","version":"2.0.0","date":"2026-12-14T03:00:08.820Z","publisher":{"username":"me"}}]';;
        """)
        let node = manager("bin")
        let tools = try await node.load().tools
        let found = try await node.search(" x ", with: tools)
        #expect(found.map(\.name) == ["x", "eslint-x"])
        #expect(found[0].publisher == "me")
        #expect(found[0].date != nil)
        await #expect(throws: NodeError.badName("--global")) { try await node.search("--global", with: tools) }
        await #expect(throws: NodeError.noNpm) { try await node.search("x", with: []) }
    }

    // MARK: Changing

    @Test func onlyRegistryNamesAreAllowed() {
        for good in ["eslint", "@tauri-apps/cli", "JSONStream", "socket.io", "_x"] { #expect(NodeAction.isValid(good), "\(good)") }
        for bad in ["user/repo", "-g", "--force", "", "../x", "./x", "a@1", "npm:x", "https://x.com/a.tgz", "a b", "@a", "@a/b/c", "/tmp/x", ".x"] {
            #expect(!NodeAction.isValid(bad), "\(bad)")
        }
    }

    @Test func commandsPerTool() throws {
        let npm = tool(), yarn = tool(.yarn), pnpm = tool(.pnpm)
        #expect(try NodeAction.install("a", npm).commands().map(\.text) == ["npm install -g a@latest"])
        #expect(try NodeAction.install("a", yarn).commands().map(\.text) == ["yarn global add a@latest"])
        #expect(try NodeAction.install("a", pnpm).commands().map(\.text) == ["pnpm add -g a@latest"])
        #expect(try NodeAction.uninstall(NodePackage(name: "a", version: "1", tool: yarn)).commands().map(\.text) == ["yarn global remove a"])
        #expect(try NodeAction.uninstall(NodePackage(name: "a", version: "1", tool: pnpm)).commands().map(\.text) == ["pnpm remove -g a"])
        let some = [NodePackage(name: "a", version: "1", tool: npm), NodePackage(name: "b", version: "1", tool: yarn), NodePackage(name: "c", version: "1", tool: npm)]
        #expect(try NodeAction.update(some).commands().map(\.text) == ["npm install -g a@latest c@latest", "yarn global add b@latest"])
        #expect(try NodeAction.cleanCache(pnpm).commands().map(\.text) == ["pnpm store prune"])
    }

    @Test func refusesNodesOwnPartsAndEmptyLists() throws {
        for name in ["npm", "corepack"] {
            let package = NodePackage(name: name, version: "1.0.0", tool: tool())
            #expect(throws: NodeError.partOfNode(name)) { try NodeAction.uninstall(package).commands() }
            #expect(throws: NodeError.partOfNode(name)) { try NodeAction.update([package]).commands() }
        }
        #expect(throws: NodeError.nothingSelected) { try NodeAction.update([]).commands() }
        var custom = NodePackage(name: "x", version: "1.0.0", tool: tool())
        custom.isCustom = true
        #expect(throws: NodeError.cantUpdate("x")) { try NodeAction.update([custom]).commands() }
    }

    @Test func previewIsADryRunWithTheMainChangeFirst() async throws {
        try fakeNpm("bin", root: "lib", extra: """
        "install -g eslint@latest --dry-run") printf 'add new 1.0.0\\nchange same 1.0.0 => 1.0.0\\nchange eslint 9.0.0 => 10.0.0\\nremove old 1.0.0\\n\\nchanged 3 packages in 1s\\n'; echo 'npm warn EBADENGINE Unsupported engine' >&2;;
        "install -g gone@latest --dry-run") echo 'npm error code E404' >&2; echo 'npm error 404 Not Found' >&2; exit 1;;
        """)
        let node = manager("bin")
        let npm = try #require(try await node.load().tools.first)
        let preview = try await node.preview(.install("eslint", npm))
        #expect(preview.changes == ["change eslint 9.0.0 → 10.0.0", "add new 1.0.0", "remove old 1.0.0"])
        #expect(preview.notes.count == 1)
        #expect(preview.problem == nil)
        #expect(preview.terminalCommand == nil)
        #expect(try await node.preview(.install("gone", npm)).problem == "404 Not Found")
        #expect(calls().filter { $0.contains("install") }.allSatisfy { $0.contains("--dry-run") })
    }

    @Test func yarnAndCachePreviewsRunNothing() async throws {
        let node = manager("bin")
        #expect(try await node.preview(.install("a", tool(.yarn))).commands == ["yarn global add a@latest"])
        _ = try await node.preview(.cleanCache(tool()))
        #expect(calls().isEmpty)
    }

    @Test func foldersOfRootGoToTerminal() async throws {
        let locked = tool(.yarn, canWrite: false)
        let preview = try await manager("bin").preview(.install("a", locked))
        #expect(preview.terminalCommand == "sudo env PATH=\"\(dir.url.path)/bin:$PATH\" yarn global add a@latest")
        #expect(!NodePackages.canWrite("/System/nope/node_modules"))
        #expect(NodePackages.canWrite(dir.url.path + "/new/node_modules"))
    }

    @Test func lockedCommandFolderNeedsThePassword() async throws {
        try fake("bin/yarn", """
        case "$*" in
          --version) echo 1.22.22;;
          "global dir") echo '\(dir.url.path)/yarn';;
          "global bin") echo /System/bin;;
        esac
        """)
        try fakeNpm("bin", root: "lib/node_modules")
        let tools = try await manager("bin").load().tools
        #expect(tools.first { $0.kind == .yarn }?.canWrite == false)
        #expect(tools.first { $0.kind == .npm }?.canWrite == true)
    }

    @Test func performRunsTheCommandAndReportsErrors() async throws {
        try fakeNpm("bin", root: "lib", extra: """
        "install -g ok@latest") echo 'added 1 package';;
        *) echo 'npm error code EEXIST' >&2; echo 'npm error File exists: /x/bin/f7' >&2; echo 'npm error A complete log of this run can be found in: /x' >&2; exit 1;;
        """)
        let node = manager("bin")
        let npm = try #require(try await node.load().tools.first)
        let lines = NodeLines()
        try await node.perform(.install("ok", npm)) { await lines.add($0) }
        #expect(await lines.all == ["added 1 package"])
        await #expect(throws: NodeError.failed("File exists: /x/bin/f7")) { try await node.perform(.install("bad", npm)) { _ in } }
    }

    @Test func comparesVersions() {
        #expect(Semver.isNewer("10.0.0", than: "9.9.9"))
        #expect(Semver.isNewer("1.0.0", than: "1.0.0-rc.1"))
        #expect(Semver.isNewer("1.0.0-rc.10", than: "1.0.0-rc.9"))
        #expect(!Semver.isNewer("1.0.0", than: "1.0.0"))
        #expect(!Semver.isNewer("1.0.0-rc.1", than: "1.0.0"))
        #expect(!Semver.isNewer("git", than: "1.0.0"))
        #expect(Semver.isBigJump(from: "9.0.0", to: "10.0.0"))
        #expect(Semver.isBigJump(from: "0.1.0", to: "0.2.0"))
        #expect(!Semver.isBigJump(from: "2.5.0", to: "2.13.1"))
    }

    /// Only reads: SORVIK_NODE_PROBE=1 swift test --filter realNodeProbe
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORVIK_NODE_PROBE"] != nil))
    func realNodeProbe() async throws {
        // like the app started from Finder
        let node = NodePackages(home: AppPaths.home, folders: NodePackages.usualFolders(home: AppPaths.home), environment: ["TMPDIR": NSTemporaryDirectory()])
        let clock = ContinuousClock()
        var start = clock.now
        func lap(_ step: String) { print("  \(step): \(clock.now - start)"); start = clock.now }
        let report = try await node.load()
        lap("load")
        for i in report.installs { print("node", i.version, i.path) }
        for t in report.tools { print(t.kind, t.version, "node", t.nodeVersion ?? "?", t.root.path, t.cache?.path ?? "-", t.canWrite) }
        let updates = await node.updates(for: report)
        lap("updates")
        for p in report.packages { print(" ", p.tool.kind, p.name, p.version, updates.versions[p.id] ?? "-", p.canUpdate, report.otherCopies(of: p).count) }
        print("notes", report.notes, updates.problems)
        let sizes = try await node.sizes(of: report)
        lap("sizes")
        print(sizes.count, "sizes; caches", report.caches.map { "\($0.path) \(sizes[$0.path] ?? -1)" })
        print("search", try await node.search("prettier", with: report.tools).prefix(3).map { "\($0.name) \($0.version) \($0.publisher ?? "") \($0.date.map(String.init(describing:)) ?? "no date")" })
        lap("search")
        for package in report.packages where updates.versions[package.id] != nil {
            let preview = try await node.preview(.update([package]))
            print(package.name, preview.changes.count, preview.changes.first ?? "-", preview.notes, preview.problem ?? "")
        }
        lap("previews")
    }
}

private actor NodeLines {
    var all: [String] = []
    func add(_ line: String) { all.append(line) }
}

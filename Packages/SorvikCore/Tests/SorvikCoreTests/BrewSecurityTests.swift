import Foundation
import Testing
@testable import SorvikCore

/// Uses a fake `brew`, so nothing goes online.
@Suite struct BrewSecurityTests {
    let dir: TempDir

    init() throws { dir = try TempDir() }

    func fake(_ body: String) throws -> Homebrew {
        let script = try dir.write("bin/brew", "#!/bin/bash\necho \"$*\" >> '\(dir.url.path)/calls.txt'\n\(body)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Homebrew(brew: script)
    }

    static let json = """
    {"findings":[
      {"formula":"mkcert","version":"1.4.4","vulnerabilities":[
        {"id":"CVE-2026-1","severity":"UNKNOWN","summary":null,"aliases":[],"fixed_versions":[]}],"patched":[]},
      {"formula":"openssl@4","version":"4.1.1","vulnerabilities":[
        {"id":"CVE-2026-2","severity":"LOW","summary":"Small","fixed_versions":["8fd92fd0e4a3c35ba9f7de57e25de08c155c82f1"]},
        {"id":"CVE-2026-3","severity":"CRITICAL","summary":"Big","fixed_versions":["9b7ca3b71d3e","4.1.2"]}],
       "patched":[{"id":"CVE-2026-4","severity":"HIGH","summary":"Done","fixed_versions":[]}]},
      {"formula":"libssh2","version":"1.11.1","vulnerabilities":[],"patched":[{"id":"CVE-2026-5","severity":"HIGH"}]}],
     "skipped_formulae":["sqlite"],"checked":175,"complete":false,"outdated_without_sbom":["curl"],
     "unscanned_formulae":{"mongosh":"untrusted_tap","odd":"resolution_error"}}
    """

    @Test func exitCodeOneWithFindingsIsNotAFailure() async throws {
        try dir.write("out.json", Self.json)
        let brew = try fake("cat '\(dir.url.path)/out.json'; echo 'Warning: 1 installed keg not scanned' >&2; exit 1")
        let report = try await brew.checkSecurity()
        #expect(try String(contentsOf: dir.url.appendingPathComponent("calls.txt"), encoding: .utf8) == "vulns --json\n")
        #expect(report.affected.map(\.name) == ["openssl@4", "mkcert"])
        #expect(report.affected[0].open.map(\.id) == ["CVE-2026-3", "CVE-2026-2"])
        #expect(report.affected[0].worst == .critical)
        #expect(report.affected[1].open[0].severity == .notRated)
        #expect(report.affected[1].open[0].summary == nil)
        #expect(report.issueCount == 3)
        #expect(report.patched.map(\.name) == ["libssh2", "openssl@4"])
        #expect(report.checked == 175)
        #expect(!report.isComplete)
        #expect(report.guessed == ["curl"])
        #expect(report.unchecked == [BrewUnchecked(name: "mongosh", reason: .untrustedTap),
                                     BrewUnchecked(name: "odd", reason: .unreadable),
                                     BrewUnchecked(name: "sqlite", reason: .noSource)])
    }

    @Test func commitsAreNotShownAsVersions() {
        #expect(BrewIssue.fix(from: ["8fd92fd0e4a3c35ba9f7de57e25de08c155c82f1", "9b7ca3b71d3e"]) == .inSource)
        #expect(BrewIssue.fix(from: ["9b7ca3b71d3e", "4.1.2"]) == .released(["4.1.2"]))
        #expect(BrewIssue.fix(from: ["20240101"]) == .released(["20240101"]))
        #expect(BrewIssue.fix(from: []) == .none)
    }

    @Test func comparesOnlyPlainVersions() {
        func issue(_ fixes: String...) -> BrewIssue {
            BrewIssue(id: "CVE-1", severity: .high, summary: nil, fix: BrewIssue.fix(from: fixes))
        }
        #expect(issue("1.10.0").isFixNewer(than: "1.9.3_1"))
        #expect(!issue("v1.10").isFixNewer(than: "1.10.0"))
        #expect(!issue("1.2", "2.4").isFixNewer(than: "1.1"))
        #expect(!issue("openssl-4.1.2").isFixNewer(than: "4.1.1"))
        #expect(!issue("1.2").isFixNewer(than: nil))
        #expect(!issue().isFixNewer(than: "1.0"))
    }

    @Test func onlyACompleteCheckIsComplete() throws {
        let clean = #"{"findings":[],"skipped_formulae":[],"checked":3,"complete":true,"outdated_without_sbom":[],"unscanned_formulae":{}}"#
        #expect(try #require(Homebrew.parseSecurity(clean)).isComplete)
        #expect(try #require(Homebrew.parseSecurity(#"{"findings":[],"checked":3}"#)).isComplete == false)
        let skipped = #"{"findings":[],"skipped_formulae":["x"],"checked":3,"complete":true}"#
        #expect(try #require(Homebrew.parseSecurity(skipped)).isComplete == false)
        #expect(Homebrew.parseSecurity("{}") == nil)
        #expect(Homebrew.parseSecurity("") == nil)
    }

    @Test func saysWhyItFailed() async throws {
        let offline = try fake("echo 'Error: OSV API request to https://api.osv.dev/v1/querybatch failed (curl exit 6): ' >&2; exit 1")
        await #expect(throws: BrewError.failed("OSV.dev didn't answer. Check your internet connection and try again.")) {
            try await offline.checkSecurity()
        }
        let broken = try fake("echo 'Error: broken tap' >&2; exit 1")
        await #expect(throws: BrewError.failed("broken tap")) { try await broken.checkSecurity() }
        let old = try fake("echo 'Error: Unknown command: brew vulns' >&2; exit 1")
        await #expect(throws: BrewError.failed("Your Homebrew is too old for this check. Use Check for Updates, then try again.")) {
            try await old.checkSecurity()
        }
    }

    @Test func linksOnlyPlainIds() {
        func link(_ id: String) -> String? { BrewIssue(id: id, severity: .low, summary: nil, fix: .none).link?.absoluteString }
        #expect(link("CVE-2026-1") == "https://osv.dev/vulnerability/CVE-2026-1")
        #expect(link("../x?y") == nil)
    }

    /// Reads saved output of `brew vulns --json`: SORVIK_VULNS_FILE=<file> swift test --filter savedOutput
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORVIK_VULNS_FILE"] != nil))
    func savedOutput() throws {
        let path = try #require(ProcessInfo.processInfo.environment["SORVIK_VULNS_FILE"])
        let report = try #require(Homebrew.parseSecurity(try String(contentsOfFile: path, encoding: .utf8)))
        print("affected \(report.affected.count), issues \(report.issueCount), patched \(report.patched.count), checked \(report.checked), unchecked \(report.unchecked.count), complete \(report.isComplete)")
        for f in report.affected { print(f.name, f.worst, f.open.count, f.open[0].id, f.open[0].fix) }
    }
}

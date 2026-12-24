import Foundation

// Looks up known security problems in installed packages with `brew vulns`, which asks OSV.dev.

public enum BrewSeverity: Int, Sendable, Comparable {
    /// OSV.dev often has no rating yet. That doesn't mean it's harmless.
    case notRated, low, medium, high, critical

    init(_ text: String?) {
        self = switch text?.lowercased() {
        case "critical": .critical
        case "high": .high
        case "medium", "moderate": .medium
        case "low": .low
        default: .notRated
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct BrewIssue: Identifiable, Sendable, Hashable {
    public enum Fix: Sendable, Hashable {
        case released([String])
        /// Only commits are listed, so the version with the fix isn't known.
        case inSource
        case none
    }

    /// Usually a CVE number.
    public let id: String
    public let severity: BrewSeverity
    public let summary: String?
    public let fix: Fix

    public var link: URL? {
        guard id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._:\-]*/) != nil else { return nil }
        return URL(string: "https://osv.dev/vulnerability/\(id)")
    }

    /// True when `version` is older than the fix. Only said when there is one plain version number to
    /// compare with: several fixes usually mean several release branches.
    public func isFixNewer(than version: String?) -> Bool {
        guard case .released(let fixes) = fix, fixes.count == 1, let fixed = Self.numbers(fixes[0]),
              let have = version.flatMap(Self.numbers) else { return false }
        for i in 0..<max(fixed.count, have.count) {
            let a = i < have.count ? have[i] : 0, b = i < fixed.count ? fixed[i] : 0
            if a != b { return a < b }
        }
        return false
    }

    /// "v1.8.2_1" is 1, 8, 2. Nil for anything that isn't just numbers.
    private static func numbers(_ version: String) -> [Int]? {
        guard let match = version.wholeMatch(of: /v?(\d+(?:\.\d+)*)(?:_\d+)?/) else { return nil }
        let parts = match.1.split(separator: ".")
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == parts.count ? numbers : nil
    }

    static func fix(from versions: [String]) -> Fix {
        let releases = versions.filter { !isCommit($0) }
        if !releases.isEmpty { return .released(releases) }
        return versions.isEmpty ? .none : .inSource
    }

    /// All-digit values shorter than a full hash are more likely dates used as versions, like 20240101.
    static func isCommit(_ text: String) -> Bool {
        guard text.wholeMatch(of: /[0-9a-fA-F]{7,64}/) != nil else { return false }
        return text.count >= 40 || text.contains(where: \.isLetter)
    }
}

public struct BrewFinding: Identifiable, Sendable, Hashable {
    /// Full name, as in `BrewPackage.fullName`.
    public let name: String
    public let version: String?
    /// Worst first.
    public let open: [BrewIssue]
    /// Homebrew already fixed these in its own build.
    public let patched: [BrewIssue]

    public var id: String { name }
    public var worst: BrewSeverity { open.map(\.severity).max() ?? .notRated }
}

public struct BrewUnchecked: Identifiable, Sendable, Hashable {
    public enum Reason: Sendable { case noSource, untrustedTap, unreadable }

    public let name: String
    public let reason: Reason

    public var id: String { name }
}

public struct BrewSecurityReport: Sendable {
    /// Packages with open problems, worst first.
    public let affected: [BrewFinding]
    /// Packages with problems Homebrew has patched.
    public let patched: [BrewFinding]
    public let checked: Int
    public let unchecked: [BrewUnchecked]
    /// Looked up by the newest version, because the installed one couldn't be told.
    public let guessed: [String]
    /// False when brew couldn't check everything. Never call that "all clear".
    public let isComplete: Bool

    public var issueCount: Int { affected.reduce(0) { $0 + $1.open.count } }
}

extension Homebrew {
    /// Goes online: sends package source addresses and versions to OSV.dev. Changes nothing.
    public func checkSecurity() async throws -> BrewSecurityReport {
        let result = try await read(["vulns", "--json"])
        // brew exits with 1 when it finds something or skips a package, so only the output counts
        if let report = Self.parseSecurity(result.stdout) { return report }
        let why = Self.errorText(result)
        if why.localizedCaseInsensitiveContains("unknown command") {
            throw BrewError.failed("Your Homebrew is too old for this check. Use Check for Updates, then try again.")
        }
        if why.contains("OSV API") {
            FileLogger.shared.info("Homebrew security: \(why)")
            throw BrewError.failed("OSV.dev didn't answer. Check your internet connection and try again.")
        }
        throw BrewError.failed(why)
    }

    static func parseSecurity(_ json: String) -> BrewSecurityReport? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let list = root["findings"] as? [[String: Any]] else { return nil }
        let findings = list.compactMap { entry -> BrewFinding? in
            guard let name = entry["formula"] as? String else { return nil }
            return BrewFinding(name: name, version: entry["version"] as? String,
                               open: issues(entry["vulnerabilities"]), patched: issues(entry["patched"]))
        }
        let skipped = (root["skipped_formulae"] as? [String] ?? []).map { BrewUnchecked(name: $0, reason: .noSource) }
        let unscanned = (root["unscanned_formulae"] as? [String: String] ?? [:]).map {
            BrewUnchecked(name: $0.key, reason: $0.value == "untrusted_tap" ? .untrustedTap : .unreadable)
        }
        let unchecked = skipped + unscanned
        let guessed = root["outdated_without_sbom"] as? [String] ?? []
        let byName: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        return BrewSecurityReport(
            affected: findings.filter { !$0.open.isEmpty }.sorted {
                $0.worst != $1.worst ? $0.worst > $1.worst : byName($0.name, $1.name)
            },
            patched: findings.filter { !$0.patched.isEmpty }.sorted { byName($0.name, $1.name) },
            checked: root["checked"] as? Int ?? 0,
            unchecked: unchecked.sorted { byName($0.name, $1.name) },
            guessed: guessed.sorted(by: byName),
            isComplete: root["complete"] as? Bool == true && unchecked.isEmpty && guessed.isEmpty && findings.count == list.count)
    }

    private static func issues(_ value: Any?) -> [BrewIssue] {
        var seen: Set<String> = []
        return (value as? [[String: Any]] ?? []).compactMap { entry -> BrewIssue? in
            guard let id = entry["id"] as? String, seen.insert(id).inserted else { return nil }
            return BrewIssue(id: id, severity: BrewSeverity(entry["severity"] as? String), summary: entry["summary"] as? String,
                             fix: BrewIssue.fix(from: entry["fixed_versions"] as? [String] ?? []))
        }
        .sorted { $0.severity != $1.severity ? $0.severity > $1.severity : $0.id.localizedStandardCompare($1.id) == .orderedDescending }
    }
}

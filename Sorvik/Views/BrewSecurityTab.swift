import SorvikCore
import SwiftUI

/// Known security problems in Homebrew packages, looked up only when the user clicks.
struct BrewSecurityTab: View {
    let model: HomebrewModel

    private static let privacy = "This goes online. Homebrew sends each package's source address and version to OSV.dev, and may ask GitHub or the project's site about fixes."

    var body: some View {
        if model.isCheckingSecurity {
            VStack(spacing: 0) {
                SectionEmptyState(symbol: "shield.lefthalf.filled", color: .orange, title: "Checking packages…",
                                  message: "This can take a minute or more.", isBusy: true)
                Button("Stop") { model.stopSecurityCheck() }.buttonStyle(.glass).padding(.bottom, 24)
            }
        } else if let report = model.security {
            results(report)
        } else if let problem = model.securityProblem {
            SectionEmptyState(symbol: "exclamationmark.triangle.fill", color: .orange, title: "The check didn't work", message: problem,
                              buttonTitle: "Try Again", action: { model.checkSecurity() })
        } else {
            SectionEmptyState(symbol: "shield.lefthalf.filled", color: .orange, title: "Check for known security problems",
                              message: Self.privacy, buttonTitle: "Check Now", action: { model.checkSecurity() })
        }
    }

    private func results(_ report: BrewSecurityReport) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(report)).font(.callout.weight(.semibold))
                    Text(subtitle(report)).font(.caption).foregroundStyle(.secondary)
                    if let problem = model.securityProblem {
                        Label("The new check didn't work, so these are the older results. \(problem)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1...3)
                            .help(problem)
                    }
                    if model.isSecurityOutdated {
                        Label("Packages changed since this check. Check again.", systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Check Again") { model.checkSecurity() }.buttonStyle(.glass).help(Self.privacy)
            }
            .padding([.horizontal, .bottom], 12)
            List {
                if !report.affected.isEmpty {
                    Section("Reported problems") {
                        ForEach(report.affected) { AffectedRow(finding: $0, isGuess: report.guessed.contains($0.name), model: model) }
                    }
                }
                if !report.patched.isEmpty {
                    Section {
                        DisclosureGroup("Already fixed by Homebrew (\(report.patched.reduce(0) { $0 + $1.patched.count }))") {
                            ForEach(report.patched) { finding in
                                LabeledContent(finding.name) {
                                    Text(finding.patched.map(\.id).joined(separator: ", ")).textSelection(.enabled)
                                }
                                .font(.callout)
                            }
                        }
                    }
                }
                Section {
                    if !report.unchecked.isEmpty {
                        DisclosureGroup("Not checked (\(report.unchecked.count))") {
                            ForEach(report.unchecked) { item in
                                LabeledContent(item.name, value: text(item.reason)).font(.callout)
                            }
                        }
                    }
                    if !report.guessed.isEmpty {
                        DisclosureGroup("Installed version unknown (\(report.guessed.count))") {
                            Text("Homebrew checked the newest version of these instead: \(report.guessed.joined(separator: ", ")). Update them to get a true result.")
                                .font(.callout)
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            SectionFootnote(text: "Apps aren't checked, only command-line tools. New problems turn up all the time, so finding nothing doesn't prove a package is safe.")
        }
    }

    private func title(_ report: BrewSecurityReport) -> String {
        if !report.affected.isEmpty {
            let packages = report.affected.count == 1 ? "1 package" : "\(report.affected.count) packages"
            return report.issueCount == 1 ? "1 reported problem in 1 package" : "\(report.issueCount) reported problems in \(packages)"
        }
        if report.checked == 0 { return "No package could be checked" }
        return report.isComplete ? "No known problems found" : "No known problems in the packages that could be checked"
    }

    private func subtitle(_ report: BrewSecurityReport) -> String {
        var text = "\(report.checked) checked"
        if !report.unchecked.isEmpty { text += ", \(report.unchecked.count) not checked" }
        if let date = model.securityDate { text += " · \(date.formatted(date: .abbreviated, time: .shortened))" }
        return text
    }

    private func text(_ reason: BrewUnchecked.Reason) -> String {
        switch reason {
        case .noSource: "No source address the check can use"
        case .untrustedTap: "Its tap isn't trusted"
        case .unreadable: "Homebrew couldn't read it"
        }
    }
}

private struct AffectedRow: View {
    let finding: BrewFinding
    let isGuess: Bool
    let model: HomebrewModel

    private var package: BrewPackage? { model.package(for: finding) }

    private var canUpdate: Bool {
        guard let package else { return false }
        return package.isOutdated && !package.isPinned && !package.isIgnored
    }

    private var status: String {
        guard let package else { return "No longer installed, or its name changed." }
        guard package.isOutdated, let latest = package.latestVersion else { return "No newer version in your package list. Check for Updates gets the newest one." }
        if package.isPinned { return "\(latest) is out, but you hold this version." }
        let left = finding.open.filter { $0.isFixNewer(than: latest) }.count
        if left == finding.open.count { return "\(latest) is out, but it's older than the fix." }
        if left > 0 { return "\(latest) is out, but it's too old to fix \(left) of these." }
        return "\(latest) is out. It may not fix everything, so check again after."
    }

    var body: some View {
        DisclosureGroup {
            if isGuess {
                Text("This is for the newest version. Homebrew can't tell which one you have.").font(.caption).foregroundStyle(.orange)
            }
            ForEach(finding.open) { IssueRow(issue: $0) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(finding.name).font(.body.weight(.medium))
                        if let version = finding.version { Text(version).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                        BrewSeverityBadge(severity: finding.worst)
                    }
                    Text((finding.open.count == 1 ? "1 problem. " : "\(finding.open.count) problems. ") + status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if canUpdate, let package {
                    Button("Update…") { model.ask(.upgrade([package])) }
                        .buttonStyle(.glass)
                        .disabled(model.running != nil)
                }
            }
            .padding(.vertical, 3)
        }
    }
}

private struct IssueRow: View {
    let issue: BrewIssue

    private var fix: String {
        switch issue.fix {
        case .released(let versions): "Fixed in \(versions.joined(separator: ", "))"
        case .inSource: "Fixed in the source code, but the version isn't listed. Yours may already have the fix."
        case .none: "No fix listed yet"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(issue.id).font(.callout.weight(.medium)).textSelection(.enabled)
                    BrewSeverityBadge(severity: issue.severity)
                }
                Text(issue.summary ?? "No description yet").font(.callout).textSelection(.enabled)
                Text(fix).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let link = issue.link {
                Link("Details", destination: link).font(.callout).help("Opens osv.dev in your browser")
            }
        }
        .padding(.vertical, 3)
    }
}

private struct BrewSeverityBadge: View {
    let severity: BrewSeverity

    var body: some View {
        switch severity {
        case .critical: TextBadge(text: "critical", color: .red)
        case .high: TextBadge(text: "high", color: .red)
        case .medium: TextBadge(text: "medium", color: .orange)
        case .low: TextBadge(text: "low", color: .yellow)
        case .notRated: TextBadge(text: "not rated", color: .gray).help("Nobody has rated this one yet. It can still be serious.")
        }
    }
}

import AppKit
import SwiftUI

/// How a package tool (brew, npm…) ended.
struct ToolResult {
    enum Kind { case ok, note, failed }
    let kind: Kind
    let text: String
    /// Set when the user has to run it in Terminal.
    var command: String?
}

@MainActor
enum TerminalHelp {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Copies the command and opens Terminal, so the user pastes and runs it themselves.
    static func copyAndOpen(_ command: String) {
        copy(command)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
    }
}

/// Shows what a package tool is doing, its output, and how it ended. Hidden when there is nothing to show.
struct ToolActivityCard: View {
    let runningTitle: String?
    let result: ToolResult?
    let output: [String]
    let stop: () -> Void
    let done: () -> Void
    let openTerminal: (String) -> Void

    private var color: Color {
        switch result?.kind {
        case .ok: .green
        case .note: .blue
        case .failed: .orange
        case nil: .secondary
        }
    }

    var body: some View {
        if runningTitle != nil || result != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if let runningTitle {
                        ProgressView().controlSize(.small)
                        Text(runningTitle + "…").font(.callout.weight(.semibold))
                    } else if let result {
                        Image(systemName: result.kind == .ok ? "checkmark.circle.fill" : result.kind == .note ? "info.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(color)
                        // no fixedSize here: outside a scroll view it can push the window content off the top
                        Text(result.text).font(.callout.weight(.semibold)).lineLimit(1...4).help(result.text)
                    }
                    Spacer()
                    if runningTitle != nil {
                        Button("Stop", action: stop).buttonStyle(.glass)
                    } else {
                        if let command = result?.command {
                            Button("Copy and Open Terminal") { openTerminal(command) }
                                .buttonStyle(.glass)
                                .help("Copies “\(command)”. Paste it in Terminal and press Return.")
                        }
                        Button("Done", action: done).buttonStyle(.glass)
                    }
                }
                if !output.isEmpty {
                    CodeBox {
                        ScrollView {
                            Text(output.suffix(200).joined(separator: "\n"))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 120)
                        .defaultScrollAnchor(.bottom)
                    }
                }
            }
            .padding(14)
            .glassCard(tint: result == nil ? nil : color, radius: 16)
            .padding([.horizontal, .top], 12)
        }
    }
}

struct TextBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

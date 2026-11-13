import AppCore
import AppKit
import SwiftUI

/// Settings → AI Agents: how to connect Claude (or another MCP client) to the library through the
/// bundled `tle mcp` server, and the opt-in switch for write tools.
struct AgentsTab: View {
    @Environment(AppModel.self) private var model
    @State private var copied: String?

    /// `Contents/MacOS/tle` next to the running app. Missing when the app runs outside a bundle
    /// (`swift run`, Xcode); the snippets then point at the installed app.
    private var tlePath: String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/tle").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        return "/Applications/Travel Location Extractor.app/Contents/MacOS/tle"
    }

    private var isBundled: Bool {
        FileManager.default.isExecutableFile(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/tle").path)
    }

    private var args: [String] { model.mcpAllowWrites ? ["mcp", "--allow-writes"] : ["mcp"] }

    private var desktopSnippet: String {
        let argList = args.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        {
          "mcpServers": {
            "travel-locations": {
              "command": "\(tlePath)",
              "args": [\(argList)]
            }
          }
        }
        """
    }

    private var claudeCodeSnippet: String {
        "claude mcp add travel-locations --scope user -- \"\(tlePath)\" \(args.joined(separator: " "))"
    }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Text("Let Claude and other AI apps answer questions such as \u{201C}where was I in March 2026?\u{201D} from your library. They run the built-in `tle mcp` server on this Mac. It opens no network ports and shares paths, times and places, never the photos themselves.")
                    .font(.callout)
                if !isBundled {
                    Label("Running outside the app bundle; the snippets assume the app is in /Applications.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Claude Desktop") {
                Text("Add this to Settings → Developer → Edit Config (claude_desktop_config.json), then restart Claude.")
                    .font(.caption).foregroundStyle(.secondary)
                snippet(desktopSnippet, id: "desktop")
            }
            Section("Claude Code") {
                Text("Run this once in Terminal.")
                    .font(.caption).foregroundStyle(.secondary)
                snippet(claudeCodeSnippet, id: "code")
            }
            Section("Permissions") {
                Toggle("Allow agents to rename places", isOn: $model.mcpAllowWrites)
                Text("Off: agents can only read. On: the snippets above add --allow-writes, and agents can give places names. They never change your photo files. Turning this off stops renames at once; re-copy the snippet after turning it on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // The snippets change with the switch, so an earlier "Copied" no longer applies.
        .onChange(of: model.mcpAllowWrites) { _, _ in copied = nil }
    }

    private func snippet(_ text: String, id: String) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            Button(copied == id ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = id
            }
            .controlSize(.small)
        }
    }
}

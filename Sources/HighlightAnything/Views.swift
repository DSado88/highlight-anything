import AppKit
import HighlightCore
import SwiftUI

struct HighlightListView: View {
    @ObservedObject var model: AppModel
    var open: (Highlight) -> Void
    var openLibrary: () -> Void
    var quit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search highlights", text: $model.query).textFieldStyle(.plain)
                Button(action: openLibrary) {
                    Label("Library", systemImage: "books.vertical")
                }
                .buttonStyle(.borderless)
                .help("Open the library to read your highlights and write notes")
            }
            .padding(10)
            Divider()
            if !model.hasPermission { notice(permissionText, button: "Open Settings", action: openAccessibilitySettings) }
            if model.allHighlights.contains(where: { $0.appBundleID == MessagesAdapter.bundleID }), !model.canReadMessagesDatabase {
                notice(
                    "To return to a Messages highlight later, allow Full Disk Access so its message can be identified.",
                    button: "Open Settings",
                    action: {
                        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
                        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
                    })
            }
            if model.hotkeyTaken { notice("⌃⇧H is already used by another app, so the shortcut is off.", button: nil, action: {}) }
            if let problem = model.problem { notice(problem, button: nil, action: {}) }
            if model.highlights.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text(model.query.isEmpty ? "No highlights yet" : "No highlights match").font(.headline)
                    if model.query.isEmpty {
                        Text("Select text in any app and press ⌃⇧H.").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(model.highlights) { highlight in
                    HighlightRow(highlight: highlight)
                        .contentShape(Rectangle())
                        .onTapGesture { open(highlight) }
                        .contextMenu {
                            Button(highlight.note == nil ? "Add Note in Library" : "Edit Note in Library") { openLibrary() }
                            Button("Copy Quote") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(highlight.quote, forType: .string)
                            }
                            Menu("Colour") {
                                ForEach(MarkColor.allCases, id: \.self) { color in
                                    Button(color.rawValue.capitalized) { model.setColor(color, of: highlight) }
                                }
                            }
                            Button("Delete", role: .destructive) { model.delete(highlight) }
                        }
                }
                .listStyle(.plain)
            }
            Divider()
            HStack {
                Text("\(model.highlights.count) highlight\(model.highlights.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.agentMarkCount > 0 {
                    Button("Clear Claude's marks (\(model.agentMarkCount))") { model.clearAgentMarks() }
                        .buttonStyle(.borderless).font(.caption)
                        .help("Remove the coloured marks an agent put on screen to show you something.")
                }
                Picker("", selection: $model.defaultColor) {
                    ForEach(MarkColor.allCases, id: \.self) { color in
                        Text(color.rawValue.capitalized).tag(color)
                    }
                }
                .labelsHidden().frame(width: 84).font(.caption)
                .help("Colour for new highlights")
                Toggle("Paint highlights", isOn: $model.paintingEnabled).toggleStyle(.checkbox).font(.caption)
                Toggle("Open at login", isOn: $model.opensAtLogin).toggleStyle(.checkbox).font(.caption)
                Button("Quit", action: quit).buttonStyle(.borderless).font(.caption)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .frame(width: 420, height: 520)
    }

    private var permissionText: String {
        "Highlight Anything needs Accessibility permission to read the text you select."
    }

    private func notice(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let button { Button(button, action: action) }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }

    private func openAccessibilitySettings() {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

struct HighlightRow: View {
    let highlight: Highlight

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: highlight.color.nsColor)).frame(width: 4)
            details
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(highlight.quote.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                .lineLimit(3)
            HStack(spacing: 6) {
                Text(highlight.appName)
                Text("·")
                Text(highlight.createdAt, format: .relative(presentation: .named))
                Text("·")
                Text(highlight.precision.label).help(highlight.precision.explanation)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !highlight.windowTitle.isEmpty {
                Text(highlight.windowTitle).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            if let note = highlight.note {
                Label(note, systemImage: "note.text").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TranscriptWindowView: View {
    let view: TranscriptView
    let terminalBundleID: String
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(view.messages.enumerated()), id: \.offset) { index, message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.role == "user" ? "You" : "Claude")
                                    .font(.caption.bold()).foregroundStyle(.secondary)
                                Text(attributed(message)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .background(
                                message.highlight != nil ? Color.yellow.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .id(index)
                        }
                    }
                    .padding(16)
                }
                .onAppear {
                    if let target = view.messages.firstIndex(where: { $0.highlight != nil }) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
            Divider()
            HStack {
                if !view.messages.contains(where: { $0.highlight != nil }) {
                    Text("The passage could not be pinned to one message; these are the latest.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(copied ? "Copied" : "Copy Resume Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullResumeCommand, forType: .string)
                    copied = true
                }
                if view.livePID != nil {
                    Button("Go to Terminal") {
                        if !Returner.raiseTerminalWindow(titled: view.title, preferring: terminalBundleID) {
                            Returner.activate(bundleID: terminalBundleID)
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Resume in Terminal", action: resume).keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 360)
    }

    private var fullResumeCommand: String {
        guard let directory = view.workingDirectory else { return view.resumeCommand }
        return "cd \(shellQuoted(directory)) && \(view.resumeCommand)"
    }

    private func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func attributed(_ message: TranscriptView.Message) -> AttributedString {
        let text = NSMutableAttributedString(string: message.text)
        if let span = message.highlight, span.end <= text.length, span.start < span.end {
            text.addAttribute(
                .backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.55),
                range: NSRange(location: span.start, length: span.end - span.start))
        }
        return AttributedString(text)
    }

    /// Starts the session again in a new window of the terminal it was captured from.
    private func resume() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if terminalBundleID == "com.mitchellh.ghostty" {
            var arguments = ["-nb", terminalBundleID, "--args"]
            if let directory = view.workingDirectory { arguments.append("--working-directory=\(directory)") }
            arguments += ["-e", "/bin/zsh", "-lic", view.resumeCommand]
            process.arguments = arguments
            try? process.run()
        } else {
            // Other terminals take commands in their own ways; hand over the command instead.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(fullResumeCommand, forType: .string)
            copied = true
            Returner.activate(bundleID: terminalBundleID)
        }
    }
}

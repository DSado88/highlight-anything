import AppKit
import HighlightCore
import SwiftUI

/// The library: every highlight you have made, to read through at leisure and write notes on.
@MainActor
final class LibraryModel: ObservableObject {
    enum Filter: Hashable {
        case all, withNotes
        case app(String)
        case color(MarkColor)
    }

    enum Arrangement: String, CaseIterable, Identifiable {
        case byDate = "By date"
        case byApp = "By app"
        var id: String { rawValue }
    }

    @Published var query = "" { didSet { reload() } }
    @Published var filter: Filter? = .all { didSet { reload() } }
    @Published var arrangement: Arrangement = .byDate { didSet { arrange() } }
    @Published private(set) var shelves: [LibraryShelf] = []
    @Published private(set) var everything: [Highlight] = []
    @Published private(set) var shown = 0

    private let app: AppModel
    var goBack: ((Highlight) -> Void)?

    init(app: AppModel) {
        self.app = app
        reload()
    }

    private var store: HighlightStore? { app.store }
    private var matching: [Highlight] = []

    func reload() {
        guard let store else { return }
        everything = (try? store.recent(limit: 5000, author: .you)) ?? []
        let found =
            query.trimmingCharacters(in: .whitespaces).isEmpty
            ? everything : ((try? store.search(query, limit: 5000, author: .you)) ?? [])
        matching = found.filter { highlight in
            switch filter ?? .all {
            case .all: return true
            case .withNotes: return highlight.note != nil
            case .app(let name): return highlight.appName == name
            case .color(let color): return highlight.color == color
            }
        }
        arrange()
    }

    private func arrange() {
        shown = matching.count
        shelves = arrangement == .byDate ? LibraryShelf.byDay(matching) : LibraryShelf.byApp(matching)
    }

    var apps: [(name: String, bundleID: String, count: Int)] {
        Dictionary(grouping: everything, by: \.appName)
            .map { (name: $0.key, bundleID: $0.value[0].appBundleID, count: $0.value.count) }
            .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    var notedCount: Int { everything.filter { $0.note != nil }.count }

    func count(_ color: MarkColor) -> Int { everything.filter { $0.color == color }.count }

    func setNote(_ note: String, of highlight: Highlight) {
        _ = try? store?.setNote(note, of: highlight.id)
        // Quietly: the list is already showing what was typed.
        app.reload()
    }

    func setColor(_ color: MarkColor, of highlight: Highlight) {
        app.setColor(color, of: highlight)
        reload()
    }

    func delete(_ highlight: Highlight) {
        app.delete(highlight)
        reload()
    }
}

// MARK: Window

struct LibraryView: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } detail: {
            shelvesView
        }
        .searchable(text: $model.query, placement: .toolbar, prompt: "Search quotes and notes")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Arrange", selection: $model.arrangement) {
                    ForEach(LibraryModel.Arrangement.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Arrange highlights")
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    private var sidebar: some View {
        List(selection: $model.filter) {
            Section("Library") {
                row("All highlights", symbol: "highlighter", count: model.everything.count).tag(LibraryModel.Filter.all)
                row("With notes", symbol: "note.text", count: model.notedCount).tag(LibraryModel.Filter.withNotes)
            }
            if !model.apps.isEmpty {
                Section("Apps") {
                    ForEach(model.apps, id: \.name) { app in
                        HStack(spacing: 8) {
                            AppIcon(bundleID: app.bundleID).frame(width: 16, height: 16)
                            Text(app.name).lineLimit(1)
                            Spacer()
                            Text("\(app.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .tag(LibraryModel.Filter.app(app.name))
                    }
                }
            }
            Section("Colours") {
                ForEach(MarkColor.allCases.filter { model.count($0) > 0 }, id: \.self) { color in
                    HStack(spacing: 8) {
                        Circle().fill(Color(nsColor: color.nsColor)).frame(width: 10, height: 10).padding(.horizontal, 3)
                        Text(color.rawValue.capitalized)
                        Spacer()
                        Text("\(model.count(color))").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .tag(LibraryModel.Filter.color(color))
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, symbol: String, count: Int) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
        }
    }

    @ViewBuilder private var shelvesView: some View {
        if model.shelves.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28, pinnedViews: [.sectionHeaders]) {
                    ForEach(model.shelves) { shelf in
                        Section {
                            VStack(spacing: 16) {
                                ForEach(shelf.highlights) { highlight in
                                    HighlightCard(highlight: highlight, model: model)
                                }
                            }
                        } header: {
                            ShelfHeader(title: shelf.title, count: shelf.highlights.count)
                        }
                    }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .background(Paper())
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: model.query.isEmpty ? "highlighter" : "magnifyingglass")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color(nsColor: .systemYellow).gradient)
            Text(model.everything.isEmpty ? "Your library is empty" : "Nothing here")
                .font(.system(.title2, design: .serif))
            Text(
                model.everything.isEmpty
                    ? "Select text in any app and press ⌃⇧H. It will be waiting for you here."
                    : "No highlights match. Try other words, or pick All highlights."
            )
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paper())
    }
}

/// A warm sheet of paper behind the reading column, in light and dark.
private struct Paper: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        (scheme == .dark ? Color(red: 0.11, green: 0.105, blue: 0.10) : Color(red: 0.985, green: 0.975, blue: 0.955))
            .ignoresSafeArea()
    }
}

private struct ShelfHeader: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(.title3, design: .serif).weight(.semibold))
            Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
        }
        .padding(.vertical, 8)
        .background(Paper())
    }
}

// MARK: One highlight

private struct HighlightCard: View {
    let highlight: Highlight
    @ObservedObject var model: LibraryModel
    @State private var hovering = false
    @State private var draft: String
    @State private var editing = false
    @State private var pendingSave: Task<Void, Never>?
    @FocusState private var noteFocused: Bool
    @Environment(\.colorScheme) private var scheme

    init(highlight: Highlight, model: LibraryModel) {
        self.highlight = highlight
        self.model = model
        _draft = State(initialValue: highlight.note ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            passage
            note
            footer
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.045) : Color.white)
                .shadow(color: .black.opacity(hovering ? 0.12 : 0.05), radius: hovering ? 14 : 6, y: hovering ? 6 : 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06))
        )
        .scaleEffect(hovering ? 1.004 : 1)
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .onDisappear { saveNow() }
    }

    private var ink: Color { Color(nsColor: highlight.color.nsColor) }

    /// The quote as if marked with a highlighter, with a little of the text around it, faded.
    private var passage: some View {
        var text = AttributedString()
        let before = Self.trimmed(String(highlight.prefix.suffix(90)), leading: true)
        let after = Self.trimmed(String(highlight.suffix.prefix(90)), leading: false)
        if !before.isEmpty {
            var part = AttributedString("…" + before)
            part.foregroundColor = .secondary
            text += part
        }
        var quote = AttributedString(Self.flat(highlight.quote))
        quote.backgroundColor = ink.opacity(scheme == .dark ? 0.38 : (highlight.color == .yellow ? 0.42 : 0.26))
        quote.foregroundColor = .primary
        text += quote
        if !after.isEmpty {
            var part = AttributedString(after + "…")
            part.foregroundColor = .secondary
            text += part
        }
        return Text(text)
            .font(.system(size: 16, design: .serif))
            .lineSpacing(5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var note: some View {
        if editing || !draft.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(ink.opacity(0.7)).frame(width: 3)
                TextField("Write a note…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...12)
                    .focused($noteFocused)
                    .onChange(of: draft) { scheduleSave() }
                    .onChange(of: noteFocused) {
                        if !noteFocused {
                            saveNow()
                            if draft.isEmpty { editing = false }
                        }
                    }
                    .onSubmit { noteFocused = false }
            }
            .padding(.vertical, 2)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            AppIcon(bundleID: highlight.appBundleID).frame(width: 16, height: 16)
            Group {
                Text(highlight.appName)
                if !highlight.windowTitle.isEmpty {
                    Text("·")
                    Text(highlight.windowTitle).lineLimit(1).truncationMode(.middle)
                }
                Text("·")
                Text(highlight.createdAt, format: .relative(presentation: .named))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            HStack(spacing: 2) {
                if draft.isEmpty && !editing {
                    CardButton(symbol: "square.and.pencil", help: "Add a note") {
                        editing = true
                        DispatchQueue.main.async { noteFocused = true }
                    }
                }
                CardButton(symbol: "arrow.uturn.backward", help: "Go back to where this was highlighted") {
                    model.goBack?(highlight)
                }
                Menu {
                    actions
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
            }
            .opacity(hovering || noteFocused ? 1 : 0.0)
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Go Back to Source") { model.goBack?(highlight) }
        Button(draft.isEmpty ? "Add Note" : "Edit Note") {
            editing = true
            DispatchQueue.main.async { noteFocused = true }
        }
        Button("Copy Quote") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(highlight.quote, forType: .string)
        }
        Menu("Colour") {
            ForEach(MarkColor.allCases, id: \.self) { color in
                Button(color.rawValue.capitalized) { model.setColor(color, of: highlight) }
            }
        }
        Divider()
        Button("Delete Highlight", role: .destructive) { model.delete(highlight) }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (highlight.note ?? "") else { return }
        model.setNote(draft, of: highlight)
    }

    static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// Context cut at a word, so it never starts or ends mid-word.
    static func trimmed(_ text: String, leading: Bool) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard flat.count > 20 else { return flat }
        if leading, let space = flat.firstIndex(of: " ") { return String(flat[space...]) }
        if !leading, let space = flat.lastIndex(of: " ") { return String(flat[..<space]) }
        return flat
    }
}

private struct CardButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// An app's own icon, looked up once.
struct AppIcon: View {
    let bundleID: String
    @MainActor private static var cache: [String: NSImage] = [:]

    var body: some View {
        Image(nsImage: Self.icon(bundleID))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
    }

    @MainActor static func icon(_ bundleID: String) -> NSImage {
        if let image = cache[bundleID] { return image }
        let image =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        cache[bundleID] = image
        return image
    }
}

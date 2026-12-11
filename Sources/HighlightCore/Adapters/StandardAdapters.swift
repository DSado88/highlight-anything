import Foundation

// The adapters that ship, in the order they are asked. Register a new adapter here: before
// `GenericAdapter`, which claims everything, and before any broader adapter it should win over.
// An adapter that refines another (a site inside a browser, an agent inside a terminal) goes in
// that adapter's `children` instead. See docs/ADAPTERS.md.
extension AdapterRegistry {
    /// A registry over a given Claude home (tests, a check of another account) asks no live tmux
    /// unless it is given a lookup.
    public static func standard(
        claudeHome: URL? = nil, messagesDatabase: URL? = MessagesDatabase.defaultURL, codexHome: URL? = nil,
        tmuxClients: (@Sendable (String) -> [String])? = nil, discoversInBackground: Bool? = nil
    ) -> AdapterRegistry {
        let live = claudeHome == nil
        // The app reads windows many times a second and must not wait; a one-shot command can.
        let background = discoversInBackground ?? live
        let lookup: @Sendable (String) -> [String] = tmuxClients ?? (live ? { Tmux.clientDevices(showingPaneOn: $0) } : { _ in [] })
        return AdapterRegistry(adapters: [
            TerminalAdapter(children: [
                ClaudeCodeAdapter(index: ClaudeSessionIndex(home: claudeHome), tmuxClients: lookup, discoversInBackground: background),
                AgentSessionAdapter.codex(home: codexHome, tmuxClients: lookup, discoversInBackground: background),
            ]),
            MessagesAdapter(database: messagesDatabase.map(MessagesDatabase.init)),
            BrowserAdapter(),
            DocumentAdapter(),
            ScreenTextAdapter(),
            GenericAdapter(),
        ])
    }
}

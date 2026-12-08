import Foundation

// The adapters that ship, in the order they are asked. Register a new adapter here: before
// `GenericAdapter`, which claims everything, and before any broader adapter it should win over.
// An adapter that refines another (a site inside a browser, an agent inside a terminal) goes in
// that adapter's `children` instead. See docs/ADAPTERS.md.
extension AdapterRegistry {
    public static func standard(
        claudeHome: URL? = nil, messagesDatabase: URL? = MessagesDatabase.defaultURL, codexHome: URL? = nil
    ) -> AdapterRegistry {
        AdapterRegistry(adapters: [
            TerminalAdapter(children: [
                ClaudeCodeAdapter(index: ClaudeSessionIndex(home: claudeHome)), AgentSessionAdapter.codex(home: codexHome),
            ]),
            MessagesAdapter(database: messagesDatabase.map(MessagesDatabase.init)),
            BrowserAdapter(),
            DocumentAdapter(),
            ScreenTextAdapter(),
            GenericAdapter(),
        ])
    }
}

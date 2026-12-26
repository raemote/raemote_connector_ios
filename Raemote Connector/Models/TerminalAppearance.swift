import GhosttyTerminal

/// Every terminal surface stays dark regardless of the system appearance.
///
/// Remote programs choose colors for the terminal they think they are on:
/// tmux answers colour queries with its own dark defaults, and tools such as
/// `bat` emit fixed light-on-dark truecolor. On a light system background that
/// white body text disappears; keeping the terminal dark makes both agree.
extension TerminalTheme {
    static let raemote = TerminalTheme(
        light: configuration,
        dark: configuration
    )

    private static let configuration = TerminalConfiguration { builder in
        builder.withBackground("#282c34")
        builder.withForeground("#ffffff")
    }
}

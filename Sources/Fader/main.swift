import AppKit

// Diagnostics (see SelfTest.swift); otherwise the menu bar app.
if SelfTest.handle(CommandLine.arguments) {
    exit(0)
}
FaderApp.main()

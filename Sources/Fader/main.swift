import AppKit

// Diagnostics (see SelfTest.swift); otherwise the menu bar app.
if SelfTest.handle(CommandLine.arguments) {
    exit(0)
}
// A copy that is already running keeps going and shows its panel instead.
if !SingleInstance.claim() {
    exit(0)
}
FaderApp.main()

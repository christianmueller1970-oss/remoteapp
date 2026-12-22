import AppKit

// Menüleisten-App ohne Dock-Symbol (LSUIElement); der Delegate hält alles Weitere.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

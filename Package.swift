// swift-tools-version: 6.2
import PackageDescription

// Deployment-Target macOS 26: der HAM-Mac läuft auf 26.7.3, der DEV-Mac auf 27.x.
let package = Package(
    name: "RemoteApp",
    // Im Code steht Englisch; Deutsch liegt als Übersetzung in den String-Katalogen der Targets.
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "RemoteHost", targets: ["RemoteHost"]),
        .executable(name: "RemoteViewer", targets: ["RemoteViewer"]),
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .library(name: "RemoteViewerKit", targets: ["RemoteViewerKit"]),
        .library(name: "RemoteHostKit", targets: ["RemoteHostKit"]),
    ],
    targets: [
        .target(name: "RemoteCore", resources: [.process("Resources")]),
        // Aufnahme, Kodierung, Versand und Eingabe-Injektion des Hosts – genutzt von Kommandozeile und App.
        .target(name: "RemoteHostKit", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteHost", dependencies: ["RemoteCore", "RemoteHostKit"]),
        // Fenster, Empfang und Eingabe-Erfassung des Viewers – genutzt von Kommandozeile und App.
        .target(name: "RemoteViewerKit", dependencies: ["RemoteCore"], resources: [.process("Resources")]),
        .executableTarget(name: "RemoteViewer", dependencies: ["RemoteCore", "RemoteViewerKit"]),
        // Fixtures werden über ihren Pfad gelesen, nicht als Ressource gebündelt.
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"], exclude: ["Fixtures"]),
        // Enthält auch den Durchlauf Viewer → Host ohne Netz, darum beide Seiten.
        .testTarget(name: "RemoteHostKitTests", dependencies: ["RemoteCore", "RemoteHostKit", "RemoteViewerKit"]),
    ]
)

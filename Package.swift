// swift-tools-version: 6.2
import PackageDescription

// Deployment-Target macOS 26: der HAM-Mac läuft auf 26.7.3, der DEV-Mac auf 27.x.
let package = Package(
    name: "RemoteApp",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "RemoteHost", targets: ["RemoteHost"]),
        .executable(name: "RemoteViewer", targets: ["RemoteViewer"]),
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .library(name: "RemoteViewerKit", targets: ["RemoteViewerKit"]),
        .library(name: "RemoteHostKit", targets: ["RemoteHostKit"]),
    ],
    targets: [
        .target(name: "RemoteCore"),
        // Aufnahme, Kodierung, Versand und Eingabe-Injektion des Hosts – genutzt von Kommandozeile und App.
        .target(name: "RemoteHostKit", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteHost", dependencies: ["RemoteCore", "RemoteHostKit"]),
        // Fenster, Empfang und Eingabe-Erfassung des Viewers – genutzt von Kommandozeile und App.
        .target(name: "RemoteViewerKit", dependencies: ["RemoteCore"]),
        .executableTarget(name: "RemoteViewer", dependencies: ["RemoteCore", "RemoteViewerKit"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
    ]
)

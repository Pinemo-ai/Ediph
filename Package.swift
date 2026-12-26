// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VideoEditorKit",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "VideoEditorKit", targets: ["EditorCore", "RenderEngine", "EditorFeature"])
    ],
    targets: [
        // Logica pura: solo Foundation, nessun framework grafico. Testabile ovunque.
        .target(name: "EditorCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // AVFoundation + Metal.
        .target(
            name: "RenderEngine",
            dependencies: ["EditorCore"],
            resources: [.process("Shaders"), .process("Fonts")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // SwiftUI + UIKit.
        .target(
            name: "EditorFeature",
            dependencies: ["EditorCore", "RenderEngine"],
            // Anteprime dei modelli, disegnate dal codice dei modelli stessi.
            resources: [.copy("Previews")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "EditorCoreTests", dependencies: ["EditorCore"]),
    ]
)

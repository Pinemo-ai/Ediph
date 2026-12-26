import AVFoundation
import EditorCore
import Foundation
import RenderEngine

/// Montaggio di prova con i due video inclusi nell'app.
/// `demo-b` è registrato in orizzontale con una rotazione allegata, come i video dell'iPhone.
enum DemoProject {
    static func make(in store: ProjectStore) async throws -> Project {
        var project = Project(name: "Prova", canvas: Canvas(width: 720, height: 1280, frameRate: .fps30))
        let folder = store.mediaFolder(project.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for name in ["demo-a", "demo-b"] {
            guard let source = Bundle.main.url(forResource: name, withExtension: "mp4") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let copy = folder.appendingPathComponent("\(name).mp4")
            try FileManager.default.copyItem(at: source, to: copy)
            let file = AVURLAsset(url: copy)     // tenuto vivo finché si usa la traccia
            guard let track = try await file.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let duration = MediaTime(try await track.load(.timeRange).duration)
            withExtendedLifetime(file) {}
            let asset = MediaAsset(kind: .video, name: name, relativePath: "media/\(name).mp4",
                                   duration: duration, hasAudio: true)
            project.media[asset.id] = asset
            project.appendToMain(Clip(
                content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: duration))),
                duration: duration))
        }
        try project.setTransition(.init(kind: .zoomBlur, duration: MediaTime(seconds: 1)),
                                  into: project.tracks[0].clips[1].id)
        var title = Clip(content: .text(.init(string: "Ediph", style: TextStyle.presets[1].style)),
                         start: MediaTime(seconds: 0.5), duration: MediaTime(seconds: 2))
        title.transform.position = .init(Vec2(0, 0.2))
        project.place(title, onKind: .text)
        try await store.save(project)
        return project
    }
}

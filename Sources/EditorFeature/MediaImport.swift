import AVFoundation
import EditorCore
import Foundation
import PhotosUI
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

/// Copia i file nella cartella del progetto e ne legge le caratteristiche.
enum MediaImporter {
    enum ImportError: Error { case unreadable }

    @MainActor
    static func add(_ item: PhotosPickerItem, to session: EditorSession, after previous: UUID?) async throws -> UUID {
        let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        let file: URL? = isVideo
            ? try await item.loadTransferable(type: ImportedMovie.self)?.url
            : try await item.loadTransferable(type: ImportedImage.self)?.url
        guard let file else { throw ImportError.unreadable }
        return session.add(try await store(file, move: true, name: isVideo ? "Video" : "Foto",
                                           kind: isVideo ? .video : .image, in: session), after: previous)
    }

    /// Solo il file, senza metterlo in timeline: per modelli e sostituzioni.
    @MainActor
    static func fetch(_ item: PhotosPickerItem, for session: EditorSession) async throws -> MediaAsset {
        let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        let file: URL? = isVideo
            ? try await item.loadTransferable(type: ImportedMovie.self)?.url
            : try await item.loadTransferable(type: ImportedImage.self)?.url
        guard let file else { throw ImportError.unreadable }
        return try await store(file, move: true, name: isVideo ? "Video" : "Foto", kind: isVideo ? .video : .image, in: session)
    }

    /// File scelto dall'app File: l'accesso è temporaneo, quindi si copia subito.
    @MainActor
    static func addAudio(_ url: URL, to session: EditorSession) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        session.add(try await store(url, move: false, name: name, kind: .audio, in: session))
    }

    @MainActor
    static func addLUT(_ url: URL, to session: EditorSession) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let text = try String(contentsOf: url, encoding: .utf8)
        _ = try CubeLUT(text: text)                 // si controlla prima di aggiungerla al progetto
        let folder = session.store.mediaFolder(session.project.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).cube"
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        session.editClip { clip in
            clip.editEffect(.lut) {
                $0.resource = "media/\(name)"
                $0.parameters["amount"] = $0.parameters["amount"] ?? .init(1)
            }
        }
    }

    @MainActor
    private static func store(_ file: URL, move: Bool, name: String, kind: MediaAsset.Kind,
                              in session: EditorSession) async throws -> MediaAsset {
        let folder = session.store.mediaFolder(session.project.id), id = UUID()
        let target = folder.appendingPathComponent("\(id.uuidString).\(file.pathExtension)")
        // Fuori dal thread principale: copiare un 4K lungo può richiedere secondi.
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if move { try FileManager.default.moveItem(at: file, to: target) }
            else { try FileManager.default.copyItem(at: file, to: target) }
        }.value
        do {
            return try await describe(target, id: id, name: name, kind: kind)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    static func describe(_ url: URL, id: UUID, name: String, kind: MediaAsset.Kind) async throws -> MediaAsset {
        let path = "media/\(url.lastPathComponent)"
        if kind == .image {
            return MediaAsset(id: id, kind: .image, name: name, relativePath: path, duration: .zero, hasAudio: false)
        }
        let asset = AVURLAsset(url: url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        // Per i video conta la traccia video: l'audio dura spesso qualche millisecondo in più.
        let main = kind == .video ? try await asset.loadTracks(withMediaType: .video).first : audio.first
        guard let main else { throw ImportError.unreadable }
        let range = try await main.load(.timeRange)
        withExtendedLifetime(asset) {}
        let duration = MediaTime(range.duration)
        guard duration > .zero else { throw ImportError.unreadable }
        return MediaAsset(id: id, kind: kind, name: name, relativePath: path, duration: duration, hasAudio: !audio.isEmpty)
    }
}

/// I contenuti arrivano come file: caricarli in memoria farebbe chiudere l'app con i 4K lunghi.
private func temporaryCopy(_ file: URL) throws -> URL {
    let copy = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
    try FileManager.default.copyItem(at: file, to: copy)
    return copy
}

struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { ImportedMovie(url: try temporaryCopy($0.file)) }
    }
}

struct ImportedImage: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { ImportedImage(url: try temporaryCopy($0.file)) }
    }
}

/// Selettore di Foto: non richiede il permesso di accesso alla libreria.
struct ImportButton: View {
    let session: EditorSession
    @State private var items: [PhotosPickerItem] = []

    var body: some View {
        PhotosPicker(selection: $items, matching: .any(of: [.videos, .images]), preferredItemEncoding: .current) {
            Label("Media", systemImage: "photo.badge.plus")
        }
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let selected = items
            items = []
            session.run("Importazione") {
                var previous: UUID?         // più elementi restano nell'ordine scelto
                for item in selected {
                    try Task.checkCancellation()
                    do {
                        previous = try await MediaImporter.add(item, to: session, after: previous)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        session.message = "Un elemento non è stato importato: \(error.localizedDescription)"
                    }
                }
            }
        }
    }
}

/// Scelta di foto e video per sostituire contenuti già montati.
struct ReplaceButton: View {
    let session: EditorSession
    let title: String
    let icon: String
    /// Clip da riempire, in ordine.
    let slots: [Clip.ID]
    @State private var items: [PhotosPickerItem] = []

    var body: some View {
        PhotosPicker(selection: $items, maxSelectionCount: slots.count, selectionBehavior: .ordered,
                     matching: .any(of: [.videos, .images]), preferredItemEncoding: .current) {
            Label(title, systemImage: icon)
        }
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let chosen = items
            items = []
            session.run("Importazione") {
                var assets: [MediaAsset] = []
                for item in chosen {
                    try Task.checkCancellation()
                    assets.append(try await MediaImporter.fetch(item, for: session))
                }
                // Un solo passo di annullamento per tutto il modello.
                session.perform { project in
                    for (slot, asset) in zip(slots, assets) { try project.replaceMedia(of: slot, with: asset) }
                }
            }
        }
    }
}

/// Copia i colori da una foto scelta nella libreria.
struct ColorSourceButton: View {
    let session: EditorSession
    @State private var item: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $item, matching: .images) { Label("Copia i colori da una foto", systemImage: "eyedropper.halffull") }
            .onChange(of: item) {
                guard let chosen = item else { return }
                item = nil
                session.run("Lettura dei colori") {
                    guard let file = try await chosen.loadTransferable(type: ImportedImage.self)?.url else { throw MediaImporter.ImportError.unreadable }
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await session.matchColors(to: file, span: nil, name: "Dalla foto")
                }
            }
    }
}

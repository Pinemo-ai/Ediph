import Foundation

/// Annulla/ripristina a istantanee. I tipi sono valori copy-on-write: ogni passo condivide
/// con gli altri tutto ciò che non è cambiato.
public struct History<State: Equatable & Sendable>: Sendable {
    public private(set) var present: State
    private var past: [State] = []
    private var future: [State] = []
    private let limit: Int

    public init(_ initial: State, limit: Int = 200) {
        present = initial
        self.limit = limit
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func commit(_ state: State) {
        guard state != present else { return }
        past.append(present)
        if past.count > limit { past.removeFirst(past.count - limit) }
        present = state
        future.removeAll()
    }

    public mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(present)
        present = previous
    }

    public mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(present)
        present = next
    }
}

public enum StoreError: Error, Equatable, Sendable {
    /// Progetto creato da una versione più recente: aprirlo e salvarlo perderebbe dati.
    case newerSchema(Int)
}

/// Salvataggio su disco. Un progetto è una cartella: `project.json`, `project.backup.json`, `media/`.
public actor ProjectStore {
    public nonisolated let root: URL
    private let delay: Duration
    private var pending: [Project.ID: Project] = [:]
    private var timers: [Project.ID: Task<Void, Never>] = [:]
    /// Ultimo errore del salvataggio automatico, da mostrare all'utente.
    public private(set) var lastError: (any Error)?

    public init(root: URL, autosaveDelay: Duration = .milliseconds(800)) {
        self.root = root
        delay = autosaveDelay
    }

    public nonisolated func folder(_ id: Project.ID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    public nonisolated func mediaFolder(_ id: Project.ID) -> URL {
        folder(id).appendingPathComponent("media", isDirectory: true)
    }

    /// Da chiamare a ogni modifica: scrive solo dopo una breve pausa.
    public func scheduleSave(_ project: Project) {
        pending[project.id] = project
        timers[project.id]?.cancel()
        timers[project.id] = Task { [delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self.flush(project.id)
        }
    }

    /// Da chiamare quando l'app va in background: non aspetta il ritardo.
    public func flushAll() {
        for id in Array(pending.keys) { flush(id) }
    }

    private func flush(_ id: Project.ID) {
        guard let project = pending[id] else { return }
        do {
            try save(project)
            pending[id] = nil
            lastError = nil
        } catch {
            lastError = error      // resta in `pending`: si riprova alla prossima modifica
        }
    }

    // MARK: Archivio

    public struct Summary: Identifiable, Hashable, Sendable {
        public var id: Project.ID
        public var name: String
        public var duration: MediaTime
        public var modified: Date
        public var isTall: Bool
        public var clips: Int
        public var print: [TrackPrint]
        /// Primo contenuto visibile, per l'immagine di copertina: percorso relativo al progetto.
        public var cover: String?
        public var coverIsVideo: Bool
        public var coverTime: Double
    }

    /// Progetti dal più recente. Quelli illeggibili si saltano: uno rotto non blocca l'elenco.
    public func list() -> [Summary] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { url -> Summary? in
            guard let id = UUID(uuidString: url.lastPathComponent), let project = try? load(id) else { return nil }
            let file = url.appendingPathComponent("project.json").path
            let date = (try? fm.attributesOfItem(atPath: file))?[.modificationDate] as? Date
            let first = project.tracks.first { $0.kind == .main }?.clips.first?.media
            let asset = first.flatMap { project.media[$0.assetID] }
            return .init(id: id, name: project.name, duration: project.duration, modified: date ?? .distantPast,
                         isTall: project.canvas.height >= project.canvas.width, clips: project.tracks.filter { $0.kind != .audio }.flatMap(\.clips).count,
                         print: project.trackPrint, cover: asset?.relativePath, coverIsVideo: asset?.kind == .video, coverTime: first?.sourceRange.start.seconds ?? 0)
        }.sorted { $0.modified > $1.modified }
    }

    public func delete(_ id: Project.ID) throws {
        timers[id]?.cancel()
        pending[id] = nil
        try FileManager.default.removeItem(at: folder(id))
    }

    public func rename(_ id: Project.ID, to name: String) throws {
        var project = try load(id)
        project.name = name
        try save(project)
    }

    public func duplicate(_ id: Project.ID) throws -> Project.ID {
        var project = try load(id)
        project.id = UUID()
        project.name += " (copia)"
        try FileManager.default.copyItem(at: folder(id), to: folder(project.id))
        try save(project)
        return project.id
    }

    public func save(_ project: Project) throws {
        let fm = FileManager.default
        let dir = folder(project.id)
        try fm.createDirectory(at: mediaFolder(project.id), withIntermediateDirectories: true)
        let main = dir.appendingPathComponent("project.json")
        let backup = dir.appendingPathComponent("project.backup.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(project)
        // Il backup nasce solo da un file che si riapre correttamente.
        if let old = try? Data(contentsOf: main), (try? Self.decode(old)) != nil {
            try old.write(to: backup, options: .atomic)
        }
        try data.write(to: main, options: .atomic)
    }

    public func load(_ id: Project.ID) throws -> Project {
        let dir = folder(id)
        do {
            return try Self.decode(Data(contentsOf: dir.appendingPathComponent("project.json")))
        } catch let error as StoreError {
            throw error
        } catch {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("project.backup.json")) else { throw error }
            return try Self.decode(data)
        }
    }

    static func decode(_ data: Data) throws -> Project {
        struct Header: Decodable { var schemaVersion: Int }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).schemaVersion
        guard version <= Project.currentSchema else { throw StoreError.newerSchema(version) }
        // Qui andranno le migrazioni: 1 -> 2, 2 -> 3... una funzione per passo.
        return try decoder.decode(Project.self, from: data)
    }
}

// MARK: - Versioni

extension ProjectStore {
    /// Una fotografia del montaggio, a cui si può tornare. I file video non si copiano.
    public struct Version: Identifiable, Hashable, Sendable {
        public var id: String           // nome del file
        public var name: String
        public var date: Date
        public var duration: MediaTime
    }

    private struct Saved: Codable {
        var name: String
        var date: Date
        var project: Data
    }

    nonisolated func versionsFolder(_ id: Project.ID) -> URL { folder(id).appendingPathComponent("versions", isDirectory: true) }

    public func saveVersion(_ project: Project, name: String, date: Date = Date()) throws {
        let folder = versionsFolder(project.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = Saved(name: name, date: date, project: try JSONEncoder().encode(project))
        try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
    }

    /// Dalla più recente.
    public func versions(of id: Project.ID) -> [Version] {
        savedVersions(id).map { .init(id: $0.file, name: $0.saved.name, date: $0.saved.date, duration: $0.project.duration) }
            .sorted { $0.date > $1.date }
    }

    public func version(_ version: Version.ID, of id: Project.ID) throws -> Project {
        let data = try Data(contentsOf: versionsFolder(id).appendingPathComponent(version))
        var project = try Self.decode(JSONDecoder().decode(Saved.self, from: data).project)
        project.id = id             // una copia del progetto porta con sé le versioni dell'originale
        return project
    }

    public func deleteVersion(_ version: Version.ID, of id: Project.ID) throws {
        try FileManager.default.removeItem(at: versionsFolder(id).appendingPathComponent(version))
    }

    private func savedVersions(_ id: Project.ID) -> [(file: String, saved: Saved, project: Project)] {
        let folder = versionsFolder(id)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data),
                  let project = try? Self.decode(saved.project) else { return nil }
            return (name, saved, project)
        }
    }

    /// File generati citati dalle versioni: non vanno eliminati.
    func derivedPathsInVersions(_ id: Project.ID) -> Set<String> {
        savedVersions(id).reduce(into: []) { $0.formUnion($1.project.derivedPaths) }
    }
}

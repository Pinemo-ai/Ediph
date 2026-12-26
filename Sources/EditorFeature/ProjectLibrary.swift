import EditorCore
import RenderEngine
import SwiftUI

/// Schermata iniziale: progetti salvati, con creazione, copia, nome ed eliminazione.
public struct ProjectLibraryView: View {
    private let store: ProjectStore
    @State private var projects: [ProjectStore.Summary] = []
    @State private var session: EditorSession?
    @State private var renamed: ProjectStore.Summary?
    @State private var deleted: ProjectStore.Summary?
    @State private var name = ""
    @State private var message: String?
    @State private var isLoaded = false
    @State private var showsPage = false

    /// `initial`: progetto da aprire subito, usato dalle prove automatiche.
    public init(store: ProjectStore, initial: Project? = nil) {
        self.store = store
        _session = State(initialValue: initial.map { EditorSession(project: $0, store: store) })
    }

    public var body: some View {
        if let session {
            EditorScreen(session: session) { close() }
        } else {
            list
        }
    }

    private var list: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(projects) { row($0) }
                }
                .padding()
            }
            .overlay {
                if isLoaded, projects.isEmpty {
                    ContentUnavailableView("Nessun progetto", systemImage: "film.stack",
                                           description: Text("Tocca + per iniziare il primo montaggio"))
                }
            }
            .navigationTitle("Progetti")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("La mia pagina", systemImage: "person.crop.square") { showsPage = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Nuovo progetto", systemImage: "plus", action: create)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await reload() }
        .sheet(isPresented: $showsPage) { PortfolioScreen(store: store.portfolio) }
        .alert("Rinomina", isPresented: present($renamed)) {
            TextField("Nome", text: $name)
            Button("Salva") {
                guard let id = renamed?.id, !name.isEmpty else { return }
                act { try await store.rename(id, to: name) }
            }
            Button("Annulla", role: .cancel) {}
        }
        .confirmationDialog("Eliminare il progetto?", isPresented: present($deleted), titleVisibility: .visible) {
            Button("Elimina", role: .destructive) {
                guard let id = deleted?.id else { return }
                act { try await store.delete(id) }
            }
        } message: {
            Text("Verranno eliminati anche i file importati in questo progetto. Gli originali in Foto restano.")
        }
        .alert("Avviso", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ project: ProjectStore.Summary) -> some View {
        HStack(spacing: 12) {
            Button { open(project.id) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "film").font(.title2).frame(width: 52, height: 52)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name).font(.headline)
                        Text("\(Self.length(project.duration)) · \(project.modified.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(Color.gray)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                Button("Rinomina", systemImage: "pencil") { name = project.name; renamed = project }
                Button("Duplica", systemImage: "plus.square.on.square") { act { _ = try await store.duplicate(project.id) } }
                Button("Elimina", systemImage: "trash", role: .destructive) { deleted = project }
            } label: {
                Label("Altro", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private static func length(_ time: MediaTime) -> String {
        let s = Int(time.seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func present<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    // MARK: Azioni

    private func reload() async {
        projects = await store.list()
        isLoaded = true
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { message = error.localizedDescription }
            await reload()
        }
    }

    private func create() {
        let formatter = Date.now.formatted(date: .abbreviated, time: .omitted)
        let project = Project(name: "Montaggio del \(formatter)")
        Task {
            do {
                try await store.save(project)
                session = EditorSession(project: project, store: store)
            } catch { message = "Spazio insufficiente o non scrivibile: \(error.localizedDescription)" }
        }
    }

    private func open(_ id: Project.ID) {
        Task {
            do {
                session = EditorSession(project: try await store.load(id), store: store)
            } catch StoreError.newerSchema {
                message = "Questo progetto è stato creato con una versione più recente dell'app"
            } catch {
                message = "Il progetto non si apre: \(error.localizedDescription)"
            }
        }
    }

    private func close() {
        session = nil
        Task {
            await store.flushAll()      // l'elenco deve mostrare le ultime modifiche
            await reload()
        }
    }
}

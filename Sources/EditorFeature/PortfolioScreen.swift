import AVFoundation
import EditorCore
import SwiftUI
import UIKit
import WebKit

extension ProjectStore {
    /// La pagina personale sta accanto ai progetti, non dentro.
    nonisolated var portfolio: PortfolioStore { PortfolioStore(root: root.deletingLastPathComponent().appendingPathComponent("Pagina", isDirectory: true)) }
}

enum PortfolioImporter {
    /// Aggiunge un video esportato, con un fotogramma come copertina.
    static func add(_ video: URL, title: String, to store: PortfolioStore) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        // Un secondo dopo l'inizio: il primo fotogramma è spesso nero.
        var image = try? await generator.image(at: CMTime(value: 1, timescale: 1)).image
        if image == nil { image = try await generator.image(at: .zero).image }
        guard let image else { return }
        try await store.add(video: video, poster: UIImage(cgImage: image).jpegData(compressionQuality: 0.8), title: title,
                            width: image.width, height: image.height)
    }
}

/// Pagina personale: dati, video, anteprima ed esportazione del sito.
struct PortfolioScreen: View {
    let store: PortfolioStore
    @Environment(\.dismiss) private var dismiss
    @State private var page = Portfolio()
    @State private var isLoaded = false
    @State private var showsPreview = false
    @State private var archive: URL?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("Il tuo nome", text: $page.name).textFieldStyle(.roundedBorder)
                    TextField("Chi sei, in due righe", text: $page.bio, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
                    Toggle("Sfondo scuro", isOn: $page.isDark).frame(minHeight: 44)
                    Text("Colore").font(.caption).foregroundStyle(Color.gray)
                    SwatchRow(selection: page.accent) { page.accent = $0 }
                    links
                    videos
                    publishing
                }
                .padding()
            }
            .navigationTitle("La mia pagina")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fatto") { Task { await save(); dismiss() } } } }
        }
        .preferredColorScheme(.dark)
        .task {
            guard !isLoaded else { return }
            page = await store.load()
            isLoaded = true
        }
        .sheet(isPresented: $showsPreview) { SitePreview(folder: store.site) }
        .alert("Avviso", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
    }

    @ViewBuilder private var links: some View {
        Text("Collegamenti").font(.caption).foregroundStyle(Color.gray)
        ForEach(page.links) { link in
            HStack {
                TextField("Nome", text: text(link.id, \.title)).textFieldStyle(.roundedBorder)
                TextField("Indirizzo o email", text: text(link.id, \.address)).textFieldStyle(.roundedBorder)
                Button("Togli", systemImage: "minus.circle") { page.links.removeAll { $0.id == link.id } }
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }
        }
        Button("Aggiungi un collegamento", systemImage: "plus") { page.links.append(.init(title: "", address: "")) }.frame(minHeight: 44)
    }

    @ViewBuilder private var videos: some View {
        Text("Video").font(.caption).foregroundStyle(Color.gray)
        if page.items.isEmpty {
            Text("Dopo un'esportazione tocca \u{201C}Aggiungi alla mia pagina\u{201D}.").font(.footnote).foregroundStyle(Color.gray)
        }
        ForEach(page.items) { item in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Titolo", text: field(item.id, \.title)).textFieldStyle(.roundedBorder)
                    Button("Sposta su", systemImage: "chevron.up") { move(item.id) }
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).disabled(page.items.first?.id == item.id)
                    Button("Togli", systemImage: "trash", role: .destructive) { page.items.removeAll { $0.id == item.id } }
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                }
                TextField("Descrizione", text: field(item.id, \.text), axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
            }
        }
    }

    @ViewBuilder private var publishing: some View {
        Button("Anteprima", systemImage: "eye") { Task { await save(); showsPreview = true } }.frame(minHeight: 44)
        Button("Prepara il sito", systemImage: "shippingbox") { Task { await save(); pack() } }.frame(minHeight: 44)
        if let archive { ShareLink("Condividi il sito (.zip)", item: archive).frame(minHeight: 44) }
        Text("Il file contiene la pagina e i video, pronti da caricare su qualunque spazio web. Nulla viene pubblicato dall'app.")
            .font(.footnote).foregroundStyle(Color.gray)
    }

    private func text(_ id: UUID, _ key: WritableKeyPath<Portfolio.Link, String>) -> Binding<String> {
        Binding(get: { page.links.first { $0.id == id }?[keyPath: key] ?? "" }, set: { new in
            if let i = page.links.firstIndex(where: { $0.id == id }) { page.links[i][keyPath: key] = new }
        })
    }

    private func field(_ id: UUID, _ key: WritableKeyPath<Portfolio.Item, String>) -> Binding<String> {
        Binding(get: { page.items.first { $0.id == id }?[keyPath: key] ?? "" }, set: { new in
            if let i = page.items.firstIndex(where: { $0.id == id }) { page.items[i][keyPath: key] = new }
        })
    }

    private func move(_ id: UUID) {
        guard let i = page.items.firstIndex(where: { $0.id == id }), i > 0 else { return }
        page.items.swapAt(i, i - 1)
    }

    private func save() async {
        do { try await store.save(page) } catch { message = "Salvataggio non riuscito: \(error.localizedDescription)" }
    }

    /// Il sistema crea da solo uno zip quando una cartella viene letta per un invio.
    private func pack() {
        var failure: NSError?
        var result: URL?
        NSFileCoordinator().coordinate(readingItemAt: store.site, options: .forUploading, error: &failure) { zip in
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("La mia pagina.zip")
            try? FileManager.default.removeItem(at: target)
            if (try? FileManager.default.copyItem(at: zip, to: target)) != nil { result = target }
        }
        archive = result
        if result == nil { message = "Il sito non è stato preparato: forse manca spazio" }
    }
}

private struct SitePreview: UIViewRepresentable {
    let folder: URL
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

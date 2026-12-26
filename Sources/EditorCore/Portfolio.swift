import Foundation

/// La pagina personale: un piccolo sito già pronto, da pubblicare dove si vuole.
public struct Portfolio: Hashable, Codable, Sendable {
    public struct Item: Identifiable, Hashable, Codable, Sendable {
        public var id: UUID
        public var title: String
        public var text: String
        /// Nomi dei file nella cartella `video` del sito.
        public var video: String
        public var poster: String?
        public var width: Int
        public var height: Int
        public init(id: UUID = UUID(), title: String, text: String = "", video: String, poster: String? = nil, width: Int, height: Int) {
            self.id = id
            self.title = title
            self.text = text
            self.video = video
            self.poster = poster
            self.width = width
            self.height = height
        }
    }

    public struct Link: Identifiable, Hashable, Codable, Sendable {
        public var id: UUID
        public var title: String
        public var address: String
        public init(id: UUID = UUID(), title: String, address: String) {
            self.id = id
            self.title = title
            self.address = address
        }
    }

    public var name = ""
    public var bio = ""
    public var links: [Link] = []
    public var items: [Item] = []
    public var accent = RGBA(1, 0.8, 0.1)
    public var isDark = true

    public init() {}

    /// Pagina completa, senza script né risorse esterne: si apre anche da una cartella, senza server.
    public func html() -> String {
        let title = name.isEmpty ? "I miei video" : name
        let color = String(format: "#%02x%02x%02x", Self.byte(accent.r), Self.byte(accent.g), Self.byte(accent.b))
        // Testo scuro sui colori chiari e viceversa.
        let onAccent = 0.2126 * accent.r + 0.7152 * accent.g + 0.0722 * accent.b > 0.45 ? "#111" : "#fff"
        let colors = isDark ? "--fondo:#101113;--testo:#f2f2f0;--tenue:#a3a5a8;--linea:#2a2c30" : "--fondo:#fbfaf7;--testo:#17181a;--tenue:#62656a;--linea:#e2e0da"
        let menu = links.compactMap { link -> String? in
            guard let address = Self.safe(link.address), !link.title.isEmpty else { return nil }
            return "<a href=\"\(Self.escape(address))\" rel=\"noopener me\">\(Self.escape(link.title))</a>"
        }.joined(separator: "\n      ")
        let works = items.map { item -> String in
            let shape = item.height > item.width ? "alto" : item.width > item.height ? "largo" : "quadro"
            let poster = item.poster.map { " poster=\"video/\(Self.path($0))\"" } ?? ""
            let text = item.text.isEmpty ? "" : "\n        <p>\(Self.paragraph(item.text))</p>"
            return """
                  <article class="\(shape)">
                    <video controls playsinline preload="\(item.poster == nil ? "metadata" : "none")" width="\(item.width)" height="\(item.height)"\(poster) src="video/\(Self.path(item.video))"></video>
                    <h2>\(Self.escape(item.title))</h2>\(text)
                  </article>
            """
        }.joined(separator: "\n")
        return """
        <!DOCTYPE html>
        <html lang="it">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(Self.escape(title))</title>
          <meta name="description" content="\(Self.escape(bio.isEmpty ? "Video di " + title : String(bio.prefix(150))))">
          <meta property="og:title" content="\(Self.escape(title))">
          <style>
            :root{\(colors);--accento:\(color);--su-accento:\(onAccent)}
            *{box-sizing:border-box;margin:0}
            body{background:var(--fondo);color:var(--testo);font:17px/1.55 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;padding:clamp(24px,6vw,80px) clamp(16px,5vw,64px)}
            header{max-width:1240px;margin:0 auto clamp(32px,6vw,72px);display:grid;gap:18px;justify-items:start}
            h1{font-size:clamp(2.4rem,9vw,5.4rem);line-height:1;letter-spacing:-.03em;font-weight:800;overflow-wrap:anywhere}
            header p{max-width:60ch;color:var(--tenue);font-size:1.1rem}
            nav{display:flex;flex-wrap:wrap;gap:10px}
            nav a{background:var(--accento);color:var(--su-accento);text-decoration:none;font-weight:600;padding:10px 18px;border-radius:99px}
            nav a:focus-visible,video:focus-visible{outline:3px solid var(--testo);outline-offset:3px}
            main{max-width:1240px;margin:0 auto;display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,270px),1fr));gap:clamp(24px,4vw,44px) 28px;align-items:start}
            .largo{grid-column:span 2}
            video{width:100%;height:auto;display:block;border-radius:10px;background:#000}
            h2{font-size:1.15rem;line-height:1.3;margin-top:14px;overflow-wrap:anywhere}
            article p{color:var(--tenue);margin-top:4px}
            .vuoto{color:var(--tenue)}
            @media(max-width:640px){.largo{grid-column:auto}}
          </style>
        </head>
        <body>
          <header>
            <h1>\(Self.escape(title))</h1>
            \(bio.isEmpty ? "" : "<p>\(Self.paragraph(bio))</p>")
            \(menu.isEmpty ? "" : "<nav aria-label=\"Collegamenti\">\n      \(menu)\n    </nav>")
          </header>
          <main>
        \(works.isEmpty ? "    <p class=\"vuoto\">I video arriveranno presto.</p>" : works)
          </main>
        </body>
        </html>

        """
    }

    private static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }
    private static func paragraph(_ text: String) -> String { escape(text).replacingOccurrences(of: "\n", with: "<br>") }
    private static func path(_ name: String) -> String {
        escape(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) ?? name)
    }

    /// Accetta solo indirizzi web e di posta: un collegamento non deve poter eseguire codice.
    static func safe(_ address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") { return text }
        if text.contains("@"), !text.contains("/"), !text.contains(":") { return "mailto:" + text }
        return text.contains(":") || !text.contains(".") ? nil : "https://" + text
    }
}

/// Conserva la pagina e i suoi video. La cartella `sito` è quella da pubblicare.
public actor PortfolioStore {
    public nonisolated let root: URL
    public init(root: URL) { self.root = root }

    public nonisolated var site: URL { root.appendingPathComponent("sito", isDirectory: true) }
    public nonisolated var videos: URL { site.appendingPathComponent("video", isDirectory: true) }
    private var file: URL { root.appendingPathComponent("pagina.json") }

    public func load() -> Portfolio {
        (try? JSONDecoder().decode(Portfolio.self, from: Data(contentsOf: file))) ?? Portfolio()
    }

    /// Salva i dati e riscrive la pagina: il sito nella cartella è sempre aggiornato.
    public func save(_ portfolio: Portfolio) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: videos, withIntermediateDirectories: true)
        try JSONEncoder().encode(portfolio).write(to: file, options: .atomic)
        try Data(portfolio.html().utf8).write(to: site.appendingPathComponent("index.html"), options: .atomic)
        let used = Set(portfolio.items.flatMap { [$0.video, $0.poster].compactMap { $0 } })
        for name in (try? fm.contentsOfDirectory(atPath: videos.path)) ?? [] where !used.contains(name) {
            try? fm.removeItem(at: videos.appendingPathComponent(name))
        }
    }

    /// Copia il video nel sito e lo mette in cima alla pagina.
    public func add(video: URL, poster: Data?, title: String, width: Int, height: Int) throws {
        try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
        let id = UUID(), name = id.uuidString.lowercased()
        let file = "\(name).\(video.pathExtension.lowercased())"
        try FileManager.default.copyItem(at: video, to: videos.appendingPathComponent(file))
        var image: String?
        if let poster {
            image = name + ".jpg"
            try poster.write(to: videos.appendingPathComponent(name + ".jpg"))
        }
        var portfolio = load()
        portfolio.items.insert(.init(id: id, title: title, video: file, poster: image, width: width, height: height), at: 0)
        try save(portfolio)
    }
}

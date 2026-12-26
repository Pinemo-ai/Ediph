import Foundation
import Testing
@testable import EditorCore

@Suite struct LibraryTests {
    @Test func foldersAndTrash() throws {
        var x = LibraryIndex(); let a = UUID(), b = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(x.addFolder(" Lavoro ") && !x.addFolder("lavoro") && !x.addFolder("  ") && x.addFolder("Famiglia") && x.folders == ["Famiglia", "Lavoro"])
        x.move(a, to: "Lavoro"); x.move(b, to: "Inesistente")
        #expect(x.placement == [a: "Lavoro"])
        x.trashed[a] = now.addingTimeInterval(-29.5 * 86_400); x.trashed[b] = now.addingTimeInterval(-30 * 86_400)
        #expect(x.daysLeft(a, now: now) == 1 && x.expired(now: now) == [b])
        #expect(try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(x)) == x)
        x.removeFolder("Lavoro")
        #expect(x.placement.isEmpty && x.trashed.count == 2)
        x.forget(a)
        #expect(x.trashed.count == 1)
    }

    @Test func anIdeaBecomesAProject() {
        let idea = Idea(title: "Lago", shots: [.init("Riva", seconds: 4), .init("Barca", seconds: 2), .init("Voce", seconds: 8)])
        let p = idea.project()
        #expect(idea.seconds == 14 && p.duration.seconds == 14 && p.name == "Lago")
        #expect(p.tracks.filter { $0.kind == .text }.flatMap(\.clips).map { $0.start.seconds } == [0, 4, 6])
    }

    @Test func thumbnailsOfTracks() throws {
        let m = EditModel.named("r2")!, media = (0..<m.slots).map { ModelMedia(MediaAsset(kind: .image, name: "\($0)", relativePath: "\($0)", duration: .zero, hasAudio: false), aspect: 1) }
        let list = try Project.make(m, name: "x", media: media).trackPrint
        #expect(list.filter { $0.row == .main }.count == m.slots && list.filter { $0.row == .over }.count == 1 && list.allSatisfy { $0.start >= 0 && $0.end <= 1.0001 && $0.end > $0.start })
        #expect(Project(name: "vuoto").trackPrint.isEmpty)
    }

    @Test func everySchemeIsReadable() {
        for s in Scheme.allCases {
            let c = s.colors
            for (a, b) in [(c.text, c.ground), (c.text, c.surface), (c.text, c.raised), (c.muted, c.raised), (c.muted, c.ground), (c.muted, c.surface), (c.accent, c.ground), (c.accent, c.surface), (c.onAccent, c.accent), (c.editorAccent, RGBA(0.05, 0.05, 0.06))] {
                #expect(Scheme.contrast(a, b) >= 4.5, "\(s) \(Scheme.contrast(a, b))")
            }
        }
        #expect(abs(Scheme.contrast(.white, .black) - 21) < 0.01)
    }

    @Test func appearanceFollowsThePhone() {
        var a = Appearance()
        #expect(a.scheme(systemIsDark: true) == .mint && a.scheme(systemIsDark: false) == .day)
        a.choose(.violet, systemIsDark: true)
        #expect(a.mode == .system && a.scheme(systemIsDark: true) == .violet && a.scheme(systemIsDark: false) == .day)
        a.choose(.sky, systemIsDark: true)
        #expect(a.mode == .light && a.scheme(systemIsDark: true) == .sky && a.dark == .violet)
    }
}

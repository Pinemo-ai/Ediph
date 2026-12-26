import Foundation

/// Punti in cui la versione base può mostrare pubblicità. Mentre si monta e durante l'esportazione, mai.
public enum AdPlacement: String, CaseIterable, Sendable {
    /// Riquadro nell'elenco dei progetti.
    case projectList
    /// Riquadro sotto il video appena esportato.
    case exportDone
    /// A tutto schermo, chiudendo un'esportazione riuscita.
    case fullScreenAfterExport
    /// A tutto schermo, tornando all'elenco dopo aver lavorato a un progetto.
    case fullScreenLeavingEditor
    /// Video guardato per scelta, in cambio di una funzione Pro.
    case unlock

    public var isFullScreen: Bool { self == .fullScreenAfterExport || self == .fullScreenLeavingEditor }
}

/// Funzione Pro sbloccata con un video, in un solo progetto.
public struct AdPass: Codable, Hashable, Sendable {
    public var feature: String
    public var project: UUID
    public var until: Date
}

/// Quando mostrarla e cosa sblocca. Sono regole pure, uguali per qualunque rete pubblicitaria.
public struct AdPolicy: Codable, Hashable, Sendable {
    public static let projectsBeforeAds = 3
    public static let rewardsPerDay = 6
    public static let passHours = 24.0
    /// Tra due annunci a tutto schermo; dopo un video guardato per scelta vale lo stesso respiro.
    public static let secondsBetweenFullScreens = 180.0
    /// Aprire e chiudere un progetto per dare un'occhiata non merita un'interruzione.
    public static let workBeforeFullScreen = 90.0

    public private(set) var exports = 0
    public private(set) var rewards: [Date] = []
    public private(set) var passes: [AdPass] = []
    public private(set) var lastFullScreen: Date?

    public init() {}

    public func allows(_ placement: AdPlacement, isPro: Bool, projects: Int = 0, worked: Double = 0, now: Date = .now) -> Bool {
        guard !isPro else { return false }
        // Il video è una scelta di chi lo guarda: si offre anche prima del primo montaggio finito.
        if placement == .unlock { return rewards.filter { now.timeIntervalSince($0) < 86_400 && $0 <= now }.count < Self.rewardsPerDay }
        // Chi prova l'app la prima volta deve innanzitutto riuscire a finire un video.
        guard exports > 0 else { return false }
        if placement.isFullScreen {
            let last = [lastFullScreen, rewards.last].compactMap { $0 }.max()
            if let last, now.timeIntervalSince(last) < Self.secondsBetweenFullScreens { return false }
            if placement == .fullScreenLeavingEditor, worked < Self.workBeforeFullScreen { return false }
        }
        return placement == .projectList ? projects >= Self.projectsBeforeAds : true
    }

    /// Le funzioni sbloccate per questo progetto.
    public func unlocked(in project: UUID, now: Date = .now) -> Set<ProFeature> {
        Set(passes.filter { $0.project == project && $0.until > now }.compactMap { ProFeature(rawValue: $0.feature) })
    }

    public mutating func recordFullScreen(now: Date = .now) { lastFullScreen = now }

    /// Un video, una funzione, un progetto.
    public mutating func recordReward(_ feature: ProFeature, in project: UUID, now: Date = .now) {
        rewards = rewards.filter { now.timeIntervalSince($0) < 86_400 } + [now]
        passes.removeAll { $0.until <= now || ($0.project == project && $0.feature == feature.rawValue) }
        passes.append(.init(feature: feature.rawValue, project: project, until: now.addingTimeInterval(Self.passHours * 3600)))
    }

    /// Le opzioni di esportazione valgono per un solo file; gli strumenti restano per tutta la durata.
    public mutating func recordExport(of project: UUID) {
        exports += 1
        passes.removeAll { pass in pass.project == project && ProFeature(rawValue: pass.feature)?.isExportOption == true }
    }
}

extension ProFeature {
    public var isExportOption: Bool { [.ultraHD, .proRes, .bitrate, .audioFormats].contains(self) }
}

import Foundation

/// Tempo esatto della timeline, espresso in "flick" (1/705.600.000 di secondo).
///
/// Un secondo contiene un numero intero di flick per 24, 25, 30, 50, 60, 120 fps, per le
/// varianti NTSC (24000/1001, 30000/1001, 60000/1001) e per l'audio a 44,1 e 48 kHz.
/// Tagli e fotogrammi quindi non accumulano mai errori di arrotondamento, come invece
/// accadrebbe con `Double`. Il valore entra nel `timescale` a 32 bit di `CMTime`.
public struct MediaTime: Hashable, Comparable, Sendable {
    public static let timescale: Int32 = 705_600_000
    public static let zero = MediaTime(ticks: 0)

    public var ticks: Int64

    public init(ticks: Int64) { self.ticks = ticks }

    public init(seconds: Double) {
        ticks = Int64((seconds * Double(Self.timescale)).rounded())
    }

    public var seconds: Double { Double(ticks) / Double(Self.timescale) }

    public static func < (a: Self, b: Self) -> Bool { a.ticks < b.ticks }
    public static func + (a: Self, b: Self) -> Self { .init(ticks: a.ticks + b.ticks) }
    public static func - (a: Self, b: Self) -> Self { .init(ticks: a.ticks - b.ticks) }
    public static func += (a: inout Self, b: Self) { a.ticks += b.ticks }
    public static prefix func - (a: Self) -> Self { .init(ticks: -a.ticks) }

    /// Moltiplica per un fattore reale arrotondando al flick più vicino.
    public func scaled(by factor: Double) -> MediaTime {
        .init(ticks: Int64((Double(ticks) * factor).rounded()))
    }

    /// Fotogramma più vicino.
    public func rounded(to rate: FrameRate) -> MediaTime {
        let frame = rate.frameDuration.ticks
        return .init(ticks: Int64((Double(ticks) / Double(frame)).rounded()) * frame)
    }

    public func clamped(_ low: MediaTime, _ high: MediaTime) -> MediaTime {
        min(max(self, low), max(low, high))
    }
}

extension MediaTime: Codable {
    public init(from decoder: any Decoder) throws {
        ticks = try decoder.singleValueContainer().decode(Int64.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(ticks)
    }
}

/// Frequenza razionale: 29,97 fps è 30000/1001, non 29.97.
public struct FrameRate: Hashable, Codable, Sendable {
    public var numerator: Int64
    public var denominator: Int64

    public init(_ numerator: Int64, _ denominator: Int64 = 1) {
        precondition(numerator > 0 && denominator > 0)
        self.numerator = numerator
        self.denominator = denominator
    }

    public static let fps24 = FrameRate(24)
    public static let fps2997 = FrameRate(30_000, 1001)
    public static let fps30 = FrameRate(30)
    public static let fps60 = FrameRate(60)

    public var frameDuration: MediaTime {
        .init(ticks: Int64(MediaTime.timescale) * denominator / numerator)
    }
    public var framesPerSecond: Double { Double(numerator) / Double(denominator) }
}

/// Intervallo semiaperto [start, end).
public struct TimeSpan: Hashable, Codable, Sendable {
    public var start: MediaTime
    public var duration: MediaTime

    public init(start: MediaTime, duration: MediaTime) {
        self.start = start
        self.duration = duration
    }
    public init(from start: MediaTime, to end: MediaTime) {
        self.init(start: start, duration: end - start)
    }

    public var end: MediaTime { start + duration }
    public func contains(_ t: MediaTime) -> Bool { t >= start && t < end }
    public func overlaps(_ o: TimeSpan) -> Bool { start < o.end && o.start < end }
}

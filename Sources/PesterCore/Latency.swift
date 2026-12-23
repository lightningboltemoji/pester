/// What a run of pings looked like, in milliseconds.
public struct Latency: Equatable, Sendable {
    /// Sorted.
    public var times: [Double]
    public var sent: Int

    public init(times: [Double], sent: Int) {
        self.times = times.sorted()
        self.sent = sent
    }

    public var lost: Int { max(0, sent - times.count) }
    public var average: Double { times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count) }
    public var worst: Double { times.last ?? 0 }

    /// The time `share` of the pings came in under.
    public func percentile(_ share: Double) -> Double {
        guard !times.isEmpty else { return 0 }
        return times[min(times.count - 1, Int(Double(times.count) * share))]
    }

    /// The share of pings that took at least 25 ms longer than the fastest one.
    public var slowShare: Double {
        guard let fastest = times.first else { return 0 }
        return Double(times.count { $0 >= fastest + 25 }) / Double(times.count)
    }

    /// Waiting on a dozing radio makes a good part of the pings slow, not the odd one.
    public var looksDozy: Bool { slowShare >= 0.05 }
}

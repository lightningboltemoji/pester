import Foundation

/// What `pester status --json` and `pester watch` print. Every key is written every time, `null`
/// included, so a reader that merges each line into what it already has never keeps a stale value.
public struct Status: Encodable, Equatable, Sendable {
    public enum State: String, Encodable, Sendable {
        case pinging, paused, stopped
        case notRunning = "not-running"
    }

    public var state: State
    /// Why it's paused.
    public var reason: Decision.Reason?
    public var link: Network.Link?
    public var intervalMS: Int
    public var onBattery: Bool
    /// What the agent says is wrong, while it's pinging.
    public var problem: String?
    public var configError: String?

    public init(config: Config, decision: Decision, agentRunning: Bool, problem: String? = nil, configError: String? = nil) {
        intervalMS = config.intervalMS
        onBattery = config.onBattery
        self.configError = configError
        switch decision {
        case .ping(let link):
            state = agentRunning ? .pinging : .notRunning
            self.link = link
            self.problem = agentRunning ? problem : nil
        case .idle(let reason):
            state = !agentRunning ? .notRunning : reason == .stopped ? .stopped : .paused
            self.reason = reason
        }
    }

    enum CodingKeys: String, CodingKey {
        case state, reason, interface, router, problem
        case intervalMS = "interval-ms"
        case onBattery = "on-battery"
        case configError = "config-error"
    }

    public func encode(to encoder: Encoder) throws {
        // `encode`, not `encodeIfPresent`: written as null rather than left out.
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encode(reason?.rawValue, forKey: .reason)
        try container.encode(link?.interface, forKey: .interface)
        try container.encode(link?.router, forKey: .router)
        try container.encode(intervalMS, forKey: .intervalMS)
        try container.encode(onBattery, forKey: .onBattery)
        try container.encode(problem, forKey: .problem)
        try container.encode(configError, forKey: .configError)
    }

    public func json(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(self)
    }
}

/// What only the agent can know, left where the CLI can read it. Written when it changes.
public struct AgentReport: Codable, Equatable, Sendable {
    public var pid: Int32
    /// The settings in effect, which aren't the ones in config.json while that can't be read.
    public var config: Config
    public var problem: String?

    public init(pid: Int32, config: Config, problem: String?) {
        self.pid = pid
        self.config = config
        self.problem = problem
    }

    public static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(components: "pester", "agent.json")

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }

    /// The report of an agent that's still running.
    public static func load() -> AgentReport? {
        guard let data = try? Data(contentsOf: url), let report = try? JSONDecoder().decode(AgentReport.self, from: data),
              kill(report.pid, 0) == 0 else { return nil }
        return report
    }
}

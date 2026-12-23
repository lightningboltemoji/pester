import Foundation
import PesterCore
import Testing

private let link = Network.Link(interface: "en0", router: "192.168.1.1")
private let onWiFi = Network(primary: .wifi, wifi: link)

@Suite struct PolicyTests {
    private func decide(_ change: (inout Config) -> Void = { _ in }, _ network: Network = onWiFi, ac: Bool = true) -> Decision {
        var config = Config()
        change(&config)
        return Policy.decide(config, network: network, onACPower: ac)
    }

    @Test func pingsTheRouterOnWiFi() {
        #expect(decide() == .ping(link))
    }

    @Test func pausesOnBatteryUnlessAllowed() {
        #expect(decide(ac: false) == .idle(.battery))
        #expect(decide({ $0.onBattery = true }, ac: false) == .ping(link))
    }

    @Test func pausesWhenThereIsNoRadioInvolved() {
        // Wi-Fi is often still connected with Ethernet plugged in; what counts is the default route.
        #expect(decide({ _ in }, Network(primary: .wired, wifi: link)) == .idle(.wired))
        #expect(decide({ _ in }, Network(primary: nil, wifi: nil)) == .idle(.offline))
        #expect(decide({ _ in }, Network(primary: .other, wifi: nil)) == .idle(.noWiFi))
    }

    @Test func keepsPingingTheWiFiRouterUnderAVPN() {
        #expect(decide({ _ in }, Network(primary: .other, wifi: link)) == .ping(link))
    }

    @Test func stoppedWins() {
        #expect(decide({ $0.enabled = false }) == .idle(.stopped))
        #expect(decide({ $0.enabled = false }, Network(primary: nil, wifi: nil), ac: false) == .idle(.stopped))
    }
}

@Suite struct ConfigTests {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    @Test(arguments: [("100", 100), ("100ms", 100), ("0.1s", 100), ("20MS", 20), ("1s", 1000)])
    func parsesIntervals(text: String, expected: Int) throws {
        #expect(try Config.parseInterval(text) == expected)
    }

    @Test(arguments: ["", "fast", "0", "-100", "19ms", "1001", "2s", "nan", "inf", "ms"])
    func rejectsBadIntervals(text: String) {
        #expect(throws: ConfigError.self) { try Config.parseInterval(text) }
    }

    @Test func missingSettingsHaveDefaults() throws {
        #expect(try decode("{}") == Config())
        #expect(try decode(#"{"interval-ms": 150}"#).intervalMS == 150)
    }

    @Test func rejectsWhatItDoesNotUnderstand() {
        #expect(throws: (any Error).self) { try decode(#"{"interval_ms": 150}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"interval-ms": 0}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"enabled": "yes"}"#) }
    }

    @Test(arguments: [
        (#"{"interval-ms": "fast"}"#, #""interval-ms" has to be a number"#),
        (#"{"on-battery": 1}"#, #""on-battery" has to be true or false"#),
        (#"{"interval_ms": 50}"#, #"unknown setting "interval_ms""#),
        (#"{"interval-ms": 5}"#, "the interval has to be between 20 and 1000 ms"),
        ("[]", "it has to be a JSON object"),
    ])
    func explainsWhatIsWrongWithTheFile(json: String, expected: String) throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "pester-\(UUID()).json")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: ConfigError.self) { try ConfigStore(url: url).read() }
        #expect(error?.description == "\(url.path) can't be read (\(expected)); fix it or delete it")
    }

    @Test func savesAndKeepsSymlinksAndNeverOverwritesABrokenFile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: "pester-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = directory.appending(component: "dotfiles.json"), linked = directory.appending(component: "config.json")
        let store = ConfigStore(url: linked)

        #expect(try store.read() == Config())
        try Data("{}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        try store.update { $0.intervalMS = 200 }
        #expect(try store.read().intervalMS == 200)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path) == real.path)

        try Data("{oops".utf8).write(to: real)
        #expect(throws: ConfigError.self) { try store.update { $0.enabled = false } }
        #expect(try String(contentsOf: real, encoding: .utf8) == "{oops")
    }
}

@Suite struct ICMPTests {
    private let echo = ICMP.Echo(id: 0xBEEF, sequence: 7, payload: [1, 2, 3])

    private func asReply(_ request: [UInt8]) -> [UInt8] {
        var reply = request
        reply[0] = 0
        (reply[2], reply[3]) = (0, 0)
        let sum = ICMP.checksum(reply)
        (reply[2], reply[3]) = (UInt8(sum >> 8), UInt8(sum & 0xFF))
        return reply
    }

    @Test func checksumMatchesTheRFCExample() {
        // RFC 1071, section 3: the sum is 0xddf2, and the checksum its complement.
        #expect(ICMP.checksum([0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]) == ~0xDDF2)
    }

    @Test func requestsHaveAValidChecksum() {
        #expect(ICMP.checksum(ICMP.request(echo)) == 0)
    }

    @Test func readsRepliesWithAndWithoutAnIPHeader() {
        let reply = asReply(ICMP.request(echo))
        #expect(ICMP.reply(in: reply) == echo)
        #expect(ICMP.reply(in: [0x45] + [UInt8](repeating: 0, count: 19) + reply) == echo)
    }

    @Test func ignoresEverythingElse() {
        #expect(ICMP.reply(in: ICMP.request(echo)) == nil)
        #expect(ICMP.reply(in: []) == nil)
        #expect(ICMP.reply(in: [0x45, 0, 0]) == nil)
        var corrupted = asReply(ICMP.request(echo))
        corrupted[8] ^= 0xFF
        #expect(ICMP.reply(in: corrupted) == nil)
    }

    @Test func pingsThisMac() throws {
        let pinger = try Pinger(address: "127.0.0.1")
        for _ in 0..<3 { try pinger.send() }
        #expect(pinger.receive(forMilliseconds: 200).count == 3)
    }
}

@Suite struct LatencyTests {
    @Test func tellsADozingRadioFromTheOddSlowPing() {
        let steady = [Double](repeating: 5, count: 99)
        #expect(!Latency(times: steady + [200], sent: 100).looksDozy)
        #expect(Latency(times: steady.prefix(60) + (1...40).map { 30 + Double($0) }, sent: 100).looksDozy)
        // A far-away host is slow every time, which isn't dozing.
        #expect(!Latency(times: [Double](repeating: 180, count: 100), sent: 100).looksDozy)
    }

    @Test func countsLosses() {
        let latency = Latency(times: [3, 1, 2], sent: 5)
        #expect(latency.lost == 2)
        #expect(latency.average == 2)
        #expect(latency.worst == 3)
        #expect(Latency(times: [], sent: 5).percentile(0.5) == 0)
    }
}

@Suite struct StatusTests {
    @Test func writesEveryKeyEvenWhenNull() throws {
        let status = Status(config: Config(), decision: .idle(.battery), agentRunning: true)
        let json = String(decoding: try status.json(), as: UTF8.self)
        #expect(json == #"{"config-error":null,"interface":null,"interval-ms":100,"on-battery":false,"problem":null,"reason":"battery","router":null,"state":"paused"}"#)
    }

    @Test func statesFollowTheAgentAndTheDecision() {
        func state(_ decision: Decision, running: Bool) -> Status.State {
            Status(config: Config(), decision: decision, agentRunning: running).state
        }
        #expect(state(.ping(link), running: true) == .pinging)
        #expect(state(.ping(link), running: false) == .notRunning)
        #expect(state(.idle(.stopped), running: true) == .stopped)
        #expect(state(.idle(.wired), running: true) == .paused)
    }
}

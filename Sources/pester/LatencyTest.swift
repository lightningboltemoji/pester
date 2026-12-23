import Foundation
import PesterCore

/// `pester test <host>`: pings another Mac about as often as someone types, which is what a dozing
/// radio on the other end shows up in. Testing the Mac this runs on wouldn't show anything: pinging
/// out wakes its own radio.
enum LatencyTest {
    static func run(host: String, count: Int) throws {
        let address = try resolve(host)
        let name = host == address ? host : "\(host) (\(address))"
        let pinger: Pinger
        do {
            pinger = try Pinger(address: address)
        } catch let error as SocketError {
            throw CLIError("can't reach \(name): \(error.reason)")
        }
        print("Pinging \(name) at typing speed: \(count) pings, about \(Int((Double(count) * 0.325).rounded())) s...")
        fflush(stdout)

        var times: [Double] = []
        var sendError: SocketError?
        for _ in 0..<count {
            // One that can't be sent is as lost as one that's never answered.
            do { try pinger.send() } catch let error as SocketError { sendError = error }
            // Uneven gaps, so pings can't fall into step with the radio's own cycle.
            times += pinger.receive(forMilliseconds: .random(in: 250...400))
        }
        // Whatever is still on its way.
        if times.count < count { times += pinger.receive(forMilliseconds: 1000) }
        let result = Latency(times: times, sent: count)

        guard !result.times.isEmpty else { 
            throw CLIError("\(name) didn't answer" + (sendError.map { " (\($0.reason))" } ?? ""))
        }
        func ms(_ value: Double) -> String { "\(Int(value.rounded())) ms" }
        print("""

              average      \(ms(result.average))
              median       \(ms(result.percentile(0.5)))
              slowest 10%  over \(ms(result.percentile(0.9)))
              worst        \(ms(result.worst))
              lost         \(result.lost) of \(result.sent)

            """)
        if result.looksDozy {
            print("""
                \(Int((result.slowShare * 100).rounded()))% of pings were held up. That's what a dozing Wi-Fi radio looks like, though a
                busy network can, too. If pester isn't running on \(host), try it there and test again.
                """)
        } else {
            print("Responsive: no sign of a dozing radio.")
        }
    }

    private static func resolve(_ host: String) throws -> String {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &list)
        defer { if let list { freeaddrinfo(list) } }
        guard status != EAI_NONAME else { throw CLIError("can't find \(host) on the network") }
        guard status == 0, let info = list?.pointee else {
            throw CLIError("can't find \(host): \(String(cString: gai_strerror(status)))")
        }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else {
            throw CLIError("can't find \(host)")
        }
        return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

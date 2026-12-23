import Foundation
import PesterCore

/// `pester test <host>`: pings another Mac about as often as someone types, which is what a dozing
/// radio on the other end shows up in. Testing the Mac this runs on wouldn't show anything: pinging
/// out wakes its own radio.
enum LatencyTest {
    static func run(host: String, count: Int) throws {
        let address = try resolve(host)
        let pinger = try Pinger(address: address)
        let name = host == address ? host : "\(host) (\(address))"
        print("Pinging \(name) at typing speed: \(count) pings, about \(Int((Double(count) * 0.325).rounded())) s...")
        fflush(stdout)

        var times: [Double] = []
        for _ in 0..<count {
            try pinger.send()
            // Uneven gaps, so pings can't fall into step with the radio's own cycle.
            times += pinger.receive(forMilliseconds: .random(in: 250...400))
        }
        // Whatever is still on its way.
        if times.count < count { times += pinger.receive(forMilliseconds: 1000) }
        let result = Latency(times: times, sent: count)

        guard !result.times.isEmpty else { throw CLIError("\(name) didn't answer") }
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

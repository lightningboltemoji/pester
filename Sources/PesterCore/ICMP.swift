import Darwin
import Dispatch

/// Just enough ICMP to ping.
public enum ICMP {
    public struct Echo: Equatable, Sendable {
        public var id: UInt16
        public var sequence: UInt16
        public var payload: [UInt8]

        public init(id: UInt16, sequence: UInt16, payload: [UInt8]) {
            self.id = id
            self.sequence = sequence
            self.payload = payload
        }
    }

    /// The internet checksum (RFC 1071). Over a packet with its checksum filled in, it's 0.
    public static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let low = index + 1 < bytes.count ? bytes[index + 1] : 0
            sum += UInt32(bytes[index]) << 8 | UInt32(low)
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    public static func request(_ echo: Echo) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0]
        for value in [echo.id, echo.sequence] { packet += [UInt8(value >> 8), UInt8(value & 0xFF)] }
        packet += echo.payload
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// The echo reply in a received packet, which macOS hands over with its IP header still on.
    public static func reply(in packet: [UInt8]) -> Echo? {
        var icmp = packet
        if let first = packet.first, first >> 4 == 4 {
            icmp = Array(packet.dropFirst(Int(first & 0xF) * 4))
        }
        guard icmp.count >= 8, icmp[0] == 0, icmp[1] == 0, checksum(icmp) == 0 else { return nil }
        return Echo(
            id: UInt16(icmp[4]) << 8 | UInt16(icmp[5]),
            sequence: UInt16(icmp[6]) << 8 | UInt16(icmp[7]),
            payload: Array(icmp[8...])
        )
    }
}

public struct SocketError: Error, CustomStringConvertible {
    public var call: String
    public var code: Int32

    /// "No route to host".
    public var reason: String { String(cString: strerror(code)) }
    public var description: String { "\(call): \(reason)" }
}

/// Pings one IPv4 address from an unprivileged ICMP socket, which macOS allows without root.
public final class Pinger {
    private let descriptor: Int32
    /// Every ICMP socket can see every reply, `ping`'s included, so ours carry a cookie.
    private let id = UInt16.random(in: .min ... .max)
    private let cookie: [UInt8] = (0..<8).map { _ in .random(in: .min ... .max) }
    private var sequence: UInt16 = 0
    private var sentAt: [UInt16: UInt64] = [:]

    /// With `interface`, packets only ever leave through it, whatever the routing table says.
    public init(address: String, interface: String? = nil) throws {
        descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else { throw SocketError(call: "socket", code: errno) }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)

        if let interface {
            var index = if_nametoindex(interface)
            guard index != 0, setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout.size(ofValue: index))) == 0
            else { throw SocketError(call: interface, code: errno) }
        }

        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { throw SocketError(call: address, code: EINVAL) }
        let connected = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw SocketError(call: "connect", code: errno) }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    public func send() throws {
        sequence &+= 1
        let packet = ICMP.request(.init(id: id, sequence: sequence, payload: cookie))
        sentAt[sequence] = DispatchTime.now().uptimeNanoseconds
        sentAt[sequence &- 256] = nil
        guard Darwin.send(descriptor, packet, packet.count, 0) == packet.count else {
            let code = errno
            sentAt[sequence] = nil
            throw SocketError(call: "send", code: code)
        }
    }

    /// Round trips, in milliseconds, of the replies that have arrived since the last call.
    public func receive() -> [Double] {
        var times: [Double] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = recv(descriptor, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return times }
            guard let echo = ICMP.reply(in: Array(buffer[..<count])), echo.id == id, echo.payload == cookie,
                  let sent = sentAt.removeValue(forKey: echo.sequence) else { continue }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - sent) / 1_000_000)
        }
    }

    /// Collects replies as they arrive for this long.
    public func receive(forMilliseconds duration: Double) -> [Double] {
        var times: [Double] = []
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(duration * 1_000_000)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < end else { return times }
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            _ = poll(&event, 1, Int32((end - now + 999_999) / 1_000_000))
            times += receive()
        }
    }
}

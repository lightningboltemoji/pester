import Foundation
import SystemConfiguration

/// What the Mac is connected through right now, as far as keeping the Wi-Fi radio awake goes.
public struct Network: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case wifi
        /// Ethernet, a USB adapter, a tethered phone.
        case wired
        /// Not hardware: a VPN tunnel, most often.
        case other
    }

    public struct Link: Equatable, Sendable {
        public var interface: String
        public var router: String

        public init(interface: String, router: String) {
            self.interface = interface
            self.router = router
        }
    }

    /// What the default route goes through; nil when offline.
    public var primary: Kind?
    /// The Wi-Fi connection and its own router, even when a VPN has the default route.
    public var wifi: Link?

    public init(primary: Kind?, wifi: Link?) {
        self.primary = primary
        self.wifi = wifi
    }
}

/// Reads `Network` from configd. Cheap enough to do every second, since it remembers what kind of
/// interface each name is (asking for that enumerates hardware).
public final class NetworkMonitor {
    private let store = SCDynamicStoreCreate(nil, "pester" as CFString, nil, nil)
    private var kinds: [String: Network.Kind] = [:]

    public init() {}

    public func current() -> Network {
        guard let store else { return Network(primary: nil, wifi: nil) }
        let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = (global?["PrimaryInterface"] as? String).map(kind)

        let pattern = ["State:/Network/Service/[^/]+/IPv4"] as CFArray
        let services = SCDynamicStoreCopyMultiple(store, nil, pattern) as? [String: [String: Any]] ?? [:]
        let wifi = services.sorted { $0.key < $1.key }.lazy.compactMap { _, service -> Network.Link? in
            guard let interface = service["InterfaceName"] as? String, self.kind(of: interface) == .wifi,
                  let router = service["Router"] as? String else { return nil }
            return Network.Link(interface: interface, router: router)
        }.first
        return Network(primary: primary, wifi: wifi)
    }

    private func kind(of name: String) -> Network.Kind {
        if let kind = kinds[name] { return kind }
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            let isWiFi = SCNetworkInterfaceGetInterfaceType(interface) == kSCNetworkInterfaceTypeIEEE80211
            kinds[name] = isWiFi ? .wifi : .wired
        }
        let kind = kinds[name] ?? .other
        kinds[name] = kind
        return kind
    }
}

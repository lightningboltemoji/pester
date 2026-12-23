import IOKit.ps

/// Whether to ping right now, and if not, why not.
public enum Decision: Equatable, Sendable {
    case ping(Network.Link)
    case idle(Reason)

    public enum Reason: String, Sendable {
        case stopped, offline, wired, battery
        case noWiFi = "no-wifi"
    }
}

public enum Policy {
    public static func decide(_ config: Config, network: Network, onACPower: Bool) -> Decision {
        guard config.enabled else { return .idle(.stopped) }
        guard let primary = network.primary else { return .idle(.offline) }
        // Traffic arrives over the wire, so there's no radio to keep awake.
        guard primary != .wired else { return .idle(.wired) }
        guard let wifi = network.wifi else { return .idle(.noWiFi) }
        guard onACPower || config.onBattery else { return .idle(.battery) }
        return .ping(wifi)
    }
}

public enum Power {
    /// True on a desktop Mac, too.
    public static var isOnAC: Bool {
        IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited
    }
}

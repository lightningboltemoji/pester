import Foundation

/// The contents of config.json. Anything left out has its default.
public struct Config: Equatable, Sendable {
    /// Below this it's just noise; above it a radio has long since dozed off.
    public static let intervalRange = 20...1000

    public var enabled = true
    public var intervalMS = 100
    /// Whether to keep pinging on battery.
    public var onBattery = false

    public init() {}

    /// "100", "100ms" or "0.1s", in milliseconds.
    public static func parseInterval(_ text: String) throws -> Int {
        let lowered = text.lowercased()
        let milliseconds: Double?
        if lowered.hasSuffix("ms") {
            milliseconds = Double(lowered.dropLast(2))
        } else if lowered.hasSuffix("s") {
            milliseconds = Double(lowered.dropLast()).map { $0 * 1000 }
        } else {
            milliseconds = Double(lowered)
        }
        guard let milliseconds, milliseconds.isFinite else {
            throw ConfigError.invalid("\"\(text)\" isn't an interval; try 100ms")
        }
        return try checkInterval(milliseconds.rounded())
    }

    static func checkInterval(_ milliseconds: Double) throws -> Int {
        guard Double(intervalRange.lowerBound)...Double(intervalRange.upperBound) ~= milliseconds else {
            throw ConfigError.invalid("the interval has to be between \(intervalRange.lowerBound) and \(intervalRange.upperBound) ms")
        }
        return Int(milliseconds)
    }
}

extension Config: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
        case intervalMS = "interval-ms"
        case onBattery = "on-battery"
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        // A misspelled setting would otherwise be ignored now and dropped by the next write.
        for key in try decoder.container(keyedBy: AnyKey.self).allKeys where CodingKeys(stringValue: key.stringValue) == nil {
            throw ConfigError.invalid("unknown setting \"\(key.stringValue)\"")
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        onBattery = try container.decodeIfPresent(Bool.self, forKey: .onBattery) ?? false
        if let interval = try container.decodeIfPresent(Double.self, forKey: .intervalMS) {
            intervalMS = try Config.checkInterval(interval.rounded())
        }
    }
}

public enum ConfigError: Error, CustomStringConvertible {
    case invalid(String)
    case unreadable(URL, Error)

    public var description: String {
        switch self {
        case .invalid(let message): message
        case .unreadable(let url, let error): "\(url.path) can't be read (\(Self.explain(error))); fix it or delete it"
        }
    }

    /// One line a person editing the file can act on, rather than DecodingError's dump.
    private static func explain(_ error: Error) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "" : " at \"\(path)\""
        }
        switch error {
        case let error as ConfigError:
            return error.description
        case DecodingError.dataCorrupted(let context):
            let underlying = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return (underlying ?? context.debugDescription) + path(context)
        case DecodingError.typeMismatch(let type, let context):
            guard let setting = context.codingPath.last?.stringValue else { return "it has to be a JSON object" }
            return "\"\(setting)\" has to be \(type == Bool.self ? "true or false" : "a number")"
        default:
            return error.localizedDescription
        }
    }
}

/// config.json, in $XDG_CONFIG_HOME/pester (~/.config/pester by default). The CLI writes it; the
/// agent reads it every second, so hand edits apply straight away.
public struct ConfigStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static let standard = ConfigStore(url: configDirectory.appending(components: "pester", "config.json"))

    /// $XDG_CONFIG_HOME, or ~/.config.
    public static var configDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(component: ".config", directoryHint: .isDirectory)
    }

    /// A missing file means the defaults. A file that can't be parsed is an error, so nothing
    /// overwrites it.
    public func read() throws -> Config {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return Config()
        } catch {
            throw ConfigError.unreadable(url, error)
        }
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch {
            throw ConfigError.unreadable(url, error)
        }
    }

    @discardableResult
    public func update(_ change: (inout Config) -> Void) throws -> Config {
        var config = try read()
        change(&config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config) + Data("\n".utf8)
        // An atomic write renames a new file into place, which would replace a symlink (as dotfiles
        // managers make) with a plain file. Write where the link points instead.
        let target = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        return config
    }
}

import Foundation

/// The per-user LaunchAgent that runs `pester daemon`. Nothing it does needs root.
enum LaunchAgent {
    static let label = "zip.tanner.pester"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(components: "Library", "LaunchAgents", "\(label).plist")
    }

    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(components: "Library", "Logs", "pester.log")
    }

    private static var domain: String { "gui/\(getuid())" }

    static var isRunning: Bool {
        let (status, output) = launchctl(["print", "\(domain)/\(label)"])
        return status == 0 && output.contains("state = running")
    }

    /// Returns false when the agent was already registered with this exact plist and was only
    /// restarted.
    static func install(executable: String) throws -> Bool {
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "LimitLoadToSessionType": "Aqua",
            // Don't let the ping timer get throttled or coalesced: a late ping is a dozing radio.
            "ProcessType": "Interactive",
            "ThrottleInterval": 2,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        // launchd doesn't pass on the shell's environment. Hand the agent $XDG_CONFIG_HOME so it
        // reads the same config.json as the CLI, but only when it isn't the default anyway, so
        // the plist (and the login item macOS has on record) doesn't change for nothing.
        let defaultConfig = FileManager.default.homeDirectoryForCurrentUser.appending(component: ".config").path
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty,
           URL(fileURLWithPath: xdg).standardizedFileURL.path != defaultConfig {
            plist["EnvironmentVariables"] = ["XDG_CONFIG_HOME": xdg]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let service = "\(domain)/\(label)"
        let isLoaded = launchctl(["print", service]).0 == 0

        // Same plist and already loaded: just restart it onto the new binary. Rewriting the plist
        // or bootstrapping it again registers it with Background Task Management again, which can
        // post another "can run in the background" notification.
        if isLoaded, (try? Data(contentsOf: plistURL)) == data {
            let (status, output) = launchctl(["kickstart", "-k", service])
            guard status == 0 else { throw launchctlError("kickstart", status, output) }
            return false
        }

        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: plistURL, options: .atomic)
        if isLoaded { _ = launchctl(["bootout", service]) }
        _ = launchctl(["enable", service])
        let (status, output) = launchctl(["bootstrap", domain, plistURL.path])
        guard status == 0 else { throw launchctlError("bootstrap", status, output) }
        return true
    }

    private static func launchctlError(_ command: String, _ status: Int32, _ output: String) -> CLIError {
        CLIError("launchctl \(command) failed (\(status)): \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    /// The executable the installed plist runs, if there is one.
    static var program: String? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String]
        else { return nil }
        return arguments.first
    }

    /// The plist goes first: when the agent removes itself, booting it out stops this process.
    static func uninstall() {
        try? FileManager.default.removeItem(at: plistURL)
        _ = launchctl(["bootout", "\(domain)/\(label)"])
    }

    private static func launchctl(_ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

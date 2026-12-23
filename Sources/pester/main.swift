import Foundation
import PesterCore

struct CLIError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

let usage = """
    usage: pester [command]

      status               show what it's doing (the default)
      status --json        the same, as JSON, for scripts (fields in the README)
      watch                that JSON as one line, then a line whenever it changes
      start                ping whenever it makes sense to, from now on
      stop                 don't ping, until `pester start`
      set interval <time>  how often to ping, e.g. 100ms
      set battery on|off   whether to ping on battery, too (off by default)
      test <host>          measure how responsive another Mac is, at typing speed
      install              install and start the background agent (LaunchAgent)
      uninstall            stop and remove it
      daemon               run in the foreground (what the LaunchAgent runs)
      --version            show the version

    Over Wi-Fi, a MacBook makes a good client and a bad server: its radio dozes between packets, so
    whatever is sent to it has to wait, even while it's awake and busy. pester keeps the radio up by
    pinging the router. Run it on the Mac you connect to, not the one you're typing on.

    Settings are saved in $XDG_CONFIG_HOME/pester/config.json (~/.config/pester/config.json by
    default), which you can edit by hand.
    """

let store = ConfigStore.standard

func describe(_ reason: Decision.Reason) -> String {
    switch reason {
    case .stopped: "stopped (`pester start` to resume)"
    case .offline: "no network"
    case .wired: "on a wired connection, so there's no radio to keep awake"
    case .battery: "on battery (`pester set battery on` to ping anyway)"
    case .noWiFi: "not on Wi-Fi"
    }
}

func currentStatus() -> Status {
    let agentRunning = LaunchAgent.isRunning
    let report = agentRunning ? AgentReport.load() : nil
    var config = Config()
    var configError: String?
    do {
        config = try store.read()
    } catch {
        // The agent carries on with the settings from before.
        if let report { config = report.config }
        configError = "\(error)"
    }
    return Status(
        config: config,
        decision: Policy.decide(config, network: NetworkMonitor().current(), onACPower: Power.isOnAC),
        agentRunning: agentRunning,
        problem: report?.problem,
        configError: configError
    )
}

func showStatus() {
    let status = currentStatus()
    switch status.state {
    case .pinging:
        print("Pinging \(status.link!.router) over \(status.link!.interface) every \(status.intervalMS) ms.")
    case .paused, .stopped:
        print("Not pinging: \(describe(status.reason!)).")
    case .notRunning:
        print("Not running: `pester install` starts it in the background.")
    }
    if let problem = status.problem { print("problem: \(problem)") }
    if let error = status.configError { print("warning: \(error)") }
}

func setInterval(_ text: String) throws {
    let interval = try Config.parseInterval(text)
    try store.update { $0.intervalMS = interval }
    print("Interval set to \(interval) ms.")
    noteIfNotRunning()
}

func setBattery(_ text: String) throws {
    guard ["on", "off"].contains(text) else { throw CLIError("`set battery` takes on or off") }
    try store.update { $0.onBattery = text == "on" }
    print(text == "on" ? "Will keep pinging on battery." : "Will pause on battery.")
    noteIfNotRunning()
}

func setEnabled(_ enabled: Bool) throws {
    try store.update { $0.enabled = enabled }
    if enabled { showStatusSoon() } else { print("Stopped, until `pester start`.") }
}

func showStatusSoon() {
    // The agent picks the change up within a second.
    if LaunchAgent.isRunning { Thread.sleep(forTimeInterval: 1.2) }
    showStatus()
}

func noteIfNotRunning() {
    if !LaunchAgent.isRunning { print("It isn't running yet: `pester install` starts it.") }
}

func install() throws {
    // The path this was run by, not where it leads: Homebrew's `bin/pester` is a symlink into a
    // versioned directory that `brew upgrade` deletes, so the LaunchAgent has to name the symlink.
    guard let executable = Bundle.main.executableURL?.path else {
        throw CLIError("couldn't work out where this pester binary is")
    }
    if try LaunchAgent.install(executable: executable) {
        print("Installed: \(LaunchAgent.plistURL.path)")
        print("Runs:      \(executable)")
        print("Logs:      \(LaunchAgent.logURL.path)")
        print("If macOS asks whether pester can find devices on your local network, allow it: that's the router.")
    } else {
        print("Restarted: \(executable)")
    }
    if (try? store.read())?.enabled == false { print("It's stopped, though: `pester start` to resume.") }
    if URL(fileURLWithPath: executable).resolvingSymlinksInPath().path.contains("/.build/") {
        print("Note: it runs straight from the build directory, so `swift package clean` will uninstall it.")
    }
}

func uninstall() {
    LaunchAgent.uninstall()
    try? FileManager.default.removeItem(at: AgentReport.url.deletingLastPathComponent())
    print("Stopped and removed. Your settings are still in \(store.url.path).")
}

/// From the Info.plist `make` links into the binary; a plain `swift build` has none.
var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
}

let arguments = Array(CommandLine.arguments.dropFirst())

/// What's wrong with arguments that don't make a command.
func misuse(_ arguments: [String]) -> String {
    let command = arguments[0]
    switch command {
    case "set": return "usage: pester set interval <time>, or pester set battery on|off"
    case "test": return "usage: pester test <host>"
    case "status", "watch", "start", "stop", "install", "uninstall", "daemon", "help":
        return "pester: \(command) doesn't take \"\(arguments[1...].joined(separator: " "))\"; see `pester help`"
    default: return "pester: unknown command \"\(command)\"; see `pester help`"
    }
}

func fail(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

do {
    switch arguments {
    case [], ["status"]: showStatus()
    case ["status", "--json"], ["--json"]:
        FileHandle.standardOutput.write(try currentStatus().json(pretty: true) + Data("\n".utf8))
    case ["watch"]: MainActor.assumeIsolated { Watch().run() }
    case ["start"]: try setEnabled(true)
    case ["stop"]: try setEnabled(false)
    case ["install"]: try install()
    case ["uninstall"]: uninstall()
    case ["daemon"]: MainActor.assumeIsolated { Daemon().run() }
    case ["help"], ["-h"], ["--help"]: print(usage)
    case ["--version"], ["version"]: print("pester \(version)")
    default:
        switch (arguments.first, arguments.count) {
        case ("set", 3) where arguments[1] == "interval": try setInterval(arguments[2])
        case ("set", 3) where arguments[1] == "battery": try setBattery(arguments[2])
        case ("test", 2): try LatencyTest.run(host: arguments[1], count: 100)
        default: fail(misuse(arguments), status: 2)
        }
    }
} catch {
    fail("pester: \(error)", status: 1)
}

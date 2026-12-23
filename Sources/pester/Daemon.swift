import Foundation
import PesterCore

/// What the LaunchAgent runs: pings the router often enough that the Wi-Fi radio never dozes off.
/// Once a second it rereads the config, the network and the power source, and applies `Policy`.
@MainActor
final class Daemon {
    private let store: ConfigStore
    private let network = NetworkMonitor()
    /// The last config that could be read, which stays in effect while config.json is broken.
    private var config = Config()
    private var configError: String?
    private var decision: Decision?
    private var intervalMS = 0

    private var checkTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    private var pinger: Pinger?
    private var pingingSince: UInt64 = 0
    private var lastReply: UInt64 = 0
    private var sendError: String?
    private var report: AgentReport?

    /// The file this was started from, as found through the path launchd ran (a symlink, under
    /// Homebrew), so a binary replaced by an upgrade can be noticed.
    private let startedFrom = Bundle.main.executablePath.flatMap(FileID.init(path:))
    private var missingSince: UInt64?
    /// How long the path can be missing before it counts as uninstalled. An upgrade puts the new
    /// binary in place within a second or two.
    private static let uninstalledAfter: UInt64 = 30 * NSEC_PER_SEC
    private let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init(store: ConfigStore = .standard) { self.store = store }

    func run() -> Never {
        log("started (pid \(getpid()), \(Bundle.main.executablePath ?? "?"))")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { MainActor.assumeIsolated { self.check() } }
        timer.resume()
        checkTimer = timer
        CFRunLoopRun()
        exit(0)
    }

    private func check() {
        uninstallIfDeleted()
        restartIfReplaced()
        loadConfig()
        let decision = Policy.decide(config, network: network.current(), onACPower: Power.isOnAC)
        if decision != self.decision || config.intervalMS != intervalMS {
            self.decision = decision
            intervalMS = config.intervalMS
            apply(decision)
        } else if case .ping(let link) = decision, pinger == nil {
            // The socket couldn't be opened last time.
            startPinging(link)
        }
        reportProblem()
    }

    private func apply(_ decision: Decision) {
        pingTimer?.cancel()
        pingTimer = nil
        pinger = nil
        // A new network starts with a clean slate.
        sendError = nil
        pingingSince = DispatchTime.now().uptimeNanoseconds
        switch decision {
        case .ping(let link):
            log("pinging \(link.router) over \(link.interface) every \(intervalMS) ms")
            startPinging(link)
        case .idle(let reason):
            log("not pinging: \(describe(reason))")
        }
    }

    private func startPinging(_ link: Network.Link) {
        lastReply = DispatchTime.now().uptimeNanoseconds
        do {
            pinger = try Pinger(address: link.router, interface: link.interface)
        } catch {
            sendError = "\(error)"
            return
        }
        sendError = nil
        // Strict: macOS would otherwise be free to batch these up with other timers to save power,
        // which is exactly the kind of nap this is here to prevent.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(intervalMS), leeway: .nanoseconds(0))
        timer.setEventHandler { MainActor.assumeIsolated { self.ping() } }
        timer.resume()
        pingTimer = timer
    }

    private func ping() {
        guard let pinger else { return }
        if !pinger.receive().isEmpty { lastReply = DispatchTime.now().uptimeNanoseconds }
        do {
            try pinger.send()
            sendError = nil
        } catch {
            sendError = "\(error)"
        }
    }

    /// Tells the CLI (and the log) when pings aren't getting through. It keeps trying regardless.
    private func reportProblem() {
        var problem: String?
        let now = DispatchTime.now().uptimeNanoseconds
        // A few seconds' grace, since a network that just came up can take a moment to work.
        if case .ping(let link) = decision, now - pingingSince > 5 * NSEC_PER_SEC {
            if let sendError {
                problem = "can't ping \(link.router) (\(sendError)). If Wi-Fi is working, allow pester in System Settings > Privacy & Security > Local Network"
            } else if now - lastReply > 5 * NSEC_PER_SEC {
                problem = "\(link.router) isn't answering pings"
            }
        }
        let report = AgentReport(pid: getpid(), problem: problem)
        guard report != self.report else { return }
        if let problem {
            log(problem)
        } else if self.report?.problem != nil {
            log("pings are getting through again")
        }
        self.report = report
        // One run by hand has its output to read, and would hide what the real agent says.
        guard getppid() == 1 else { return }
        do { try report.save() } catch { log("couldn't save \(AgentReport.url.path): \(error)") }
    }

    private func loadConfig() {
        do {
            config = try store.read()
            if configError != nil { log("\(store.url.path) is readable again") }
            configError = nil
        } catch {
            let message = "\(error); keeping the settings from before"
            if message != configError { log(message) }
            configError = message
        }
    }

    /// `brew upgrade` (or `make install`) puts a new binary where launchd runs this one from. Exit,
    /// and launchd's KeepAlive starts the new one, rather than running old code until next login.
    private func restartIfReplaced() {
        guard let startedFrom, let path = Bundle.main.executablePath,
              let current = FileID(path: path), current != startedFrom else { return }
        log("\(path) has been replaced; exiting to be restarted onto it")
        exit(0)
    }

    /// The binary going missing is either an upgrade, which `restartIfReplaced` follows, or an
    /// uninstall: `brew uninstall`, or deleting it. Then this cleans up after itself, rather than
    /// have launchd keep trying to start a binary that isn't there.
    private func uninstallIfDeleted() {
        guard let path = Bundle.main.executablePath else { return }
        guard FileID(path: path) == nil else {
            if missingSince != nil { log("\(path) is back") }
            missingSince = nil
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        guard let since = missingSince else {
            missingSince = now
            log("\(path) is gone; the agent removes itself if it's still gone in \(Self.uninstalledAfter / NSEC_PER_SEC) s")
            return
        }
        guard now - since >= Self.uninstalledAfter else { return }
        // One run by hand from a deleted build isn't the installed one, so it leaves that be.
        if let program = LaunchAgent.program, program != path {
            log("\(path) is still gone; exiting (the installed agent is \(program))")
            exit(0)
        }
        log("\(path) is still gone, so pester was uninstalled; removing the agent")
        LaunchAgent.uninstall()
        exit(0)
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("\(timestamp.string(from: Date())) \(message)\n".utf8))
    }
}

/// Which file a path leads to, following symlinks. A path that's missing, as it briefly is in the
/// middle of an upgrade, has none.
struct FileID: Equatable {
    var device: dev_t
    var inode: ino_t

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

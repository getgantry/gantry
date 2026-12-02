import Foundation
import Network
import OSLog
import SystemConfiguration

/// The real probes: `container` CLI, `sysctl`, a TCP connection and the
/// unified log of this app process.
public struct LiveDiagnosticsProbes: DiagnosticsProbes {
    public static let logSubsystem = "com.andrewkomkov.Gantry"

    public init() {}

    public func system() async -> DiagnosticsSnapshot.System {
        var names = [ProcessInfo.processInfo.hostName]
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String? { names.append(name) }
        return DiagnosticsSnapshot.System(
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: Self.sysctlString("hw.model") ?? "?",
            architecture: Self.machine(),
            userName: NSUserName(),
            computerNames: names.filter { !$0.isEmpty && $0 != "localhost" }
        )
    }

    public func appleSections(cliOverride: String?) async -> [DiagnosticsSnapshot.Section] {
        guard let cli = AppleContainerControl.cliPath(override: cliOverride) else {
            return [.init("container CLI", "Not installed.")]
        }
        var sections: [DiagnosticsSnapshot.Section] = []
        func command(_ arguments: [String]) async -> DiagnosticsSnapshot.Section {
            let result = await AppleContainerControl.run(cli, arguments)
            var text = AppleContainerControl.stripANSI(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.exitCode != 0 {
                let stderr = AppleContainerControl.stripANSI(result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                text += (text.isEmpty ? "" : "\n") + "exit \(result.exitCode)" + (stderr.isEmpty ? "" : ": \(stderr)")
            }
            return .init("container " + arguments.joined(separator: " "), text)
        }
        sections.append(await command(["--version"]))
        sections.append(await command(["system", "status", "--format", "json"]))
        let status = try? await AppleContainerControl.systemStatus(cliOverride: cliOverride)
        let appRoot = status?.appRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let architecture: AppleKernelArchitecture = Self.machine() == "arm64" ? .arm64 : .amd64
        let kernel = AppleContainerControl.defaultKernel(appRoot: appRoot, architecture: architecture)
        sections.append(.init("Default kernel (\(architecture.rawValue))", kernel.kernelFile.map { "installed: \($0)" } ?? "not installed"))
        if status?.isRunning == true {
            sections.append(await command(["builder", "status", "--format", "json"]))
            sections.append(await command(["system", "df", "--format", "json"]))
        } else {
            sections.append(.init("Builder and disk use", "Not read: the services are not running."))
        }
        return sections
    }

    public func portIsOpen(host: String, port: Int, timeout: Duration) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let once = ResumeOnce<Bool>()
        let result = await withCheckedContinuation { continuation in
            once.set(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(true)
                case .failed, .waiting, .cancelled: once.resume(false)
                default: break
                }
            }
            connection.start(queue: .global())
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(false)
            }
        }
        connection.cancel()
        return result
    }

    public func logEntries(since: Date) async throws -> [DiagnosticsSnapshot.LogEntry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", Self.logSubsystem)
        let entries = try store.getEntries(at: store.position(date: since), matching: predicate)
        return entries.compactMap { entry in
            guard let log = entry as? OSLogEntryLog else { return nil }
            return DiagnosticsSnapshot.LogEntry(
                date: log.date, level: Self.levelName(log.level), category: log.category, message: log.composedMessage
            )
        }
    }

    static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        default: "default"
        }
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func machine() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

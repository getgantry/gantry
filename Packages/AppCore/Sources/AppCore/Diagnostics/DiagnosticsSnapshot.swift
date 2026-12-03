import Foundation

/// The raw data of a diagnostics report, before redaction. The report text
/// is in English for the maintainers; only the sheet around it is localized.
public struct DiagnosticsSnapshot: Sendable, Equatable {
    public struct App: Sendable, Equatable {
        public var version: String
        public var build: String

        public init(version: String, build: String) {
            self.version = version
            self.build = build
        }

        /// The version and build from the main bundle.
        public static var current: App {
            let info = Bundle.main.infoDictionary ?? [:]
            return App(
                version: info["CFBundleShortVersionString"] as? String ?? "?",
                build: info["CFBundleVersion"] as? String ?? "?"
            )
        }
    }

    public struct System: Sendable, Equatable {
        public var macOS: String
        public var hardwareModel: String
        public var architecture: String
        /// The login name of the user, masked in every text of the report.
        public var userName: String
        /// The computer name and the local host name, masked unless host
        /// names are included.
        public var computerNames: [String]

        public init(macOS: String, hardwareModel: String, architecture: String, userName: String, computerNames: [String]) {
            self.macOS = macOS
            self.hardwareModel = hardwareModel
            self.architecture = architecture
            self.userName = userName
            self.computerNames = computerNames
        }
    }

    public enum HostKind: String, Sendable, Equatable {
        case localDocker = "Docker (local)"
        case sshDocker = "Docker over SSH"
        case appleContainer = "Apple container"
    }

    public enum Reachability: String, Sendable, Equatable {
        case reachable, unreachable, unknown
    }

    /// One titled block of a host file, for example the output of a command.
    public struct Section: Sendable, Equatable {
        public var title: String
        public var body: String

        public init(_ title: String, _ body: String) {
            self.title = title
            self.body = body
        }
    }

    public struct Host: Sendable, Equatable {
        public var name: String
        public var kind: HostKind
        public var reachability: Reachability
        /// The session status in a few words, for example "Connected (29.1.3)".
        public var status: String
        /// The SSH host and user. They are masked; the identity file is never kept.
        public var sshHost: String?
        public var sshUser: String?
        /// Other names of the host that the engine reports, for example the
        /// `Name` of Docker `/info`. They are masked like the host name.
        public var otherNames: [String]
        public var sections: [Section]

        public init(
            name: String, kind: HostKind, reachability: Reachability, status: String,
            sshHost: String? = nil, sshUser: String? = nil, otherNames: [String] = [], sections: [Section] = []
        ) {
            self.name = name
            self.kind = kind
            self.reachability = reachability
            self.status = status
            self.sshHost = sshHost
            self.sshUser = sshUser
            self.otherNames = otherNames
            self.sections = sections
        }
    }

    public struct LogEntry: Sendable, Equatable {
        public var date: Date
        public var level: String
        public var category: String
        public var message: String
        public var processID: Int?

        public init(date: Date, level: String, category: String, message: String, processID: Int? = nil) {
            self.date = date
            self.level = level
            self.category = category
            self.message = message
            self.processID = processID
        }
    }

    public struct Operation: Sendable, Equatable {
        public var kind: String
        public var title: String
        public var hostName: String?
        /// `succeeded`, `failed` or `cancelled`.
        public var state: String
        public var error: String?
        public var startedAt: Date
        public var finishedAt: Date?

        public init(
            kind: String, title: String, hostName: String?, state: String,
            error: String? = nil, startedAt: Date, finishedAt: Date?
        ) {
            self.kind = kind
            self.title = title
            self.hostName = hostName
            self.state = state
            self.error = error
            self.startedAt = startedAt
            self.finishedAt = finishedAt
        }

        public var isFailure: Bool { state == "failed" }
    }

    public var createdAt: Date
    public var app: App
    public var system: System
    public var hosts: [Host]
    public var logEntries: [LogEntry]
    /// Why the log has no entries, when it could not be read.
    public var logProblem: String?
    public var operations: [Operation]

    public init(
        createdAt: Date, app: App, system: System, hosts: [Host],
        logEntries: [LogEntry] = [], logProblem: String? = nil, operations: [Operation] = []
    ) {
        self.createdAt = createdAt
        self.app = app
        self.system = system
        self.hosts = hosts
        self.logEntries = logEntries
        self.logProblem = logProblem
        self.operations = operations
    }
}

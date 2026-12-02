import Foundation

/// Translates `container` CLI JSON (apple/container) into the Docker Engine
/// API shapes the rest of the app already decodes.
///
/// All functions are pure: they take the CLI's JSON bytes and return Docker
/// API JSON bytes, so the whole layer is unit-testable without spawning the
/// CLI. Input parsing is tolerant — apple/container's JSON schema is not
/// versioned, so unknown/missing fields degrade to defaults instead of
/// failing the whole list.
enum AppleContainerJSON {
    /// Seconds between the Unix epoch and Foundation's reference date —
    /// apple/container serializes dates as `timeIntervalSinceReferenceDate`.
    static let appleEpochOffset: Double = 978_307_200

    // MARK: - Generic helpers

    static func object(_ any: Any?) -> [String: Any] {
        any as? [String: Any] ?? [:]
    }

    static func array(_ any: Any?) -> [[String: Any]] {
        (any as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    static func string(_ any: Any?) -> String {
        any as? String ?? ""
    }

    static func int64(_ any: Any?) -> Int64 {
        switch any {
        case let value as Int64: value
        case let value as Int: Int64(value)
        case let value as Double: Int64(value)
        case let value as NSNumber: value.int64Value
        default: 0
        }
    }

    static func double(_ any: Any?) -> Double? {
        switch any {
        case let value as Double: value
        case let value as Int: Double(value)
        case let value as NSNumber: value.doubleValue
        default: nil
        }
    }

    /// Converts an apple/container date to Unix seconds. The CLI emits a numeric
    /// seconds-since-2001 value in 0.12 and an RFC 3339 string in 1.0; both are
    /// accepted.
    static func unixSeconds(fromAppleDate value: Any?) -> Int64 {
        if let text = value as? String {
            guard let date = parseISO(text) else { return 0 }
            return Int64(date.timeIntervalSince1970)
        }
        guard let seconds = double(value) else { return 0 }
        return Int64(seconds + appleEpochOffset)
    }

    /// Converts an apple/container date to an RFC 3339 string ("" when absent).
    /// A 1.0 ISO string passes through; a 0.12 numeric value is formatted.
    static func iso8601(fromAppleDate value: Any?) -> String {
        if let text = value as? String { return text.isEmpty ? "" : text }
        guard let seconds = double(value) else { return "" }
        let date = Date(timeIntervalSinceReferenceDate: seconds)
        return isoFormatter.string(from: date)
    }

    /// Parses an RFC 3339 timestamp, tolerating fractional seconds.
    private static func parseISO(_ text: String) -> Date? {
        if let date = isoFormatter.date(from: text) { return date }
        return isoFractionalFormatter.date(from: text)
    }

    // ISO8601DateFormatter is documented thread-safe.
    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    // MARK: - Version-tolerant field access

    /// Returns the resource's configuration sub-object, tolerating its key name
    /// across CLI versions: 1.0 nests config under `configuration`, while 0.12
    /// used `config` (networks) or no wrapper at all (images, volumes).
    static func configuration(_ element: [String: Any]) -> [String: Any] {
        if let nested = element["configuration"] as? [String: Any] { return nested }
        if let nested = element["config"] as? [String: Any] { return nested }
        return [:]
    }

    /// Looks a key up in the resource's `configuration`/`config` wrapper first
    /// (1.0), then falls back to the element itself (0.12's flat shape).
    static func field(_ element: [String: Any], _ key: String) -> Any? {
        let config = configuration(element)
        if let value = config[key] { return value }
        return element[key]
    }

    static func encode(_ json: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    static func decode(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data)
    }

    // MARK: - State mapping

    /// apple/container reports "running" / "stopped" (plus transitional
    /// states); Docker's enum is richer. Anything stopped-like maps to
    /// `exited` so the existing UI state machinery applies unchanged.
    static func dockerState(fromAppleStatus status: String) -> String {
        switch status.lowercased() {
        case "running": "running"
        case "stopped", "exited": "exited"
        case "created": "created"
        case "paused": "paused"
        case "stopping": "removing"
        default: "exited"
        }
    }

    /// Docker's list status. A running container with a start date gets
    /// Docker's uptime text ("Up 3 hours"), so the lists and the activity
    /// table read the uptime the same way for both host kinds.
    static func dockerStatusText(forDockerState state: String, startedDate: Any?, now: Date) -> String {
        let started = unixSeconds(fromAppleDate: startedDate)
        guard state == "running", started > 0 else { return dockerStatusText(forDockerState: state) }
        let uptime = max(now.timeIntervalSince1970 - TimeInterval(started), 0)
        return "Up " + DockerHumanDuration.string(uptime)
    }

    static func dockerStatusText(forDockerState state: String) -> String {
        switch state {
        case "running": "Up"
        case "created": "Created"
        default: "Exited"
        }
    }

    // MARK: - Localized byte counts

    /// Parses the CLI's human-formatted sizes ("4,2 MB", "4.2 MB", "634 KB").
    /// The CLI renders them with `ByteCountFormatter` in the *user's* locale,
    /// so both decimal separators (and locale-specific spaces) must parse.
    static func bytes(fromLocalizedSize text: String) -> Int64 {
        let cleaned = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return 0 }

        // Split the leading number from the trailing unit.
        var numberPart = ""
        var unitPart = ""
        for char in cleaned {
            if char.isNumber || char == "." || char == "," {
                if unitPart.isEmpty { numberPart.append(char) } else { return 0 }
            } else if char == " " {
                continue
            } else {
                unitPart.append(char)
            }
        }
        guard let value = Double(numberPart.replacingOccurrences(of: ",", with: ".")) else {
            return 0
        }

        let multiplier: Double
        switch unitPart.uppercased() {
        case "B", "BYTES", "БАЙТ": multiplier = 1
        case "KB", "КБ": multiplier = 1_000
        case "MB", "МБ": multiplier = 1_000_000
        case "GB", "ГБ": multiplier = 1_000_000_000
        case "TB", "ТБ": multiplier = 1_000_000_000_000
        case "PB", "ПБ": multiplier = 1_000_000_000_000_000
        case "KIB": multiplier = 1_024
        case "MIB": multiplier = 1_048_576
        case "GIB": multiplier = 1_073_741_824
        case "TIB": multiplier = 1_099_511_627_776
        case "": multiplier = 1
        default: return 0
        }
        return Int64(value * multiplier)
    }

    // MARK: - Containers

    /// `container list --format json` → `GET /containers/json` body.
    /// `all: false` keeps only running containers (the CLI is always asked
    /// with `--all` so one code path serves both).
    static func containersListBody(fromAppleList data: Data, all: Bool, now: Date = .now) throws -> Data {
        let apple = array(try decode(data))
        var rows: [[String: Any]] = []
        for element in apple {
            let row = containerSummaryJSON(fromAppleContainer: element, now: now)
            if !all, string(row["State"]) != "running" { continue }
            rows.append(row)
        }
        return try encode(rows)
    }

    /// Extracts the container's runtime facts, tolerating CLI versions. In 1.0
    /// `status` is an object `{state, startedDate, networks}`; in 0.12 `status`
    /// is a plain state string and `startedDate`/`networks` are top-level.
    static func runtimeState(
        _ element: [String: Any]
    ) -> (state: String, startedDate: Any?, networks: [[String: Any]]) {
        if let status = element["status"] as? [String: Any] {
            return (string(status["state"]), status["startedDate"], array(status["networks"]))
        }
        return (string(element["status"]), element["startedDate"], array(element["networks"]))
    }

    /// One element of the CLI list → one `/containers/json` row.
    static func containerSummaryJSON(fromAppleContainer element: [String: Any], now: Date = .now) -> [String: Any] {
        let config = object(element["configuration"])
        let id = string(config["id"])
        let runtime = runtimeState(element)
        let state = dockerState(fromAppleStatus: runtime.state)
        let initProcess = object(config["initProcess"])
        let command = ([string(initProcess["executable"])]
            + ((initProcess["arguments"] as? [String]) ?? []))
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let image = object(config["image"])
        let descriptor = object(image["descriptor"])

        var ports: [[String: Any]] = []
        for port in array(config["publishedPorts"]) {
            var row: [String: Any] = [
                "PrivatePort": int64(port["containerPort"]),
                "Type": string(port["proto"]).isEmpty ? "tcp" : string(port["proto"])
            ]
            let host = int64(port["hostPort"])
            if host > 0 { row["PublicPort"] = host }
            let address = string(port["hostAddress"])
            if !address.isEmpty { row["IP"] = address }
            ports.append(row)
        }

        var mounts: [[String: Any]] = []
        for mount in array(config["mounts"]) {
            mounts.append(mountJSON(fromAppleMount: mount))
        }

        return [
            "Id": id,
            "Names": ["/" + id],
            "Image": string(image["reference"]),
            "ImageID": string(descriptor["digest"]),
            "Command": command,
            "Created": unixSeconds(fromAppleDate: config["creationDate"] ?? runtime.startedDate),
            "Ports": ports,
            "Labels": AppleLabelEscaping.decodeContainerLabels((config["labels"] as? [String: String]) ?? [:]),
            "State": state,
            "Status": dockerStatusText(forDockerState: state, startedDate: runtime.startedDate, now: now),
            "Mounts": mounts
        ]
    }

    /// apple/container 1.7.1 writes `type` as `{"virtiofs": {}}` or
    /// `{"volume": {"name": …}}` and read-only as `"options": ["ro"]`.
    /// Older shapes (string `type`, `readOnly` bool, top-level `name`) still work.
    static func mountJSON(fromAppleMount mount: [String: Any]) -> [String: Any] {
        var kind = string(mount["type"])
        var body: [String: Any] = [:]
        if kind.isEmpty, let typeObject = mount["type"] as? [String: Any],
           let key = typeObject.keys.sorted().first {
            kind = key
            body = object(typeObject[key])
        }
        let type = kind == "virtiofs" ? "bind" : kind
        let source = [string(mount["source"]), string(mount["name"])]
            .first { !$0.isEmpty } ?? ""
        let destination = [string(mount["destination"]), string(mount["target"]), string(mount["path"])]
            .first { !$0.isEmpty } ?? ""
        let options = (mount["options"] as? [String]) ?? []
        let readOnly = options.contains("ro")
            || (mount["readOnly"] as? Bool ?? mount["readonly"] as? Bool ?? false)
        var row: [String: Any] = [
            "Source": source,
            "Destination": destination,
            "RW": !readOnly
        ]
        if !type.isEmpty { row["Type"] = type }
        let name = [string(body["name"]), string(mount["name"])].first { !$0.isEmpty } ?? ""
        if !name.isEmpty { row["Name"] = name }
        return row
    }

    /// `container inspect <id>` (one element) → `GET /containers/{id}/json` body.
    ///
    /// The synthesized body also carries the untouched CLI object under
    /// `"AppleContainer"` so the raw Inspect tab shows the original data
    /// alongside the Docker-shaped translation.
    static func containerInspectBody(fromAppleInspect element: [String: Any]) throws -> Data {
        let config = object(element["configuration"])
        let id = string(config["id"])
        let runtime = runtimeState(element)
        let state = dockerState(fromAppleStatus: runtime.state)
        let initProcess = object(config["initProcess"])
        let executable = string(initProcess["executable"])
        let arguments = (initProcess["arguments"] as? [String]) ?? []
        let image = object(config["image"])

        var ipAddress = ""
        if let network = runtime.networks.first {
            // "192.168.64.2/24" → "192.168.64.2"
            ipAddress = string(network["ipv4Address"]).components(separatedBy: "/").first ?? ""
        }

        // Docker's Ports map: {"80/tcp": [{"HostIp": "…", "HostPort": "8080"}]}
        var portsMap: [String: Any] = [:]
        for port in array(config["publishedPorts"]) {
            let proto = string(port["proto"]).isEmpty ? "tcp" : string(port["proto"])
            let key = "\(int64(port["containerPort"]))/\(proto)"
            var binding: [String: Any] = ["HostPort": String(int64(port["hostPort"]))]
            let address = string(port["hostAddress"])
            if !address.isEmpty { binding["HostIp"] = address }
            portsMap[key] = [binding]
        }

        var mounts: [[String: Any]] = []
        for mount in array(config["mounts"]) {
            mounts.append(mountJSON(fromAppleMount: mount))
        }

        let body: [String: Any] = [
            "Id": id,
            "Created": iso8601(fromAppleDate: config["creationDate"] ?? runtime.startedDate),
            "Path": executable,
            "Args": arguments,
            "State": [
                "Status": state,
                "Running": state == "running",
                "Paused": false,
                "Restarting": false,
                "OOMKilled": false,
                "Pid": 0,
                "ExitCode": 0,
                "Error": "",
                "StartedAt": iso8601(fromAppleDate: runtime.startedDate),
                "FinishedAt": ""
            ],
            "Image": string(object(image["descriptor"])["digest"]),
            "Name": "/" + id,
            "RestartCount": 0,
            "Platform": string(object(config["platform"])["os"]),
            "HostConfig": [
                "NetworkMode": string(array(config["networks"]).first?["network"] ?? "default"),
                "Memory": int64(object(config["resources"])["memoryInBytes"]),
                "NanoCpus": int64(object(config["resources"])["cpus"]) * 1_000_000_000
            ],
            "Config": [
                "Hostname": string(runtime.networks.first?["hostname"]),
                "Domainname": string(object(config["dns"])["domain"]),
                "Env": (initProcess["environment"] as? [String]) ?? [],
                "Cmd": ([executable] + arguments).filter { !$0.isEmpty },
                "Image": string(image["reference"]),
                "Labels": AppleLabelEscaping.decodeContainerLabels((config["labels"] as? [String: String]) ?? [:]),
                "Tty": (initProcess["terminal"] as? Bool) ?? false,
                "WorkingDir": string(initProcess["workingDirectory"]),
                "User": ""
            ],
            "NetworkSettings": [
                "IPAddress": ipAddress,
                "Ports": portsMap
            ],
            "Mounts": mounts,
            // The untranslated CLI object, for the raw Inspect tab.
            "AppleContainer": element
        ]
        return try encode(body)
    }

    // MARK: - Images

    /// `container image list --format json` → `GET /images/json` body.
    ///
    /// 1.0 nests fields under `configuration` (`name`, `descriptor`,
    /// `creationDate`), reports size as integer `variants[].size`, and exposes a
    /// scheme-less top-level `id`; 0.12 was flat with `reference`, `descriptor`
    /// and a localized `fullSize`. Both are handled.
    static func imagesListBody(fromAppleList data: Data) throws -> Data {
        let apple = array(try decode(data))
        var rows: [[String: Any]] = []
        for element in apple {
            var row: [String: Any] = [
                "Id": imageDockerID(element),
                "ParentId": "",
                "RepoTags": imageReferenceString(element).isEmpty
                    ? [] : [displayReference(imageReferenceString(element))],
                "RepoDigests": [],
                "Created": unixSeconds(fromAppleDate: field(element, "creationDate")),
                "Size": imageSizeBytes(element),
                "SharedSize": -1,
                "Containers": -1,
                "Labels": [:]
            ]
            if let platform = imagePlatform(element) {
                row["Descriptor"] = ["platform": platform]
            }
            rows.append(row)
        }
        return try encode(rows)
    }

    /// `container image inspect` → `GET /images/{id}/json` body: the fields
    /// the app reads (platform, size, config), plus the CLI object.
    static func imageInspectBody(fromAppleInspect data: Data) throws -> Data {
        guard let element = array(try decode(data)).first else {
            throw DockerError.apiError(status: 404, message: "No such image")
        }
        let platform = imagePlatform(element) ?? [:]
        let variant = imageVariant(element)
        let config = object(object(variant?["config"])["config"])
        let reference = imageReferenceString(element)
        var body: [String: Any] = [
            "Id": imageDockerID(element),
            "RepoTags": reference.isEmpty ? [] : [displayReference(reference)],
            "RepoDigests": [],
            "Created": string(field(element, "creationDate")),
            "Size": imageSizeBytes(element),
            "Architecture": platform["architecture"] ?? "",
            "Os": platform["os"] ?? "",
            "Config": config,
            "AppleContainer": element
        ]
        if let value = platform["variant"] { body["Variant"] = value }
        return try encode(body)
    }

    /// The platform of the image variant this Mac runs, as a Docker
    /// descriptor platform (`architecture`, `os`, optional `variant`).
    static func imagePlatform(_ element: [String: Any]) -> [String: String]? {
        guard let variant = imageVariant(element) else { return nil }
        let platform = object(variant["platform"])
        var result = ["architecture": string(platform["architecture"]), "os": string(platform["os"])]
        let name = string(platform["variant"])
        if !name.isEmpty { result["variant"] = name }
        return result
    }

    /// The variant for the native architecture, else the first real one.
    /// Attestation manifests report `unknown/unknown` and are skipped.
    static func imageVariant(_ element: [String: Any]) -> [String: Any]? {
        let real = array(element["variants"]).filter { variant in
            let architecture = string(object(variant["platform"])["architecture"])
            return !architecture.isEmpty && architecture != "unknown"
        }
        #if arch(arm64)
        let native = "arm64"
        #else
        let native = "amd64"
        #endif
        return real.first { string(object($0["platform"])["architecture"]) == native } ?? real.first
    }

    /// The image's repository reference: `configuration.name` (1.0) or the flat
    /// `reference` (0.12).
    static func imageReferenceString(_ element: [String: Any]) -> String {
        let name = string(field(element, "name"))
        return name.isEmpty ? string(field(element, "reference")) : name
    }

    /// The Docker-style image id (`sha256:…`). Prefers the manifest digest from
    /// the descriptor; falls back to the scheme-less top-level `id` (1.0),
    /// re-adding the `sha256:` scheme so downstream code stays uniform.
    static func imageDockerID(_ element: [String: Any]) -> String {
        let digest = string(object(field(element, "descriptor"))["digest"])
        if !digest.isEmpty { return digest }
        let id = string(element["id"])
        guard !id.isEmpty else { return "" }
        return id.contains(":") ? id : "sha256:" + id
    }

    /// Image size in bytes: the `variants[].size` of the Mac's own Linux
    /// platform (1.0), or the localized `fullSize` string (0.12). A multi-arch
    /// index lists every platform, but only the native one runs here.
    static func imageSizeBytes(_ element: [String: Any], architecture: String = nativeArchitecture) -> Int64 {
        let variants = array(element["variants"])
        if !variants.isEmpty {
            let native = variants.filter {
                let platform = object($0["platform"])
                return string(platform["os"]) == "linux" && string(platform["architecture"]) == architecture
            }
            if let first = native.first { return int64(first["size"]) }
            let sizes = variants.map { int64($0["size"]) }
            // Without platform data, the variants are layers of one image.
            let hasPlatforms = variants.contains { !object($0["platform"]).isEmpty }
            return hasPlatforms ? (sizes.max() ?? 0) : sizes.reduce(0, +)
        }
        return bytes(fromLocalizedSize: string(field(element, "fullSize")))
    }

    /// The Linux architecture that runs natively on this Mac.
    static var nativeArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "amd64"
        #endif
    }

    /// Strips the implicit registry prefix Docker also hides ("docker.io/library/").
    static func displayReference(_ reference: String) -> String {
        if reference.hasPrefix("docker.io/library/") {
            return String(reference.dropFirst("docker.io/library/".count))
        }
        if reference.hasPrefix("docker.io/") {
            return String(reference.dropFirst("docker.io/".count))
        }
        return reference
    }

    /// Maps an image identifier the app uses (a `sha256:` digest, or a
    /// scheme-less id) back to a CLI-addressable reference using a prior list.
    /// Falls through to the identifier itself (already a reference).
    static func imageReference(forID id: String, inAppleList data: Data?) -> String {
        // A bare reference (e.g. "nginx:alpine") is already addressable; only a
        // digest or a scheme-less hex id needs mapping back to a reference.
        let looksLikeID = id.hasPrefix("sha256:") || (!id.contains("/") && !id.contains(":"))
        guard looksLikeID, let data, let apple = try? decode(data) else { return id }
        for element in array(apple) {
            if imageDockerID(element) == id || string(element["id"]) == id {
                let reference = imageReferenceString(element)
                if !reference.isEmpty { return reference }
            }
        }
        return id
    }

    // MARK: - Volumes

    /// `container volume list --format json` → `GET /volumes` body.
    static func volumesListBody(fromAppleList data: Data) throws -> Data {
        let apple = array(try decode(data))
        let rows = apple.map(volumeJSON(fromAppleVolume:))
        return try encode(["Volumes": rows, "Warnings": []])
    }

    /// One CLI volume → Docker volume object (also the `/volumes/create` body).
    ///
    /// 1.0 nests fields under `configuration` and dates them with an ISO
    /// `creationDate`; 0.12 was flat with an apple-epoch (or ISO) `createdAt`.
    static func volumeJSON(fromAppleVolume element: [String: Any]) -> [String: Any] {
        let driver = string(field(element, "driver"))
        var row: [String: Any] = [
            "Name": string(field(element, "name")),
            "Driver": driver.isEmpty ? "local" : driver,
            "Mountpoint": string(field(element, "source")),
            "CreatedAt": iso8601(fromAppleDate: field(element, "creationDate") ?? field(element, "createdAt")),
            "Labels": (field(element, "labels") as? [String: String]) ?? [:],
            "Scope": "local",
            "Options": (field(element, "options") as? [String: String]) ?? [:]
        ]
        let size = int64(field(element, "sizeInBytes"))
        if size > 0 {
            row["UsageData"] = ["Size": size, "RefCount": -1]
        }
        return row
    }

    // MARK: - Networks

    /// `container network list --format json` → `GET /networks` body.
    static func networksListBody(fromAppleList data: Data) throws -> Data {
        let apple = array(try decode(data))
        var rows: [[String: Any]] = []
        for element in apple {
            // 1.0 nests under `configuration`; 0.12 used `config`.
            let config = configuration(element)
            let status = object(element["status"])
            let id = string(element["id"]).isEmpty ? string(config["id"]) : string(element["id"])
            let networkName = string(config["name"]).isEmpty ? id : string(config["name"])

            var ipamConfig: [[String: Any]] = []
            let subnet = string(status["ipv4Subnet"])
            if !subnet.isEmpty {
                var entry: [String: Any] = ["Subnet": subnet]
                let gateway = string(status["ipv4Gateway"])
                if !gateway.isEmpty { entry["Gateway"] = gateway }
                ipamConfig.append(entry)
            }
            let subnetV6 = string(status["ipv6Subnet"])
            if !subnetV6.isEmpty {
                ipamConfig.append(["Subnet": subnetV6])
            }

            rows.append([
                "Id": id,
                "Name": networkName,
                "Created": iso8601(fromAppleDate: config["creationDate"]),
                "Scope": "local",
                "Driver": string(config["mode"]).isEmpty ? "nat" : string(config["mode"]),
                "EnableIPv6": !subnetV6.isEmpty,
                "Internal": false,
                "Attachable": true,
                "Ingress": false,
                "IPAM": ["Driver": "default", "Config": ipamConfig],
                "Labels": (config["labels"] as? [String: String]) ?? [:]
            ])
        }
        return try encode(rows)
    }

    // MARK: - Stats

    /// One entry of `container stats --no-stream --format json` plus a
    /// synthetic system-CPU clock → Docker `/containers/{id}/stats` body.
    ///
    /// Docker derives CPU%, as `(cpuΔ / systemΔ) × onlineCPUs × 100`, from two
    /// cumulative counters. apple/container reports only the container's
    /// cumulative `cpuUsageUsec`, so the "system" counter is synthesized as
    /// `monotonic-clock × onlineCPUs` — the deltas then divide out to
    /// CPU-seconds per wall-second, exactly what `docker stats` shows.
    /// `previous` (the prior synthesized sample) populates `precpu_stats`, so
    /// the decoder's own delta math also works for streamed samples.
    static func statsBody(
        fromAppleStats element: [String: Any],
        onlineCPUs: Int,
        monotonicNanoseconds: UInt64,
        previous: (cpuTotal: Int64, system: Int64)? = nil
    ) throws -> Data {
        let cpus = max(onlineCPUs, 1)
        let cpuTotal = int64(element["cpuUsageUsec"]) * 1_000
        let clock = Int64(clamping: monotonicNanoseconds)
        let system = clock.multipliedReportingOverflow(by: Int64(cpus)).partialValue

        var body: [String: Any] = [
            "read": "",
            "cpu_stats": [
                "cpu_usage": ["total_usage": cpuTotal],
                "system_cpu_usage": system,
                "online_cpus": cpus
            ],
            "memory_stats": [
                "usage": int64(element["memoryUsageBytes"]),
                "limit": int64(element["memoryLimitBytes"])
            ],
            "networks": ["eth0": networkInterfaceBody(element)],
            "blkio_stats": [
                "io_service_bytes_recursive": [
                    ["op": "read", "value": int64(element["blockReadBytes"])],
                    ["op": "write", "value": int64(element["blockWriteBytes"])]
                ]
            ],
            "pids_stats": ["current": int64(element["numProcesses"])]
        ]
        // Without a previous sample the decoder would compute a meaningless
        // percent from zeroed precpu counters; pinning precpu to the current
        // values makes the first sample report exactly 0%, like docker's CLI.
        var baseline = previous ?? (cpuTotal: cpuTotal, system: system)
        if let utilization = cpuUtilization(element) {
            // CLI 1.7.1+ measures CPU itself: a fraction of one core over its
            // own sampling window. Pin precpu to a 1-second window that gives
            // the decoder exactly `utilization × 100` percent.
            let window = Int64(1_000_000_000)
            baseline = (
                cpuTotal: cpuTotal - Int64((utilization * Double(window)).rounded()),
                system: system - window * Int64(cpus)
            )
        }
        if let protocols = appleProtocolStats(element) {
            body["network_protocols"] = protocols
        }
        body["precpu_stats"] = [
            "cpu_usage": ["total_usage": baseline.cpuTotal],
            "system_cpu_usage": baseline.system
        ]
        return try encode(body)
    }

    /// The single synthesized interface: byte totals plus the packet, drop
    /// and error counters the CLI reports (none on 1.7.1).
    static func networkInterfaceBody(_ element: [String: Any]) -> [String: Int64] {
        var interface = appleInterfaceCounters(element)
        interface["rx_bytes"] = int64(element["networkRxBytes"])
        interface["tx_bytes"] = int64(element["networkTxBytes"])
        return interface
    }

    /// `cpuUtilization` of a stats entry (apple/container 1.7.1+): a fraction
    /// of one core, 2.5 is two and a half cores. Nil when absent or invalid.
    static func cpuUtilization(_ element: [String: Any]) -> Double? {
        guard let number = element["cpuUtilization"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.doubleValue
        return value.isFinite && value >= 0 ? value : nil
    }

    /// Picks the entry for `id` out of the CLI's all-containers stats array.
    static func statsEntry(forID id: String, inAppleStats data: Data) throws -> [String: Any]? {
        array(try decode(data)).first { string($0["id"]) == id }
    }

    // MARK: - System

    /// `container system df --format json` → `GET /system/df` body.
    ///
    /// `SystemDiskUsage` derives counts from array lengths and sizes from row
    /// sums, so each category synthesizes `total` rows with the aggregate size
    /// on the first row.
    static func dfBody(fromAppleDF data: Data) throws -> Data {
        let apple = object(try decode(data))

        func rows(_ category: String, sizeKey: String) -> [[String: Any]] {
            let entry = object(apple[category])
            let total = Int(int64(entry["total"]))
            let size = int64(entry["sizeInBytes"])
            guard total > 0 else { return [] }
            var result: [[String: Any]] = [[sizeKey: size]]
            result.append(contentsOf: Array(repeating: [sizeKey: Int64(0)], count: total - 1))
            return result
        }

        let body: [String: Any] = [
            "LayersSize": int64(object(apple["images"])["sizeInBytes"]),
            "Images": rows("images", sizeKey: "Size"),
            "Containers": rows("containers", sizeKey: "SizeRw"),
            "Volumes": rows("volumes", sizeKey: "Size").map { ["UsageData": $0] }
        ]
        return try encode(body)
    }

    /// The API server version from `system status --format json`. 1.4 moved it
    /// from a flat `apiServerVersion` string ("container-apiserver version
    /// 1.2.0 (build: …)") to `server.version` ("1.6.1"); both shapes are read.
    static func serverVersion(fromStatus status: [String: Any]) -> String {
        let nested = string(object(status["server"])["version"])
        return nested.isEmpty ? string(status["apiServerVersion"]) : nested
    }

    /// Numeric dotted-version comparison ("1.10.0" ≥ "1.6.0"). Missing
    /// components count as zero; non-numeric suffixes are ignored.
    static func isVersion(_ version: String, atLeast minimum: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            extractVersionNumber(from: text).split(separator: ".").map {
                Int($0.prefix { $0.isNumber }) ?? 0
            }
        }
        let lhs = parts(version), rhs = parts(minimum)
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return true
    }

    /// Synthesizes `GET /version` from the CLI's `system status --format json`.
    static func versionBody(appServerVersion: String) throws -> Data {
        try encode([
            "Version": extractVersionNumber(from: appServerVersion),
            "ApiVersion": "1.47",
            "Os": "darwin",
            "Arch": currentArchitecture(),
            "Platform": ["Name": "apple/container"]
        ])
    }

    /// "container-apiserver version 0.12.3 (build: release, …)" → "0.12.3".
    static func extractVersionNumber(from text: String) -> String {
        let pattern = /(\d+\.\d+(\.\d+)?)/
        if let match = text.firstMatch(of: pattern) {
            return String(match.1)
        }
        return text
    }

    /// Synthesizes `GET /info`. Container/image counts come from the live
    /// lists; CPU and memory describe the Mac itself (each container runs in
    /// its own lightweight VM, so the host's capacity is the honest ceiling).
    static func infoBody(
        containersTotal: Int,
        containersRunning: Int,
        imagesCount: Int,
        serverVersion: String,
        ncpu: Int,
        memTotal: Int64,
        hostName: String
    ) throws -> Data {
        try encode([
            "Containers": containersTotal,
            "ContainersRunning": containersRunning,
            "ContainersPaused": 0,
            "ContainersStopped": containersTotal - containersRunning,
            "Images": imagesCount,
            "ServerVersion": extractVersionNumber(from: serverVersion),
            "Name": hostName,
            "OperatingSystem": "macOS (apple/container)",
            "OSType": "darwin",
            "Architecture": currentArchitecture(),
            "MemTotal": memTotal,
            "NCPU": ncpu
        ])
    }

    static func currentArchitecture() -> String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    // MARK: - Pull progress

    /// One line of `container image pull --progress plain` → one Docker
    /// pull-progress JSON line. Percentages become current/total so the UI's
    /// progress bar moves.
    static func pullProgressJSON(fromCLILine line: String) -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var body: [String: Any] = ["status": trimmed]
        if let match = trimmed.firstMatch(of: /(\d+)%/), let percent = Int(match.1) {
            body["progressDetail"] = ["current": percent, "total": 100]
        }
        return body
    }

    // MARK: - Prune output

    /// Counts the identifiers a prune command printed (one per line) and
    /// extracts a "freed/reclaimed N <unit>" figure when present.
    static func pruneBody(
        fromCLIOutput output: String,
        deletedKey: String
    ) throws -> Data {
        var deleted: [String] = []
        var reclaimed: Int64 = 0
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let match = line.firstMatch(of: /(?i)(?:freed|reclaimed)\s+(.+)$/) {
                reclaimed = bytes(fromLocalizedSize: String(match.1))
                continue
            }
            // Identifier-looking lines (no spaces) are deleted object names.
            if !line.contains(" ") {
                deleted.append(line)
            }
        }
        let entries: Any = deletedKey == "ImagesDeleted" || deletedKey == "CachesDeleted"
            ? deleted.map { ["Deleted": $0] }
            : deleted
        return try encode([deletedKey: entries, "SpaceReclaimed": reclaimed])
    }

    // MARK: - Processes (docker top emulation)

    /// Parses `ps aux`-style output into Docker's `/containers/{id}/top` shape:
    /// the header row becomes `Titles` and each following row is split into
    /// exactly `titles.count` columns (the trailing command keeps its spaces).
    static func topBody(fromPSOutput output: String) throws -> Data {
        let lines = output.split(separator: "\n").map(String.init)
        guard let header = lines.first else {
            return try encode(["Titles": [], "Processes": []])
        }
        let titles = header.split(separator: " ").map(String.init)
        var processes: [[String]] = []
        for line in lines.dropFirst() {
            let cells = splitColumns(line, count: titles.count)
            if !cells.isEmpty { processes.append(cells) }
        }
        return try encode(["Titles": titles, "Processes": processes])
    }

    /// Splits a row into `count` columns on whitespace; the final column keeps
    /// the remainder of the line (commands contain spaces).
    static func splitColumns(_ line: String, count: Int) -> [String] {
        guard count > 0 else { return [] }
        var cells: [String] = []
        var remainder = Substring(line)
        for _ in 0 ..< (count - 1) {
            let trimmedStart = remainder.drop(while: { $0 == " " || $0 == "\t" })
            guard let end = trimmedStart.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                // Fewer columns than titles: pad below.
                remainder = trimmedStart
                if !remainder.isEmpty {
                    cells.append(String(remainder))
                    remainder = ""
                }
                break
            }
            cells.append(String(trimmedStart[..<end]))
            remainder = trimmedStart[end...]
        }
        let last = remainder.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty, cells.count < count { cells.append(last) }
        guard !cells.isEmpty else { return [] }
        while cells.count < count { cells.append("") }
        return cells
    }
}

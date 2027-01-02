import AppKit

enum WorkloadError: Explained {
    case changed, unavailable, protected, failed
    var phrase: Phrase { Phrase("error.\(self)") }
}

struct Container: Identifiable, Equatable {
    let id: String
    let name: String
    let state: String
    let project: String
    let image: String

    init?(_ line: Substring) {
        let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5, fields[0].range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
              !fields[1].isEmpty else { return nil }
        (id, name, state, project, image) = (fields[0], fields[1], fields[2], fields[3], fields[4])
    }
}

enum Engine: Equatable {
    case docker, podman(String)

    var title: String {
        switch self { case .docker: return "Docker VM"; case .podman: return "Podman VM" }
    }

    static func detect(_ pid: Int32) -> Self? {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path).hasPrefix("/System/Library/Frameworks/Virtualization.framework/"),
              String(cString: path).hasSuffix("/com.apple.Virtualization.VirtualMachine") else { return nil }
        let output = command("/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-Fn"], timeout: 5, keeping: { $0.hasSuffix(".raw") }).1
        for line in output.split(separator: "\n") {
            if line.contains("/com.docker.docker/Data/vms/"), line.hasSuffix("/data/Docker.raw") { return .docker }
            if line.contains("/containers/podman/machine/applehv/"),
               let file = line.split(separator: "/").last,
               let match = file.range(of: #"-(arm64|amd64|x86_64)\.raw$"#, options: .regularExpression) {
                let name = String(file[..<match.lowerBound])
                if name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil { return .podman(name) }
            }
        }
        return nil
    }

    var executable: String {
        let paths: [String]
        switch self {
        case .docker: paths = ["/Applications/Docker.app/Contents/Resources/bin/docker", "/usr/local/bin/docker"]
        case .podman: paths = ["/opt/homebrew/bin/podman", "/usr/local/bin/podman", "/opt/podman/bin/podman"]
        }
        return paths.first(where: FileManager.default.isExecutableFile) ?? paths[0]
    }

    // Always address a local socket, independent of the user's current CLI context.
    func endpoint() throws -> [String] {
        switch self {
        case .docker:
            let path = NSHomeDirectory() + "/.docker/run/docker.sock"
            guard FileManager.default.fileExists(atPath: path) else { throw WorkloadError.unavailable }
            return ["--host", "unix://" + path]
        case .podman(let name):
            let (code, raw) = command(executable, ["machine", "inspect", "--format", "{{.ConnectionInfo.PodmanSocket.Path}}", name], timeout: 10)
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard code == 0, path.hasPrefix("/"), path.hasSuffix(".sock"), FileManager.default.fileExists(atPath: path)
            else { throw WorkloadError.unavailable }
            return ["--url", "unix://" + path]
        }
    }

    func list() throws -> [Container] { Self.active(try all()) }

    private func all() throws -> [Container] {
        let format = #"{{.ID}}|{{.Names}}|{{.State}}|{{.Label "com.docker.compose.project"}}|{{.Image}}"#
        let (code, output) = command(executable, try endpoint() + ["ps", "--all", "--no-trunc", "--format", format], timeout: 15)
        guard code == 0 else { throw WorkloadError.unavailable }
        return try Self.parse(output)
    }

    static func parse(_ output: String) throws -> [Container] {
        try output.split(separator: "\n").map {
            guard let row = Container($0) else { throw WorkloadError.unavailable }
            return row
        }
    }
    static func active(_ rows: [Container]) -> [Container] {
        rows.filter { ["running", "paused", "restarting"].contains($0.state) }
    }

    enum Action: String {
        case pause, unpause, restart
        var title: String { L("workload.\(self)") }
    }

    var restartArguments: [String] {
        switch self {
        case .docker: return ["desktop", "restart", "--timeout", "90"]
        case .podman(let name): return ["machine", "restart", name]
        }
    }

    func apply(_ action: Action, to target: Container?, identity: GrowthIdentity) throws {
        guard GrowthIdentity.current(identity.pid) == identity, Engine.detect(identity.pid) == self else { throw WorkloadError.changed }
        let rows = try all()
        guard target.map(rows.contains) ?? (action == .restart) else { throw WorkloadError.changed }
        if action != .unpause {
            try checkProtection(process: "com.apple.Virtualization.VirtualMachine", rows: rows, target: target)
        }
        let args = try target.map { try endpoint() + [action.rawValue, $0.id] } ?? restartArguments
        guard GrowthIdentity.current(identity.pid) == identity else { throw WorkloadError.changed }
        guard command(executable, args, timeout: 110).0 == 0 else { throw WorkloadError.failed }
        let after = try list()
        if let target {
            guard after.contains(where: { $0.id == target.id && $0.state == (action == .pause ? "paused" : "running") })
            else { throw WorkloadError.failed }
        }
    }
}

// Without a target, as in a VM restart, everything that is not stopped is interrupted.
// A protected container covers its Compose group, even while that container is stopped.
func checkProtection(process: String, rows: [Container], target: Container?, config: URL = Updater.state.appendingPathComponent("config.plist")) throws {
    var settings = [String: [String]]()
    if FileManager.default.fileExists(atPath: config.path) {
        guard let dict = try PropertyListSerialization.propertyList(from: Data(contentsOf: config), format: nil) as? [String: Any]
        else { throw WorkloadError.protected }
        for key in ["PROTECTED_PROCESSES","PROTECTED_CONTAINERS","PROTECTED_PROJECTS"] where dict[key] != nil {
            guard let names = dict[key] as? [String] else { throw WorkloadError.protected }
            settings[key] = names
        }
    }
    let protected = rows.filter { settings["PROTECTED_CONTAINERS"]?.contains($0.name) == true ||
        settings["PROTECTED_PROJECTS"]?.contains($0.project) == true }
    let interrupted = target.map { [$0] } ?? Engine.active(rows)
    guard settings["PROTECTED_PROCESSES"]?.contains(process) != true,
          !protected.contains(where: { row in interrupted.contains { $0 == row || (!row.project.isEmpty && $0.project == row.project) } })
    else { throw WorkloadError.protected }
}

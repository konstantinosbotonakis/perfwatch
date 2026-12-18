import Foundation
import CryptoKit

struct UpdateError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct Release: Decodable {
    struct Actor: Decodable { let login: String }
    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int
        let digest: String?
        let uploader: Actor
    }
    let tag_name: String
    let target_commitish: String
    let author: Actor
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    var version: String { String(tag_name.dropFirst()) }

    static func valid(_ value: String) -> Bool {
        value.range(of: #"^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$"#, options: .regularExpression) != nil
    }

    func newer(than current: String) throws -> Bool {
        guard !draft, !prerelease, tag_name.hasPrefix("v"), Self.valid(version), Self.valid(current),
              author.login == "github-actions[bot]",
              target_commitish.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil
        else { throw UpdateError("Unrecognised release. Update skipped.") }
        return version.compare(current, options: .numeric) == .orderedDescending
    }

    func asset(_ name: String) throws -> Asset {
        guard let asset = assets.first(where: { $0.name == name }),
              asset.uploader.login == author.login, (1...100_000_000).contains(asset.size)
        else { throw UpdateError("Missing or untrusted release asset.") }
        return asset
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func verify(_ data: Data, asset: Asset) throws {
        guard data.count == asset.size, asset.digest == "sha256:" + Self.digest(data)
        else { throw UpdateError("Release checksum failed. Update cancelled.") }
    }
}

enum Updater {
    static let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/perfwatch")
    static let versionFile = state.appendingPathComponent("release-version")
    static var current: String? {
        guard let value = try? String(contentsOf: versionFile, encoding: .utf8), Release.valid(value) else { return nil }
        return value
    }

    // GitHub CLI reads its own credentials. No token is read or stored by Perfwatch.
    static func api(_ path: String, binary: Bool = false) throws -> Data {
        let endpoint = "repositories/1500787145/" + path
        let task = Process()
        let accept = binary ? "application/octet-stream" : "application/vnd.github+json"
        if let gh = ["/opt/homebrew/bin/gh","/usr/local/bin/gh","/usr/bin/gh"].first(where: FileManager.default.isExecutableFile) {
            task.executableURL = URL(fileURLWithPath: gh)
            task.arguments = ["api", "--hostname", "github.com", endpoint, "-H", "Accept: " + accept]
            task.environment = ProcessInfo.processInfo.environment.merging(["GH_PROMPT_DISABLED":"1","GH_NO_UPDATE_NOTIFIER":"1"]) { _, new in new }
        } else {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            task.arguments = ["-q","-fsSL","--max-time","60","--proto","=https","-H","Accept: " + accept,"https://api.github.com/" + endpoint]
        }
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw UpdateError("GitHub unavailable. Private releases require GitHub CLI sign-in with repository access.")
        }
        return result
    }

    static func latest() throws -> Release {
        try JSONDecoder().decode(Release.self, from: api("releases/latest"))
    }

    static func prepare(_ release: Release, current: String) throws -> URL {
        struct Runs: Decodable {
            struct Run: Decodable {
                let head_sha, event, conclusion, head_branch: String
            }
            let workflow_runs: [Run]
        }
        guard try release.newer(than: current) else { throw UpdateError("Already up to date.") }
        let sha = release.target_commitish
        let runs = try JSONDecoder().decode(Runs.self, from: api("actions/workflows/macos.yml/runs?branch=main&status=success&head_sha=" + sha))
        guard runs.workflow_runs.contains(where: { $0.head_sha == sha && $0.head_branch == "main" &&
            $0.conclusion == "success" && ["push", "workflow_dispatch"].contains($0.event) })
        else { throw UpdateError("No successful main build yet. Try again later.") }

        func fetch(_ name: String) throws -> Data {
            let asset = try release.asset(name)
            let data = try api("releases/assets/\(asset.id)", binary: true)
            try release.verify(data, asset: asset)
            return data
        }
        let name = "Perfwatch-\(release.version)-macOS-universal.zip"
        let archive = try fetch(name)
        let checksum = try fetch(name + ".sha256")
        guard String(decoding: checksum, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == Release.digest(archive) + "  " + name
        else { throw UpdateError("Archive does not match the published checksum.") }

        let folder = state.appendingPathComponent("update-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        do {
            let zip = folder.appendingPathComponent(name)
            try archive.write(to: zip)
            let app = folder.appendingPathComponent("Perfwatch.app")
            guard command("/usr/bin/ditto", ["-x","-k",zip.path,folder.path]).0 == 0,
                  command("/usr/bin/codesign", ["--verify","--deep","--strict",app.path]).0 == 0,
                  let bundle = Bundle(url: app), bundle.bundleIdentifier == "local.perfwatch.installer",
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version,
                  let executable = bundle.executableURL,
                  command(executable.path, ["--test"]).0 == 0,
                  command(app.appendingPathComponent("Contents/Resources/perfwatch-menu").path, ["--test"]).0 == 0
            else { throw UpdateError("The downloaded app failed verification.") }
            try FileManager.default.removeItem(at: zip)
            return executable
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func install(_ executable: URL, version: String) throws {
        // Run outside the menu agent so replacing that agent cannot kill the installer.
        let folder = executable.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard folder.deletingLastPathComponent().path == state.path,
              UUID(uuidString: String(folder.lastPathComponent.dropFirst(7))) != nil else {
            throw UpdateError("Unexpected staging directory.")
        }
        let job = folder.appendingPathComponent("update.plist")
        let plist: [String: Any] = [
            "Label": "local.perfwatch." + folder.lastPathComponent,
            "ProgramArguments": [executable.path, "--apply-update", version],
            "RunAtLoad": true, "KeepAlive": false
        ]
        do {
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: job)
            guard command("/bin/launchctl", ["bootstrap", "gui/\(getuid())", job.path]).0 == 0
            else { throw UpdateError("macOS could not start the installer.") }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

final class UpdateSettings: ObservableObject {
    @Published var automatic = !UserDefaults.standard.bool(forKey: "manualUpdates") {
        didSet { UserDefaults.standard.set(!automatic, forKey: "manualUpdates") }
    }
    @Published var busy = false
    @Published var message = ""
    @Published var available: Release?
    #if RELEASE_BUILD
    let version = Updater.current
    #else
    let version: String? = nil
    #endif
    private var timer: Timer?

    func start() {
        guard version != nil else { return }
        let error = Updater.state.appendingPathComponent("update-error")
        if let failure = try? String(contentsOf: error, encoding: .utf8) { message = failure }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.scheduledCheck() }
        DispatchQueue.main.asyncAfter(deadline: .now()+30) { [weak self] in self?.scheduledCheck() }
    }

    func scheduledCheck() {
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
        if automatic && Date().timeIntervalSince1970 - last >= 86400 { check(install: true) }
    }

    func check(install: Bool) {
        guard !busy, let version else { return }
        available = nil
        busy = true
        message = install ? "Checking and verifying updates…" : "Checking GitHub…"
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        DispatchQueue.global(qos: .utility).async {
            do {
                let release = try Updater.latest()
                let newer = try release.newer(than: version)
                if newer && install {
                    let executable = try Updater.prepare(release, current: version)
                    try Updater.install(executable, version: release.version)
                    DispatchQueue.main.async {
                        self.message = "Installing \(release.version)…"
                        DispatchQueue.main.asyncAfter(deadline: .now()+60) {
                            self.message = "Installation did not finish. Try again."
                            self.busy = false
                        }
                    }
                } else {
                    DispatchQueue.main.async {
                        self.available = newer ? release : nil
                        self.message = newer ? "Version \(release.version) available" : "Up to date · \(version)"
                        self.busy = false
                    }
                }
            } catch {
                DispatchQueue.main.async { self.message = error.localizedDescription; self.busy = false }
            }
        }
    }
}

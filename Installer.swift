import AppKit

private struct Failure: LocalizedError {
    let phrase: Phrase
    var errorDescription: String? { phrase.text }
    init(_ name: String, _ values: [String: Phrase.Value] = [:]) { phrase = Phrase("install.error." + name, values) }
}

private struct Installation {
    let home: URL
    let resources: URL
    let launch: ([String]) -> Bool
    let fm = FileManager.default
    var state: URL { home.appendingPathComponent("Library/Application Support/perfwatch") }
    var agents: URL { home.appendingPathComponent("Library/LaunchAgents") }
    var domain: String { "gui/\(getuid())" }
    var bin: URL { state.appendingPathComponent("bin") }
    let suffixes = ["", ".heartbeat", ".uiprobe", ".menu"]
    let tools = ["perfwatch", "perfwatch-menu", "perfwatch-uiprobe", "Recovery.zsh", "config.example.plist"]

    func agent(_ label: String) -> URL { agents.appendingPathComponent(label + ".plist") }

    func labels() throws -> [String:String] {
        var labels = [String:String]()
        let files = fm.fileExists(atPath: agents.path) ? try fm.contentsOfDirectory(at: agents, includingPropertiesForKeys: nil) : []
        for file in files where file.pathExtension == "plist" {
            let name = file.deletingPathExtension().lastPathComponent
            guard let suffix = suffixes.first(where: { name.hasSuffix(".perfwatch" + $0) }) else { continue }
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String:Any]
            let tool = suffix == ".menu" ? "perfwatch-menu" : suffix == ".uiprobe" ? "perfwatch-uiprobe" : "perfwatch"
            let args = plist?["ProgramArguments"] as? [String] ?? []
            guard plist?["Label"] as? String == name, labels[suffix] == nil,
                  args.contains(bin.appendingPathComponent(tool).path) || args.contains(home.appendingPathComponent(".local/bin/" + tool).path)
            else { throw Failure("conflict", ["name": .text(name)]) }
            labels[suffix] = name
        }
        return labels
    }

    // Versions before the language choice were in English and saved none, so their users stay in English.
    func language(installed: Bool) -> Language {
        fm.fileExists(atPath: Language.file(in: state).path) || !installed ? Language.saved(in: state) : .en
    }

    // Without a language, as in an automatic update, the saved choice stays as it is.
    func change(remove: Bool, language: Language? = nil) throws {
        let old = try labels()
        if !remove {
            let sampler = try Data(contentsOf: resources.appendingPathComponent("perfwatch"))
            guard sampler.starts(with: Data("#!/bin/zsh".utf8)) else { throw Failure("sampler") }
        }
        let main = old[""] ?? "local.perfwatch"
        let config = state.appendingPathComponent("config.plist")
        var changes = [URL:Data]()
        var deletions = [URL]()
        var jobs = [(String, URL)]()
        for suffix in suffixes {
            let label = old[suffix] ?? main + suffix
            let file = agent(label)
            if remove {
                if old[suffix] != nil { deletions.append(file) }
                continue
            }
            let template = resources.appendingPathComponent("local.perfwatch" + suffix + ".plist")
            var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: template), format: nil) as! [String:Any]
            plist["Label"] = label
            var args = (plist["ProgramArguments"] as! [String]).map { $0.replacingOccurrences(of: "@HOME@", with: home.path) }
            if suffix == ".menu" { args[args.count-1] = main }
            plist["ProgramArguments"] = args
            plist["StandardErrorPath"] = home.appendingPathComponent("Library/Logs/perfwatch.err.log").path
            if old[suffix] != nil, suffix == "" {
                let previous = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String:Any]
                for key in ["EnvironmentVariables", "WorkingDirectory", "StandardOutPath", "StandardErrorPath"] {
                    if let value = previous?[key] { plist[key] = value }
                }
            }
            changes[file] = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            jobs.append((label, file))
        }
        for name in tools {
            let target = bin.appendingPathComponent(name)
            if old.isEmpty && fm.fileExists(atPath: target.path) { throw Failure("existing") }
            if remove { deletions.append(target) }
            else { changes[target] = try Data(contentsOf: resources.appendingPathComponent(name)) }
        }
        if !remove {
            if !fm.fileExists(atPath: config.path) { changes[config] = changes[bin.appendingPathComponent("config.example.plist")] }
            for version in [4,6] {
                let name = "country-v\(version).bin"
                changes[state.appendingPathComponent(name)] = try Data(contentsOf: resources.appendingPathComponent(name))
            }
            for dir in [agents, bin, home.appendingPathComponent("Library/Logs")] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
        // Always saved, so that the next update can tell this version from the English-only ones.
        if !remove { changes[Language.file(in: state)] = Data((language ?? self.language(installed: !old.isEmpty)).rawValue.utf8) }
        let versionFile = state.appendingPathComponent("release-version")
        if remove { deletions.append(versionFile) }
        else if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            if let prior = try? String(contentsOf: versionFile, encoding: .utf8),
               version.compare(prior, options: .numeric) == .orderedAscending {
                throw Failure("newer")
            }
            changes[versionFile] = Data(version.utf8)
        }
        let targets = Array(changes.keys) + deletions
        var saved = [URL:Data]()
        for url in targets where fm.fileExists(atPath: url.path) {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Failure("fileType", ["name": .text(url.lastPathComponent)])
            }
            saved[url] = try Data(contentsOf: url)
        }
        func write(_ data: Data, _ url: URL) throws {
            try data.write(to: url, options: .atomic)
            let executable = ["perfwatch","perfwatch-menu","perfwatch-uiprobe"].contains(url.lastPathComponent)
            try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o600], ofItemAtPath: url.path)
        }
        var stopped = [String]()
        var started = [String]()
        var touched = [URL]()
        do {
            for label in old.values where launch(["print", domain + "/" + label]) {
                guard launch(["bootout", domain + "/" + label]) else { throw Failure("stop", ["name": .text(label)]) }
                stopped.append(label)
            }
            for url in targets {
                touched.append(url)
                if let data = changes[url] { try write(data, url) }
                else if saved[url] != nil { try fm.removeItem(at: url) }
            }
            for (label, file) in jobs {
                guard launch(["bootstrap", domain, file.path]) else { throw Failure("load", ["name": .text(label)]) }
                started.append(label)
            }
        } catch {
            for label in started { _ = launch(["bootout", domain + "/" + label]) }
            // Restore what we can and always restart the agents, even if one file cannot be written.
            var failures = [String]()
            for url in touched {
                do {
                    if let data = saved[url] {
                        if (try? Data(contentsOf: url)) != data { try write(data, url) }
                    } else if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                } catch { failures.append(url.lastPathComponent) }
            }
            for label in stopped where !launch(["bootstrap", domain, agent(label).path]) { failures.append(label) }
            guard failures.isEmpty else {
                throw Failure("restore", ["error": .text(error.localizedDescription), "names": .text(failures.joined(separator: ", "))])
            }
            throw error
        }
    }
}

private func launchctl(_ args: [String]) -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = args
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do { try task.run(); task.waitUntilExit(); return task.terminationStatus == 0 }
    catch { return false }
}

private struct TestFailure: Error { let message: String }

private func test(_ resources: URL) throws {
    Catalog.missing = { fputs("FAIL: missing text \($0)\n", stderr); exit(1) }
    let gaps = StringTests.problems(Catalog(.el).entries, Catalog(.en).entries)
    guard gaps.isEmpty else { throw TestFailure(message: gaps.joined(separator: ", ")) }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    var fail = false
    var restarts = 0
    let setup = Installation(home: temp, resources: resources) { args in
        if args.first == "bootstrap" { restarts += 1 }
        if fail && args.first == "bootstrap" { fail = false; return false }
        return true
    }
    try setup.change(remove: false)
    let choice = Language.file(in: setup.state)
    func saved() -> String? { try? String(contentsOf: choice, encoding: .utf8) }
    guard saved() == "el" else { throw TestFailure(message: "A new installation starts in Greek") }
    try setup.change(remove: false)
    guard saved() == "el" else { throw TestFailure(message: "An update keeps Greek") }
    try FileManager.default.removeItem(at: choice)  // as an English-only version leaves it
    fail = true
    try? setup.change(remove: false)
    guard !fail, saved() == nil else { throw TestFailure(message: "A failed update leaves no language behind") }
    try setup.change(remove: false)
    guard saved() == "en" else { throw TestFailure(message: "An English-only version stays in English") }
    let sampler = Process()
    sampler.executableURL = URL(fileURLWithPath: "/bin/zsh")
    sampler.arguments = ["-f", setup.bin.appendingPathComponent("perfwatch").path, "ui-stall", "2.5"]
    sampler.environment = ["HOME": temp.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    try sampler.run()
    sampler.waitUntilExit()
    let log = temp.appendingPathComponent("Library/Logs/perfwatch.log")
    guard sampler.terminationStatus == 0, try String(contentsOf: log, encoding: .utf8).contains("UI_STALL 2.5s") else {
        throw TestFailure(message: "Installed sampler failed its isolated test")
    }
    let version = try String(contentsOf: setup.state.appendingPathComponent("release-version"), encoding: .utf8)
    guard version == Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
        throw TestFailure(message: "Missing installed version")
    }
    let file = setup.agent("local.perfwatch")
    var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String:Any]
    guard plist["EnvironmentVariables"] == nil, (plist["ProgramArguments"] as! [String]).contains(setup.bin.appendingPathComponent("perfwatch").path)
    else { throw TestFailure(message: "Invalid fresh installation") }
    plist["EnvironmentVariables"] = ["PERFWATCH_STOP_DEV":"1"]
    let expected = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try expected.write(to: file)
    fail = true
    var rolledBack = false
    do { try setup.change(remove: false) } catch { rolledBack = true }
    guard rolledBack, !fail, try Data(contentsOf: file) == expected else { throw TestFailure(message: "Rollback failed") }
    try setup.change(remove: false)
    guard try Data(contentsOf: file) == expected, Language.saved(in: setup.state) == .en else { throw TestFailure(message: "Upgrade failed") }
    let writable = FileManager.default
    try writable.setAttributes([.posixPermissions: 0o500], ofItemAtPath: setup.bin.path)
    restarts = 0
    var refused = false
    // The agents are already stopped when the read-only folder refuses the change.
    do { try setup.change(remove: true) } catch { refused = true }
    try writable.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.bin.path)
    guard refused, restarts == 4 else { throw TestFailure(message: "A failed change left agents stopped") }
    try setup.change(remove: true)
    guard try setup.labels().isEmpty, FileManager.default.fileExists(atPath: setup.state.appendingPathComponent("config.plist").path)
    else { throw TestFailure(message: "Removal failed") }
    print("Packaged installer tests passed")
}

@main struct PerfwatchInstaller {
    static func main() throws {
        umask(0o077)
        let resources = Bundle.main.resourceURL!
        if CommandLine.arguments.dropFirst().first == "--test" {
            try test(resources)
        } else if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--apply-update" {
            let setup = Installation(home: FileManager.default.homeDirectoryForCurrentUser, resources: resources, launch: launchctl)
            let folder = Bundle.main.bundleURL.deletingLastPathComponent()
            let version = CommandLine.arguments[2]
            guard folder.deletingLastPathComponent().standardizedFileURL.path == setup.state.standardizedFileURL.path,
                  folder.lastPathComponent.hasPrefix("update-"),
                  UUID(uuidString: String(folder.lastPathComponent.dropFirst(7))) != nil,
                  Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version
            else { exit(1) }
            defer {
                try? FileManager.default.removeItem(at: folder)
                _ = launchctl(["remove", "local.perfwatch." + folder.lastPathComponent])
            }
            do {
                let installed = try setup.labels()
                guard installed[""] != nil, installed[".menu"] != nil else { throw Failure("missing") }
                try? FileManager.default.removeItem(at: setup.state.appendingPathComponent("update-error"))
                try setup.change(remove: false)
            } catch {
                try? Data("Update to \(version) failed. Check login agents and retry.".utf8).write(to: setup.state.appendingPathComponent("update-error"), options: .atomic)
            }
        } else {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
            let setup = Installation(home: FileManager.default.homeDirectoryForCurrentUser, resources: resources, launch: launchctl)
            Catalog.current = Catalog(Language.saved(in: setup.state))
            do {
                let installed = try !setup.labels().isEmpty
                var language = setup.language(installed: installed)
                Catalog.current = Catalog(language)
                let alert = NSAlert()
                for _ in 0..<(installed ? 3 : 2) { alert.addButton(withTitle: "") }
                if installed { alert.buttons[2].hasDestructiveAction = true }
                alert.buttons[1].keyEquivalent = "\u{1b}"  // Escape follows the English word Cancel otherwise
                func write() {
                    alert.messageText = L("install.title", ["version": .text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")])
                    alert.informativeText = L(installed ? "install.updateIntro" : "install.intro")
                    for (button, key) in zip(alert.buttons, [installed ? "install.update" : "update.install", "action.cancel", "install.remove"]) { button.title = L(key) }
                }
                write()
                alert.accessoryView = LanguageControl(language) { language = $0; Catalog.current = Catalog($0); write(); alert.layout() }
                let choice = alert.runModal()
                if choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn {
                    let remove = choice == .alertThirdButtonReturn
                    try setup.change(remove: remove, language: language)
                    tell(L(remove ? "install.removed" : "install.done"), L(remove ? "install.removed.detail" : "install.done.detail"))
                }
            } catch { tell(L("install.failed"), error.localizedDescription) }
        }
    }

    private static func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, detail)
        alert.addButton(withTitle: L("install.ok"))
        alert.runModal()
    }
}

private final class LanguageControl: NSSegmentedControl {
    private var changed: (Language) -> Void = { _ in }

    convenience init(_ language: Language, _ changed: @escaping (Language) -> Void) {
        self.init(labels: Language.allCases.map { Phrase("language.name").text(in: Catalog($0)) }, trackingMode: .selectOne, target: nil, action: nil)
        (self.changed, target, action) = (changed, self, #selector(pick))
        selectedSegment = Language.allCases.firstIndex(of: language)!
        setAccessibilityLabel(L("language.menu"))
    }

    @objc private func pick() { changed(Language.allCases[selectedSegment]) }
}

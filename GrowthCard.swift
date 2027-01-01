import SwiftUI

struct GrowthCard: View {
    let item: Growth
    @ObservedObject var data: DashboardData
    @StateObject private var panel = Panel()
    private final class Panel: ObservableObject {
        @Published var details: String?
        @Published var containers = [Container]()
        @Published var busy = false
        @Published var message: String?
        @Published var pending: Request?
    }

    private struct Request {
        let action: Engine.Action
        let container: Container?
    }

    private var pressure: Int? {
        guard let sample = data.timeline.samples.last, freshness(sample.date, now: data.now, limit: 720) else { return nil }
        return sample.pressure
    }

    private var application: NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: item.pid), app.activationPolicy == .regular,
              let url = app.bundleURL, url.path.hasPrefix("/Applications/") || url.path.hasPrefix(NSHomeDirectory() + "/Applications/"),
              app.processIdentifier != getpid() else { return nil }
        return app
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("+\(item.increase) MiB").monospacedDigit().fontWeight(.semibold)
                Text(item.date, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            if let identity = item.identity, let ram = item.resident {
                HStack {
                    Text(String(format: "%.2f GB now", Double(ram)/1024))
                    if let delta = item.change {
                        Text(delta == 0 ? "Unchanged" : String(format: "%+d MiB", delta)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu("Actions") {
                        Button(panel.details == nil ? "Inspect" : "Close inspection") {
                            if panel.details == nil { inspect(identity) } else { panel.details = nil; panel.pending = nil }
                        }
                        Button(data.monitoring.contains(identity) ? "Stop monitoring" : "Monitor") {
                            if !data.monitoring.insert(identity).inserted { data.monitoring.remove(identity) }
                        }
                        Button(item.ignored ? "Restore growth alerts" : "Ignore growth alerts") {
                            do {
                                try identity.ignore(!item.ignored, in: Updater.state)
                                panel.message = nil
                                data.refresh()
                            } catch { panel.message = "Couldn’t change alerts. Check the process again." }
                        }.disabled(data.refreshing)
                        Button(data.copied == item.pid ? "Copied" : "Copy PID \(String(item.pid))") {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(String(item.pid), forType: .string) { data.copied = item.pid }
                        }
                        if item.engine != nil {
                            Button("Pause or resume a container…") { inspect(identity) }
                        }
                        if item.engine != nil || application != nil {
                            Button("Restart \(item.displayName)…") { panel.pending = Request(action: .restart, container: nil) }
                        }
                    }.fixedSize().disabled(panel.busy)
                }.font(.callout)
                Text(item.advice(pressure: pressure)).font(.callout).fixedSize(horizontal: false, vertical: true)
                if item.ignored { Label("Growth alerts off until this process exits", systemImage: "bell.slash").font(.caption) }
                if data.monitoring.contains(identity) { trend }
                if let pending = panel.pending, pending.container == nil { confirmation(pending, identity) }
                if panel.busy { ProgressView().controlSize(.small) }
                if let message = panel.message { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
                if let details = panel.details {
                    Divider()
                    Text(details).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if item.engine != nil {
                        HStack {
                            Text("Active containers (\(panel.containers.count))").fontWeight(.medium)
                            Spacer()
                            Button("Refresh") { inspect(identity) }.disabled(panel.busy)
                        }
                        ForEach(panel.containers) { row in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                                    Text([row.project, row.image, row.state].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                let action: Engine.Action = row.state == "paused" ? .unpause : .pause
                                Button(action.title) { panel.pending = Request(action: action, container: row) }
                                Button("Restart") { panel.pending = Request(action: .restart, container: row) }.disabled(row.state != "running")
                            }.disabled(panel.busy || panel.pending != nil || !["running", "paused"].contains(row.state))
                            if let pending = panel.pending, pending.container == row {
                                confirmation(pending, identity)
                            }
                        }
                    }
                }
            } else { Text("Process ended or unavailable. No action needed here.").foregroundStyle(.secondary) }
            if item.count > 1 {
                Text("Latest of \(item.count) readings · increases are not added together")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.controlSize(.small).padding(10).background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }

    private var trend: some View {
        let values = item.measurements
        let low = values.min() ?? 0, high = values.max() ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            Label("Monitoring · Checks (\(values.count)) · \(low)–\(high) MiB", systemImage: "pin.fill").font(.caption)
            if values.count > 1 {
                GeometryReader { box in
                    Path { path in
                        for (i, value) in values.enumerated() {
                            let point = CGPoint(x: box.size.width * CGFloat(i) / CGFloat(values.count - 1),
                                                y: high == low ? box.size.height/2 : box.size.height * CGFloat(high-value) / CGFloat(high-low))
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                    }.stroke(Color.accentColor, lineWidth: 2)
                }.frame(height: 32).padding(.vertical, 3)
            } else { Text("Waiting for the next check…").font(.caption) }
        }
    }

    private func confirmation(_ request: Request, _ identity: GrowthIdentity) -> some View {
        let name = request.container?.name ?? item.displayName
        let warning = request.container != nil
            ? (request.action == .pause ? "Requests can time out. Pausing keeps memory allocated." :
                request.action == .unpause ? "Work will continue immediately." : "Active requests will be interrupted. The engine may force a stop after its grace period.")
            : item.engine != nil ? "This interrupts all workloads in the VM. Some containers may stay stopped." :
                "Save your work first. Perfwatch will ask the app to quit and reopen it."
        return VStack(alignment: .leading, spacing: 5) {
            Text("\(request.action.title) \(name)?").fontWeight(.medium)
            Text(warning).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { panel.pending = nil }
                Button("Confirm \(request.action.title.lowercased())") {
                    panel.pending = nil
                    if item.engine == nil { restartApp(identity) }
                    else { inspect(identity, request: request) }
                }
            }
        }.padding(8).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
    }

    private func inspect(_ identity: GrowthIdentity, request: Request? = nil) {
        panel.busy = true
        panel.pending = nil
        panel.message = nil
        panel.details = nil
        panel.containers = []
        let engine = item.engine
        DispatchQueue.global(qos: .utility).async {
            do {
                guard GrowthIdentity.current(identity.pid) == identity else { throw WorkloadError.changed }
                if let request, let engine {
                    try engine.apply(request.action, to: request.container, identity: identity)
                    if request.container == nil {
                        DispatchQueue.main.async { panel.busy = false; panel.message = "Engine restarted."; data.refresh() }
                        return
                    }
                }
                let pid = String(identity.pid)
                let executable = command("/bin/ps", ["-p", pid, "-o", "comm="]).1.trimmingCharacters(in: .whitespacesAndNewlines)
                let cwd = command("/usr/sbin/lsof", ["-a", "-p", pid, "-d", "cwd", "-Fn"]).1.split(separator: "\n")
                    .first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
                var lines = ["PID " + pid, executable]
                if let cwd, cwd != "/" { lines.append("Working directory: " + cwd) }
                if case .podman(let name) = engine { lines.append("Machine: " + name) }
                let rows = try engine?.list() ?? []
                guard GrowthIdentity.current(identity.pid) == identity else { throw WorkloadError.changed }
                let text = lines.joined(separator: "\n")
                DispatchQueue.main.async { panel.details = text; panel.containers = rows; panel.busy = false }
            } catch {
                DispatchQueue.main.async { panel.message = error.localizedDescription; panel.busy = false }
            }
        }
    }

    private func restartApp(_ identity: GrowthIdentity) {
        guard let app = application, let url = app.bundleURL, GrowthIdentity.current(identity.pid) == identity else {
            panel.message = WorkloadError.changed.localizedDescription
            return
        }
        panel.busy = true
        Task { @MainActor in
            defer { panel.busy = false; data.refresh() }
            do {
                try checkProtection(process: item.name, rows: [], target: nil)
                guard app.terminate() else { throw WorkloadError.failed }
                for _ in 0..<120 {
                    if app.isTerminated { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                guard app.isTerminated else { throw WorkloadError.failed }
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            } catch { data.error = error.localizedDescription }
        }
    }
}

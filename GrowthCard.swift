import SwiftUI

extension Growth {
    func advice(pressure: Int?) -> Phrase {
        guard resident != nil else { return Phrase("growth.noReading") }
        guard let pressure else { return Phrase("growth.noPressure") }
        if pressure >= 2 { return Phrase((change ?? 0) > 0 ? "growth.risingPressure" : "growth.highPressure") }
        guard let change else { return Phrase("growth.noTrend") }
        return Phrase(change > 0 ? "growth.rising" : change == 0 ? "growth.stable" : "growth.falling")
    }
}

private func megabytes(_ value: Int) -> String { (Int64(value) * 1_048_576).size(.memory) }

final class GrowthPanel: ObservableObject {
    struct Request {
        let action: Engine.Action
        let container: Container?
    }
    @Published var details: [Phrase]?
    @Published var containers = [Container]()
    @Published var busy = false
    @Published var message: Phrase?
    @Published var pending: Request?
}

struct GrowthCard: View {
    typealias Request = GrowthPanel.Request
    let item: Growth
    @ObservedObject var data: DashboardData
    @ObservedObject var panel: GrowthPanel

    private var application: NSRunningApplication? {
        NSRunningApplication(processIdentifier: item.pid).flatMap { ordinary($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(item.displayName)
                Spacer(minLength: Gap.small)
                Text(clock(item.date)).font(.subheadline).monospacedDigit().foregroundStyle(Ink.quiet)
            }
            Text(L("growth.increase", ["size": .text(megabytes(item.increase))])).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let identity = item.identity, let ram = item.resident { live(identity, ram) }
            else { Text(L("growth.ended")).font(.callout).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true) }
            if item.count > 1 {
                Text(L("growth.latestOf", ["count": .count(item.count)])).font(.subheadline).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(Gap.medium).frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.surface, in: RoundedRectangle(cornerRadius: Corner.card))
            .animation(.snappy(duration: 0.2), value: panel.details)
            .animation(.snappy(duration: 0.2), value: panel.pending == nil)
    }

    @ViewBuilder private func live(_ identity: GrowthIdentity, _ ram: Int) -> some View {
        HStack {
            Text(L("growth.now", ["size": .text(megabytes(ram))])).fontWeight(.medium)
            if let delta = item.change {
                Text(delta == 0 ? L("growth.unchanged") : (delta > 0 ? "+" : "−") + megabytes(abs(delta))).foregroundStyle(Ink.quiet)
            }
            Spacer(minLength: Gap.small)
            actions(identity)
        }.font(.callout).monospacedDigit()
        Text(item.advice(pressure: data.pressure).text).font(.callout).fixedSize(horizontal: false, vertical: true)
        if item.ignored { Label(L("growth.muted"), systemImage: "bell.slash").font(.subheadline) }
        if data.monitoring.contains(identity) { trend }
        if let pending = panel.pending, pending.container == nil { confirmation(pending, identity) }
        if panel.busy { ProgressView().controlSize(.small) }
        if let message = panel.message { Text(message.text).font(.callout).fixedSize(horizontal: false, vertical: true) }
        if let details = panel.details {
            Divider()
            Text(details.map(\.text).joined(separator: "\n")).font(.subheadline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if item.engine != nil { containers(identity) }
        }
    }

    private func actions(_ identity: GrowthIdentity) -> some View {
        Menu(L("growth.actions")) {
            Button(L(panel.details != nil ? "growth.closeInspection" : item.engine == nil ? "growth.inspect" : "growth.inspectContainers")) {
                if panel.details == nil { inspect(identity) } else { panel.details = nil; panel.pending = nil }
            }
            Button(L(data.monitoring.contains(identity) ? "growth.stopMonitoring" : "growth.monitor")) {
                if !data.monitoring.insert(identity).inserted { data.monitoring.remove(identity) }
            }
            Button(L(item.ignored ? "growth.restore" : "growth.ignore")) {
                do {
                    try identity.ignore(!item.ignored, in: Updater.state)
                    panel.message = nil
                    data.refresh()
                } catch { panel.message = Phrase("growth.alertsFailed") }
            }.disabled(data.refreshing)
            Button(data.copied == item.pid ? L("copy.done") : L("growth.copyPID", ["pid": .text(String(item.pid))])) {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(String(item.pid), forType: .string) { data.copied = item.pid }
            }
            if item.engine != nil || application != nil {
                Divider()
                Button(L("growth.restartMenu", ["name": .text(item.displayName)])) { panel.pending = Request(action: .restart, container: nil) }
            }
        }.fixedSize().disabled(panel.busy).accessibilityLabel(L("growth.actions.label", ["name": .text(item.displayName)]))
    }

    @ViewBuilder private func containers(_ identity: GrowthIdentity) -> some View {
        HStack {
            Text(L("growth.containers", ["count": .count(panel.containers.count)])).fontWeight(.medium)
            Spacer()
            Button(L("action.refresh")) { inspect(identity) }.disabled(panel.busy)
        }
        ForEach(panel.containers) { row in
            // The buttons sit below the name, because translated labels need the width.
            VStack(alignment: .leading, spacing: Gap.hair) {
                Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                Text([row.project, row.image, L("container.\(row.state)")].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Ink.quiet).lineLimit(2)
                HStack {
                    let action: Engine.Action = row.state == "paused" ? .unpause : .pause
                    Button(L("workload.\(action)")) { panel.pending = Request(action: action, container: row) }
                    Button(L("workload.restart")) { panel.pending = Request(action: .restart, container: row) }.disabled(row.state != "running")
                }.disabled(panel.busy || panel.pending != nil || !["running", "paused"].contains(row.state))
            }.padding(.vertical, 2)
            if let pending = panel.pending, pending.container == row { confirmation(pending, identity) }
        }
    }

    private var trend: some View {
        let values = item.measurements
        let low = values.min() ?? 0, high = values.max() ?? 0
        let points = values.enumerated().map { CGPoint(x: Double($0.offset) / Double(max(1, values.count - 1)), y: high == low ? 0.5 : Double($0.element - low) / Double(high - low)) }
        return VStack(alignment: .leading, spacing: Gap.hair) {
            Label(L("growth.trend", ["count": .count(values.count), "low": .text(megabytes(low)), "high": .text(megabytes(high))]), systemImage: "pin.fill")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if values.count > 1 { Plot(runs: [points], kind: .line).stroke(Ink.memory, lineWidth: 2).frame(height: 32).padding(.vertical, 3).accessibilityHidden(true) }
            else { Text(L("growth.trendWaiting")).font(.subheadline).foregroundStyle(Ink.quiet) }
        }
    }

    private func confirmation(_ request: Request, _ identity: GrowthIdentity) -> some View {
        let name = request.container?.name ?? item.displayName
        let warning = request.container != nil ? "workload.\(request.action).warning" : item.engine != nil ? "workload.vm.warning" : "workload.app.warning"
        return VStack(alignment: .leading, spacing: 5) {
            Text(L("workload.\(request.action).ask", ["name": .text(name)])).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            Text(L(warning)).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                CancelButton { panel.pending = nil }
                Button(L("workload.\(request.action).confirm")) {
                    panel.pending = nil
                    if item.engine == nil { restartApp(identity) }
                    else { inspect(identity, request: request) }
                }.buttonStyle(.bordered)
            }
        }.padding(Gap.small).background(Level.caution.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: Corner.row))
            .transition(.opacity)
    }

    private func explain(_ error: Error) -> Phrase {
        (error as? Explained)?.phrase ?? Phrase("event.raw", ["text": .text(error.localizedDescription)])
    }

    private func inspect(_ identity: GrowthIdentity, request: Request? = nil) {
        panel.busy = true
        panel.pending = nil
        panel.message = nil  // keep earlier details visible until the new ones arrive
        let engine = item.engine
        DispatchQueue.global(qos: .utility).async {
            do {
                guard GrowthIdentity.current(identity.pid) == identity else { throw WorkloadError.changed }
                if let request, let engine {
                    try engine.apply(request.action, to: request.container, identity: identity)
                    if request.container == nil {
                        DispatchQueue.main.async {
                            panel.busy = false
                            panel.details = nil
                            data.notice = Phrase("growth.restarted", ["name": .text(engine.title)])
                            data.refresh()
                        }
                        return
                    }
                }
                let pid = String(identity.pid)
                let executable = command("/bin/ps", ["-p", pid, "-o", "comm="]).1.trimmingCharacters(in: .whitespacesAndNewlines)
                let cwd = command("/usr/sbin/lsof", ["-a", "-p", pid, "-d", "cwd", "-Fn"]).1.split(separator: "\n")
                    .first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
                var lines = [Phrase("growth.pid", ["pid": .text(pid)]), Phrase("event.raw", ["text": .text(executable)])]
                if let cwd, cwd != "/" { lines.append(Phrase("growth.directory", ["path": .text(cwd)])) }
                if case .podman(let name) = engine { lines.append(Phrase("growth.machine", ["name": .text(name)])) }
                let rows = try engine?.list() ?? []
                guard GrowthIdentity.current(identity.pid) == identity else { throw WorkloadError.changed }
                let found = lines
                DispatchQueue.main.async { panel.details = found; panel.containers = rows; panel.busy = false }
            } catch {
                let message = explain(error)
                DispatchQueue.main.async { panel.message = message; panel.busy = false }
            }
        }
    }

    private func restartApp(_ identity: GrowthIdentity) {
        guard let app = application, let url = app.bundleURL, GrowthIdentity.current(identity.pid) == identity else {
            panel.message = WorkloadError.changed.phrase
            return
        }
        panel.busy = true
        panel.message = nil
        Task { @MainActor in
            defer { panel.busy = false; data.refresh() }
            do {
                try checkProtection(process: item.name, rows: [], target: nil)
                guard app.terminate() else { throw WorkloadError.failed }
                for _ in 0..<120 {
                    if app.isTerminated { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                // It may be asking about unsaved work. Never open a second copy.
                guard app.isTerminated else { panel.message = Phrase("quit.open", ["name": .text(item.displayName)]); return }
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                data.notice = Phrase("growth.restarted", ["name": .text(item.displayName)])
            } catch { panel.message = explain(error) }
        }
    }
}

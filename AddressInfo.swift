import SwiftUI

struct CountryIndex {
    let v4: Data
    let v6: Data

    static let shared: CountryIndex = {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/perfwatch")
        func load(_ version: Int) -> Data {
            (try? Data(contentsOf: folder.appendingPathComponent("country-v\(version).bin"), options: .mappedIfSafe)) ?? Data()
        }
        return CountryIndex(v4: load(4), v6: load(6))
    }()

    func code(_ address: String) -> String? {
        let ipv6 = address.contains(":")
        let data = ipv6 ? v6 : v4
        let width = ipv6 ? 16 : 4
        let stride = width * 2 + 2
        var bytes = [UInt8](repeating: 0, count: width)
        guard !address.utf8.contains(0), inet_pton(ipv6 ? AF_INET6 : AF_INET, address, &bytes) == 1 else { return nil }
        if ipv6 {
            if bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
                || bytes.prefix(15).allSatisfy({ $0 == 0 }) { return "local" }
            if bytes.prefix(12) == [0,0,0,0,0,0,0,0,0,0,255,255] {
                return code(bytes.suffix(4).map(String.init).joined(separator: "."))
            }
        } else if [0,10,127].contains(bytes[0]) || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
            || (bytes[0] == 100 && (64...127).contains(bytes[1])) { return "local" }
        guard data.count % stride == 0 else { return nil }
        var low = 0, high = data.count / stride
        while low < high {
            let mid = (low + high) / 2
            let base = mid * stride
            if bytes.lexicographicallyPrecedes(data[base..<(base + width)]) { high = mid }
            else if data[(base + width)..<(base + 2 * width)].lexicographicallyPrecedes(bytes) { low = mid + 1 }
            else { return String(decoding: data[(base + 2 * width)..<(base + stride)], as: UTF8.self) }
        }
        return nil
    }
}

final class AddressDirectory: ObservableObject {
    @Published var active = false
    @Published var enabled = !UserDefaults.standard.bool(forKey: "disableReverseDNS") {
        didSet {
            UserDefaults.standard.set(!enabled, forKey: "disableReverseDNS")
            if !enabled { clear() }
        }
    }
    @Published private(set) var names = [String: String]()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .utility
        return queue
    }()
    private var generation = 0
    private var pending = Set<String>()

    func clear() {
        generation += 1
        queue.cancelAllOperations()
        pending.removeAll()
        names.removeAll()
    }

    func resolve(_ ip: String) {
        guard active, enabled, names[ip] == nil, pending.insert(ip).inserted else { return }
        let token = generation
        queue.addOperation { [weak self] in
            let name = Peer.hostname(ip) ?? "No hostname"
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.pending.remove(ip)
                self.names[ip] = name
            }
        }
    }
}

struct AddressInfo: View {
    @ObservedObject var directory: AddressDirectory
    let address: String

    var body: some View {
        let ip = String(address.prefix { $0 != "%" })
        let code = CountryIndex.shared.code(ip)
        let country = code.flatMap { Locale.current.localizedString(forRegionCode: $0) } ?? code ?? "Unknown country"
        return HStack(spacing: 6) {
            if code == "local" {
                Label("Local network", systemImage: "network")
            } else {
                Text(country).fontWeight(.medium).lineLimit(1)
                if directory.enabled {
                    Text("·")
                    let host = directory.names[ip] ?? "Resolving…"
                    Text(host).lineLimit(1).truncationMode(.middle).help(host).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption).foregroundStyle(.secondary)
        .task(id: directory.active && directory.enabled ? ip : "") {
            guard directory.active, directory.enabled, code != "local" else { return }
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            directory.resolve(ip)
        }
    }
}

struct DNSControl: View {
    @ObservedObject var directory: AddressDirectory
    var body: some View {
        HStack {
            Toggle("Hostnames", isOn: $directory.enabled).toggleStyle(.switch).controlSize(.small)
            Spacer()
            Text(directory.enabled ? "Uses system DNS · Country estimated" : "Country estimated offline")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

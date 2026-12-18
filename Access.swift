import SwiftUI

struct AddressRule {
    let ip: String
    let key: String
    let family: String

    init?(_ address: String) {
        var bytes = [UInt8](repeating: 0, count: 16)
        let v4 = inet_pton(AF_INET, address, &bytes) == 1
        guard !address.utf8.contains(0), v4 || inet_pton(AF_INET6, address, &bytes) == 1 else { return nil }
        guard v4 || !(bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255) else { return nil }
        guard v4 ? (bytes[0] != 127 && bytes[0] != 0 && bytes[0] < 224)
                 : (bytes[0] != 255 && bytes.prefix(15).contains(where: { $0 != 0 })) else { return nil }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(v4 ? AF_INET : AF_INET6, &bytes, &text, socklen_t(text.count)) != nil else { return nil }
        ip = String(cString: text)
        family = v4 ? "inet" : "inet6"
        key = bytes.prefix(v4 ? 4 : 16).map { String(format: "%02x", $0) }.joined()
    }

    static let directory = "/var/run/perfwatch-\(getuid())"
    var marker: String { Self.directory + "/" + key }
    var anchor: String { "com.apple/perfwatch-\(getuid())-" + key }

    static func paused() -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return Set(files.compactMap { file in
            guard let ip = try? String(contentsOfFile: directory + "/" + file, encoding: .utf8),
                  let rule = AddressRule(ip), rule.key == file else { return nil }
            return rule.ip
        })
    }

    // Only canonical numeric addresses and system-generated digits reach the shell.
    var filter: String { "block drop out quick \(family) from any to \(ip)" }

    func script(pause: Bool) -> String {
        let setup = """
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        dir=\(Self.directory)
        file=\(marker)
        anchor=\(anchor)
        if test -e "$dir"; then
          test ! -L "$dir"
          test "$(stat -f %u "$dir")" = 0
        fi
        """
        if !pause {
            return setup + """

            test -f "$file"
            pfctl -a "$anchor" -F rules
            rules=$(pfctl -a "$anchor" -sr)
            test -z "$rules"
            if test -f "$file.ref"; then
              pfctl -X "$(cat "$file.ref")"
              rm -f "$file.ref"
            fi
            rm -f "$file"
            """
        }
        let any = family == "inet" ? "0.0.0.0/0" : "::/0"
        return setup + """

        umask 077
        test ! -f "$file"
        pfctl -sr | grep -F 'anchor "com.apple/*"' >/dev/null
        if ! test -d "$dir"; then
          mkdir "$dir"
          chmod +a "user:$(id -un \(getuid())) allow list,search" "$dir"
        fi
        test ! -L "$dir"
        test "$(stat -f %u "$dir")" = 0
        rules=$(pfctl -a "$anchor" -sr)
        test -z "$rules"
        rule='\(filter)'
        echo "$rule" | pfctl -n -a "$anchor" -f -
        ref=$(pfctl -E 2>&1 | awk '/Token/ {print $NF}')
        case "$ref" in ''|*[!0-9]*) exit 1 ;; esac
        trap 'pfctl -a "$anchor" -F rules; pfctl -X "$ref"; rm -f "$file" "$file.ref"' EXIT
        echo "$ref" > "$file.ref"
        echo "$rule" | pfctl -a "$anchor" -f -
        pfctl -a "$anchor" -sr | grep -F 'block' >/dev/null
        printf '%s' '\(ip)' > "$file"
        chmod 644 "$file"
        pfctl -k \(any) -k \(ip)
        trap - EXIT
        """
    }

    func apply(pause: Bool) -> Bool {
        let apple = "on run argv\n do shell script (item 1 of argv) with administrator privileges\nend run"
        return command("/usr/bin/osascript", ["-e", apple, script(pause: pause)]).0 == 0
    }
}

struct CopyControl: View {
    @ObservedObject var feed: NetworkFeed
    let value: String
    let label: String
    var body: some View {
        Button { feed.copy(value) } label: {
            Image(systemName: feed.copied == value ? "checkmark" : "doc.on.doc")
        }.buttonStyle(.borderless).help(label).accessibilityLabel(label)
    }
}

struct AddressControl: View {
    @ObservedObject var feed: NetworkFeed
    let ip: String

    var body: some View {
        if let rule = AddressRule(ip) {
            let paused = feed.blocked.contains(rule.ip)
            Button {
                feed.change(rule, pause: !paused)
            } label: {
                Label(paused ? "Resume IP" : "Pause IP", systemImage: paused ? "play.fill" : "pause.fill")
            }.controlSize(.small).disabled(feed.changing != nil)
                .help("Affects all applications on this Mac. Requires administrator approval.")
        }
    }
}

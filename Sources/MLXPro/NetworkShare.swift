import SwiftUI
import SystemConfiguration

struct ShareAddress: Hashable, Identifiable {
    let device: String
    let name: String
    let ip: String
    let prefix: Int
    var id: String { "\(device)/\(ip)/\(prefix)" }

    static func scan() -> [ShareAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        let ports = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        var result: [ShareAddress] = []
        for node in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = node.pointee
            guard item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
                  let mask = item.ifa_netmask else { continue }
            let device = String(cString: item.ifa_name)
            guard device.hasPrefix("en") || device.hasPrefix("bridge") else { continue }
            let host = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let prefix = bits.nonzeroBitCount
            let ip = UInt32(bigEndian: host.s_addr)
            guard prefix > 0, prefix < 32, bits == UInt32.max << (32 - prefix),
                  (ip >> 24 == 10 && prefix >= 8) || (ip >> 20 == 0xac1 && prefix >= 12)
                  || (ip >> 16 == 0xc0a8 && prefix >= 16) else { continue }
            let port = ports.first { SCNetworkInterfaceGetBSDName($0) as String? == device }
            let name = port.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? } ?? device
            let value = [24, 16, 8, 0].map { String((ip >> $0) & 255) }.joined(separator: ".")
            result.append(.init(device: device, name: name, ip: value, prefix: prefix))
        }
        return result.sorted { $0.id < $1.id }
    }
}

@MainActor
final class NetworkShare: ObservableObject {
    @Published private(set) var addresses: [ShareAddress] = []
    @Published var selection = ""
    @Published private(set) var url = ""
    @Published private(set) var running = false
    @Published var message: String?
    private(set) var certificate = ""
    private(set) var fingerprint = ""
    private var child: Process?
    private var monitor: Task<Void, Never>?
    var selected: ShareAddress? { addresses.first { $0.id == selection } }
    var active: Bool { !url.isEmpty }

    func scan() {
        let next = ShareAddress.scan()
        guard next != addresses else { return }
        addresses = next
        if selected == nil {
            if running {
                stop()
                message = "Your network changed. Check the address before you share again."
            }
            selection = next.first?.id ?? ""
        }
    }

    func start(_ address: ShareAddress, port: Int, home: URL) {
        guard !running else { return }
        scan()
        guard selected == address else { message = "Your network changed. Pick a network again."; return }
        let process = Process(), output = Pipe()
        process.executableURL = Workspace.python
        process.arguments = ["-IBu", Workspace.runtime.appendingPathComponent("engine.py").path,
                             "share", "\(address.ip)/\(address.prefix)", String(port)]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        message = nil
        do { try process.run() }
        catch { message = "Can’t start sharing. Check that MLX is set up."; return }
        child = process
        running = true
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, self.child === process else { return }
                self.scan()
            }
        }
        // Use a separate reader. The model already has a long-lived FileHandle.bytes
        // stream and the sharing worker must report readiness while that stream is idle.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data()
            while buffer.count < 16384 && !buffer.contains(10) {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
            }
            let item = (try? JSONSerialization.jsonObject(with: buffer.prefix { $0 != 10 })) as? [String: String]
            Task { @MainActor [weak self] in
                guard let self, self.child === process else { return }
                guard item?["event"] == "shared", let pem = item?["certificate"], let hash = item?["fingerprint"],
                      let endpoint = item?["url"], endpoint == "https://\(address.ip):\(port)/v1" else {
                    self.stop()
                    self.message = item?["text"] ?? "Can’t start sharing. Check the network and port."
                    return
                }
                self.certificate = pem
                self.fingerprint = hash
                self.url = endpoint
            }
            process.waitUntilExit()
            Task { @MainActor [weak self] in
                guard let self, self.child === process else { return }
                self.stop()
                self.message = "Sharing stopped. Check your network and try again."
            }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        if let child, child.isRunning { child.terminate() }
        child = nil
        running = false
        url = ""
        certificate = ""
        fingerprint = ""
        message = nil
    }
}

extension Workspace {
    var networkUsers: [APIUser] { toolPolicy.users.filter { $0.enabled && $0.networkAllowed == true } }

    func share(_ address: ShareAddress) {
        guard online, !networkUsers.isEmpty, !toolConfigError else { return }
        var home = Self.home
        #if CHAT_DISPLAY_TEST
        if let isolatedHome { home = isolatedHome }
        #endif
        sharing.start(address, port: port, home: home)
    }
}

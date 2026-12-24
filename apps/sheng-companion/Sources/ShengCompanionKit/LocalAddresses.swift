import Foundation
import Darwin

struct NetworkAddress: Identifiable, Hashable, Sendable {
    let interface: String
    let address: String

    var id: String { "\(interface)-\(address)" }
}

enum LocalAddresses {
    /// 枚举本机已启用、非回环的 IPv4 地址（Wi-Fi / USB 有线网卡等），用于在界面显示 Windows 浏览器可访问的 URL。
    static func ipv4Addresses() -> [NetworkAddress] {
        var results: [NetworkAddress] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let flags = Int32(current.pointee.ifa_flags)
            if let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               (flags & IFF_UP) != 0,
               (flags & IFF_LOOPBACK) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let length = socklen_t(addr.pointee.sa_len)
                if getnameinfo(addr, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.isEmpty, !results.contains(where: { $0.interface == name && $0.address == ip }) {
                        results.append(NetworkAddress(interface: name, address: ip))
                    }
                }
            }
            pointer = current.pointee.ifa_next
        }
        return results.sorted {
            if $0.interface != $1.interface { return $0.interface < $1.interface }
            return $0.address < $1.address
        }
    }
}
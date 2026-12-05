//
//  LocalIPv4Subnet.swift
//  Relay
//

import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// An IPv4 network this machine is on, with the netmask its interface reports.
nonisolated struct LocalIPv4Subnet: Hashable, Sendable {
    let interfaceName: String
    let address: UInt32
    let netmask: UInt32

    var network: UInt32 { address & netmask }
    var broadcast: UInt32 { network | ~netmask }

    /// Usable host addresses on the network (excludes the network and broadcast addresses).
    var hostCount: Int {
        broadcast > network ? Int(broadcast - network - 1) : 0
    }

    /// Hosts to probe in a sweep: every host on the network, or, when the network has more
    /// than `maxHosts`, only the /24 that holds this machine's address.
    func sweepHosts(maxHosts: Int = LocalIPv4Subnet.defaultMaxSweepHosts) -> [UInt32] {
        let count = hostCount
        guard count > 0 else { return [] }
        if count <= maxHosts {
            return Array((network + 1)...(network + UInt32(count)))
        }
        let base = address & 0xFFFF_FF00
        return Array((base + 1)...(base + 254))
    }

    /// Covers a /23, the largest network swept in full.
    static let defaultMaxSweepHosts = 512
}

nonisolated enum LocalSubnets {
    /// The private IPv4 networks of every interface that is up (loopback excluded).
    static func current() -> [LocalIPv4Subnet] {
        #if canImport(Darwin)
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var subnets: [LocalIPv4Subnet] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = ptr {
            defer { ptr = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = entry.pointee.ifa_netmask, mask.pointee.sa_family == sa_family_t(AF_INET),
                  let cName = entry.pointee.ifa_name else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard netmask != 0, netmask != UInt32.max, isPrivate(address) else { continue }
            let subnet = LocalIPv4Subnet(interfaceName: String(cString: cName), address: address, netmask: netmask)
            if !subnets.contains(subnet) { subnets.append(subnet) }
        }
        return subnets
        #else
        return []
        #endif
    }

    /// The network a TCP sweep should cover: the built-in Wi-Fi/Ethernet port first, then
    /// other Ethernet ports, then anything else; self-assigned (169.254) addresses last.
    static func primary(from subnets: [LocalIPv4Subnet] = current()) -> LocalIPv4Subnet? {
        func rank(_ subnet: LocalIPv4Subnet) -> Int {
            let linkLocalPenalty = isLinkLocal(subnet.address) ? 10 : 0
            switch subnet.interfaceName {
            case "en0", "en1": return linkLocalPenalty
            case let name where name.hasPrefix("en"): return linkLocalPenalty + 1
            default: return linkLocalPenalty + 2
            }
        }
        return subnets.enumerated()
            .min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?
            .element
    }

    static func isPrivate(_ value: UInt32) -> Bool {
        (value & 0xFF00_0000) == 0x0A00_0000          // 10.0.0.0/8
            || (value & 0xFFF0_0000) == 0xAC10_0000   // 172.16.0.0/12
            || (value & 0xFFFF_0000) == 0xC0A8_0000   // 192.168.0.0/16
            || isLinkLocal(value)
    }

    static func isLinkLocal(_ value: UInt32) -> Bool {
        (value & 0xFFFF_0000) == 0xA9FE_0000          // 169.254.0.0/16
    }

    static func string(from value: UInt32) -> String {
        "\(value >> 24).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
    }

    static func value(from string: String) -> UInt32? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let octet = UInt8(part) else { return nil }
            value = (value << 8) | UInt32(octet)
        }
        return value
    }
}

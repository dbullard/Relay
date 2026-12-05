import XCTest
@testable import Relay

final class LocalIPv4SubnetTests: XCTestCase {
    private func subnet(_ name: String, _ address: String, _ netmask: String) -> LocalIPv4Subnet {
        LocalIPv4Subnet(
            interfaceName: name,
            address: LocalSubnets.value(from: address)!,
            netmask: LocalSubnets.value(from: netmask)!
        )
    }

    private func strings(_ hosts: [UInt32]) -> [String] {
        hosts.map(LocalSubnets.string(from:))
    }

    // MARK: - Sweep hosts

    func testSlash23SweepsBothHalves() {
        // A Mac at .61.x on a /23 must still reach consoles at .60.x.
        let hosts = strings(subnet("en0", "10.11.61.106", "255.255.254.0").sweepHosts())
        XCTAssertEqual(hosts.count, 510)
        XCTAssertEqual(hosts.first, "10.11.60.1")
        XCTAssertEqual(hosts.last, "10.11.61.254")
        XCTAssertTrue(hosts.contains("10.11.60.114"))
        XCTAssertTrue(hosts.contains("10.11.60.255"))
        XCTAssertTrue(hosts.contains("10.11.61.0"))
    }

    func testSlash24SweepsOnlyItsOwnHosts() {
        let hosts = strings(subnet("en0", "192.168.1.20", "255.255.255.0").sweepHosts())
        XCTAssertEqual(hosts.count, 254)
        XCTAssertEqual(hosts.first, "192.168.1.1")
        XCTAssertEqual(hosts.last, "192.168.1.254")
    }

    func testSlash25UsesItsRealBoundaries() {
        let hosts = strings(subnet("en0", "192.168.1.200", "255.255.255.128").sweepHosts())
        XCTAssertEqual(hosts.count, 126)
        XCTAssertEqual(hosts.first, "192.168.1.129")
        XCTAssertEqual(hosts.last, "192.168.1.254")
    }

    func testLargeNetworkFallsBackToTheLocalSlash24() {
        let hosts = strings(subnet("en0", "10.20.30.40", "255.255.0.0").sweepHosts())
        XCTAssertEqual(hosts.count, 254)
        XCTAssertEqual(hosts.first, "10.20.30.1")
        XCTAssertEqual(hosts.last, "10.20.30.254")
    }

    func testPointToPointNetworksHaveNoHostsToSweep() {
        XCTAssertTrue(subnet("en5", "10.0.0.1", "255.255.255.254").sweepHosts().isEmpty)
    }

    func testBroadcastAddress() {
        XCTAssertEqual(LocalSubnets.string(from: subnet("en0", "10.11.61.106", "255.255.254.0").broadcast), "10.11.61.255")
    }

    // MARK: - Primary interface

    func testBuiltInPortIsPreferredOverOtherInterfaces() {
        let vm = subnet("bridge100", "10.211.55.2", "255.255.255.0")
        let dock = subnet("en7", "192.168.50.10", "255.255.255.0")
        let builtIn = subnet("en0", "10.11.61.106", "255.255.254.0")
        XCTAssertEqual(LocalSubnets.primary(from: [vm, dock, builtIn]), builtIn)
        XCTAssertEqual(LocalSubnets.primary(from: [vm, dock]), dock)
    }

    func testSelfAssignedAddressIsALastResort() {
        let selfAssigned = subnet("en0", "169.254.10.20", "255.255.0.0")
        let other = subnet("bridge100", "10.211.55.2", "255.255.255.0")
        XCTAssertEqual(LocalSubnets.primary(from: [selfAssigned, other]), other)
        XCTAssertEqual(LocalSubnets.primary(from: [selfAssigned]), selfAssigned)
    }

    func testNoSubnetsMeansNoPrimary() {
        XCTAssertNil(LocalSubnets.primary(from: []))
    }

    // MARK: - Addresses

    func testPrivateRanges() {
        for address in ["10.1.2.3", "172.16.0.1", "172.31.255.254", "192.168.0.1", "169.254.1.1"] {
            XCTAssertTrue(LocalSubnets.isPrivate(LocalSubnets.value(from: address)!), address)
        }
        for address in ["172.32.0.1", "8.8.8.8", "100.109.197.124", "192.169.0.1"] {
            XCTAssertFalse(LocalSubnets.isPrivate(LocalSubnets.value(from: address)!), address)
        }
    }

    func testAddressParsing() {
        XCTAssertEqual(LocalSubnets.value(from: "10.11.61.106").map(LocalSubnets.string(from:)), "10.11.61.106")
        XCTAssertNil(LocalSubnets.value(from: "10.11.61"))
        XCTAssertNil(LocalSubnets.value(from: "10.11.61.256"))
        XCTAssertNil(LocalSubnets.value(from: "10..61.1"))
    }

    // MARK: - Completion gate

    func testProbeCompletionRunsOnceFromConcurrentCallers() {
        let counter = DiscoveryScanCounters()
        let gate = ProbeCompletionGate { counter.increment("fired") }
        DispatchQueue.concurrentPerform(iterations: 50) { _ in gate.fire() }
        XCTAssertEqual(counter.value("fired"), 1)
    }
}

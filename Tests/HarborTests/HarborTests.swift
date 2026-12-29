import XCTest

@testable import Harbor

final class HarborTests: XCTestCase {
    func testOrigin() throws {
        XCTAssertEqual(try Profile().origin().host, "192.168.1.1")
        for bad in [
            "http://example.org", "https://user@example.org", "https://example.org/test", "https://example.org?x=y",
            "https://example.org:99999",
        ] {
            XCTAssertThrowsError(try Profile(address: bad).origin())
        }
    }
    func testParsing() throws {
        for (section, json) in [
            (SectionID.gateways, #"{"status":"ok","items":[{"name":"WAN"}]}"#),
            (.services, #"{"rows":[{"name":"DNS","running":1}]}"#), (.rules, #"{"rows":[{"action":"pass"}]}"#),
            (.devices, #"[{"ip":"192.0.2.10"}]"#),
        ] {
            XCTAssertEqual(try API.parse(Data(json.utf8), section).count, 1)
            XCTAssertThrowsError(try API.parse(Data("{}".utf8), section))
        }
        XCTAssertThrowsError(try API.parse(Data(#"{"status":"failed","items":[]}"#.utf8), .gateways))
    }
    @MainActor func testTraffic() async throws {
        let model = Monitor()
        model.rows[.overview] = try API.parse(
            Data(#"{"statistics":{"[WAN] (igb0) / link":{"name":"igb0","received-bytes":100,"sent-bytes":200}}}"#.utf8),
            .overview)
        let start = Date()
        model.record(start)
        XCTAssertTrue(model.samples.isEmpty)
        model.rows[.overview]?[0]["received-bytes"] = "1250100"
        model.record(start.addingTimeInterval(10))
        XCTAssertEqual(model.samples.last?.incoming, 1)
        model.rows[.overview]?[0]["received-bytes"] = "0"
        model.record(start.addingTimeInterval(20))
        XCTAssertTrue(model.samples.isEmpty)
    }
}

extension HarborTests {
    func testEachResponseKeepsItsSection() async throws {
        let results = await Monitor.load { id in
            if id == .services { throw Problem("Denied") }
            return [["source": id.rawValue]]
        }
        XCTAssertEqual(results.count, SectionID.allCases.count)
        for id in SectionID.allCases {
            if id == .services {
                XCTAssertThrowsError(try results[id]?.get())
            } else {
                XCTAssertEqual(try results[id]?.get().first?["source"], id.rawValue)
            }
        }
    }
    func testAccessDeniedDetailsMissingPrivileges() {
        for section in SectionID.network {
            XCTAssertNotNil(API.privilege(for: section.path), "Missing privilege mapping for \(section.rawValue)")
        }
        let readDenied = API.accessDenied(for: "firewall/filter/searchRule")
        XCTAssertEqual(readDenied.privileges, ["Firewall: Rules [new]"])
        XCTAssertFalse(readDenied.write)
        XCTAssertTrue(readDenied.localizedDescription.hasPrefix("Access denied."))
        XCTAssertTrue(readDenied.localizedDescription.contains("Firewall: Rules [new]"))

        let writeDenied = API.accessDenied(for: "firewall/filter/addRule", body: Data("{}".utf8))
        XCTAssertTrue(writeDenied.write)
        XCTAssertTrue(writeDenied.localizedDescription.contains("Firewall: Rules [new]"))
        XCTAssertTrue(writeDenied.localizedDescription.contains("System: Deny config write"))

        let serviceSearch = API.accessDenied(for: "core/service/search", body: Data("{}".utf8))
        XCTAssertFalse(serviceSearch.write)
        XCTAssertTrue(serviceSearch.localizedDescription.contains("Status: Services"))

        let combined = AccessDenied(
            privileges: ["Services: Dnsmasq DNS/DHCP: Settings", "Services: DHCP: Kea(v4)"], write: false)
        XCTAssertTrue(combined.localizedDescription.contains("Services: Dnsmasq DNS/DHCP: Settings"))
        XCTAssertTrue(combined.localizedDescription.contains("Services: DHCP: Kea(v4)"))

        let summary = Monitor.connectionFailure(
            sections: SectionID.primary,
            problems: Dictionary(
                uniqueKeysWithValues: SectionID.primary.map {
                    ($0, API.accessDenied(for: $0.path).localizedDescription)
                }),
            denied: SectionID.primary)
        XCTAssertTrue(summary.hasPrefix("Access denied."))
        XCTAssertTrue(summary.contains("Diagnostics: Netstat"))
        XCTAssertTrue(summary.contains("Lobby: Dashboard"))
        XCTAssertTrue(summary.contains("Firewall: Rules [new]"))

        let summary267 = Monitor.connectionFailure(
            sections: [.rules],
            problems: [.rules: API.accessDenied(for: "firewall/filter/search_rule", version: .init(major: 26, minor: 7)).localizedDescription],
            denied: [.rules, .overview],
            version: .init(major: 26, minor: 7))
        XCTAssertTrue(summary267.contains("Firewall: Rules"))
        XCTAssertFalse(summary267.contains("Firewall: Rules [new]"))
    }
    func testUnavailableFeatureMessagesAreScopedToTheirEndpoints() {
        XCTAssertNotNil(API.unavailableFeature("firewall/d_nat/searchRule"))
        XCTAssertNotNil(API.unavailableFeature("unbound/settings/getDnsbl"))
        XCTAssertNotNil(API.unavailableFeature("unbound/settings/search_dnsbl"))
        XCTAssertNil(API.unavailableFeature("unbound/settings/searchHostOverride"))
        XCTAssertNil(API.unavailableFeature("firewall/source_nat/searchRule"))
    }

    func testMultipleOPNsenseAPIVersions() throws {
        // Version parsing and capability flags
        let v247 = try XCTUnwrap(OPNsenseVersion(parsing: "24.7.12"))
        let v251 = try XCTUnwrap(OPNsenseVersion(parsing: "25.1.5"))
        let v257 = try XCTUnwrap(OPNsenseVersion(parsing: "25.7"))
        let v261 = try XCTUnwrap(OPNsenseVersion(parsing: "26.1.11_10"))
        let v267 = try XCTUnwrap(OPNsenseVersion(parsing: "OPNsense 26.7.2-amd64, FreeBSD 14.3"))
        let v2610 = try XCTUnwrap(OPNsenseVersion(parsing: "26.10"))
        XCTAssertNil(OPNsenseVersion(parsing: ""))
        XCTAssertNil(OPNsenseVersion(parsing: "unknown"))

        XCTAssertFalse(v247.usesSnakeCase)
        XCTAssertFalse(v251.usesSnakeCase)
        XCTAssertTrue(v257.usesSnakeCase)
        XCTAssertTrue(v261.usesSnakeCase)
        XCTAssertTrue(v267.usesSnakeCase)
        XCTAssertTrue(v2610.usesSnakeCase)

        XCTAssertFalse(v247.supported)
        XCTAssertTrue(v251.supported)
        XCTAssertFalse(v247.supportsSavepoint)
        let oldProfile = Data(#"{"apiVersion":"24.7 – 25.1 (camelCase)"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: oldProfile).apiVersion, .legacy)
        XCTAssertTrue(v251.supportsSavepoint)
        XCTAssertTrue(v257.supportsSavepoint)
        XCTAssertTrue(v261.supportsSavepoint)
        XCTAssertFalse(v267.supportsSavepoint)
        XCTAssertFalse(v2610.supportsSavepoint)

        XCTAssertFalse(v251.usesUnifiedKeaLeases)
        XCTAssertFalse(v257.usesUnifiedKeaLeases)
        XCTAssertTrue(v261.usesUnifiedKeaLeases)
        XCTAssertTrue(v267.usesUnifiedKeaLeases)

        // Route conversion preserves controller underscores and parameter segments
        XCTAssertEqual(
            API.snakeCase("diagnostics/interface/getInterfaceStatistics"),
            "diagnostics/interface/get_interface_statistics")
        XCTAssertEqual(
            API.camelCase("diagnostics/interface/get_interface_statistics"),
            "diagnostics/interface/getInterfaceStatistics")
        XCTAssertEqual(API.snakeCase("firewall/d_nat/searchRule"), "firewall/d_nat/search_rule")
        XCTAssertEqual(API.camelCase("firewall/d_nat/search_rule"), "firewall/d_nat/searchRule")
        XCTAssertEqual(API.camelCase("firewall/source_nat/add_rule"), "firewall/source_nat/addRule")
        let insight = "diagnostics/networkinsight/timeserie/FlowInterfaceTotals/octets/100/200/3600/if,direction"
        XCTAssertEqual(API.snakeCase(insight), insight)
        let backup = "core/backup/revertBackup/config-1726231234.0097.xml"
        XCTAssertEqual(API.snakeCase(backup), "core/backup/revert_backup/config-1726231234.0097.xml")

        // Privilege lookup works for both snake_case and camelCase, plus Kea leases4
        XCTAssertEqual(API.privilege(for: "diagnostics/interface/get_interface_statistics"), "Diagnostics: Netstat")
        XCTAssertEqual(API.privilege(for: "diagnostics/interface/getInterfaceStatistics"), "Diagnostics: Netstat")
        XCTAssertEqual(API.privilege(for: "kea/leases4/search"), "Services: DHCP: Kea(v4)")
        XCTAssertEqual(API.privilege(for: "kea/leases/search"), "Services: DHCP: Kea(v4)")

        // Candidate path selection and fallback ordering
        let origin = "https://192.0.2.99"
        APICompatibilityCache.shared.reset(for: origin)
        defer { APICompatibilityCache.shared.reset(for: origin) }

        let autoAPI = API(Profile(address: origin, apiVersion: .automatic))
        let autoCandidates = autoAPI.candidatePaths(for: "diagnostics/interface/getInterfaceStatistics")
        XCTAssertEqual(
            autoCandidates.map(\.path),
            ["diagnostics/interface/get_interface_statistics", "diagnostics/interface/getInterfaceStatistics"])

        APICompatibilityCache.shared.record(.camelCase, for: origin, path: "diagnostics/interface/getInterfaceStatistics")
        let learnedCandidates = autoAPI.candidatePaths(for: "diagnostics/interface/getInterfaceStatistics")
        XCTAssertEqual(
            learnedCandidates.map(\.path),
            ["diagnostics/interface/getInterfaceStatistics", "diagnostics/interface/get_interface_statistics"])

        let v267API = API(Profile(address: origin, apiVersion: .v26_7))
        XCTAssertEqual(
            v267API.candidatePaths(for: "diagnostics/interface/getInterfaceStatistics").map(\.path),
            ["diagnostics/interface/get_interface_statistics"])

        let legacyAPI = API(Profile(address: origin, apiVersion: .legacy))
        XCTAssertEqual(
            legacyAPI.candidatePaths(for: "diagnostics/interface/get_interface_statistics").map(\.path),
            ["diagnostics/interface/getInterfaceStatistics"])

        // Explicit APIVersion overrides savepoint behavior even when firmware is unreadable
        XCTAssertFalse(PolicyClient.usesTimer(resource: .rule, version: "", apiVersion: .v26_7))
        XCTAssertTrue(PolicyClient.usesTimer(resource: .rule, version: "", apiVersion: .v25_7))
        XCTAssertTrue(PolicyClient.usesTimer(resource: .rule, version: "", apiVersion: .legacy))

        // Backwards-compatible decoding of existing Keychain Profile JSON without apiVersion
        let legacyJSON = Data(#"{"address":"https://10.0.0.1","key":"k","secret":"s","pin":"p"}"#.utf8)
        let decoded = try JSONDecoder().decode(Profile.self, from: legacyJSON)
        XCTAssertEqual(decoded.apiVersion, .automatic)
    }
}

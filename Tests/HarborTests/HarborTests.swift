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

        // Backwards-compatible decoding of existing Keychain Profile JSON without apiVersion
        let legacyJSON = Data(#"{"address":"https://10.0.0.1","key":"k","secret":"s","pin":"p"}"#.utf8)
        let decoded = try JSONDecoder().decode(Profile.self, from: legacyJSON)
        XCTAssertEqual(decoded.apiVersion, .automatic)
    }
}

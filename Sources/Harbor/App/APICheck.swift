import SwiftUI

/// Only read blank editor forms. A successful GET cannot establish write privileges.
struct APICheck: Identifiable, Sendable {
    let resource: Resource
    let result: AccessResult
    var status: String { result.state.rawValue }
    var message: String { result.message }
    var id: Resource { resource }
    var passed: Bool { message.isEmpty }

    static func read(_ resource: Resource, from client: PolicyClient) async throws -> Self {
        let path = resource.root + "/get" + resource.noun
        try Task.checkCancellation()
        do {
            _ = try await client.read(resource)
            return Self(resource: resource, result: AccessResult(nil, path: path))
        } catch {
            try Task.checkCancellation()
            return Self(resource: resource, result: AccessResult(error, path: path))
        }
    }

    static func report(_ results: [Self], firmware: String, mode: APIVersion) -> String {
        let version = OPNsenseVersion(parsing: firmware).map { "\($0.major).\($0.minor)" } ?? "Unknown"
        let header = [
            "OPNsense release family · " + version, "API mode · " + mode.rawValue,
            "Read-only editor checks. Write access was not tested.",
        ]
        return
            (header
            + results.map {
                // Only include fixed labels and route names. Network errors may contain private host names.
                [$0.resource.section.rawValue, $0.status, "GET /api/" + $0.resource.root + "/get" + $0.resource.noun]
                    .joined(separator: " · ")
            }).joined(separator: "\n")
    }
}

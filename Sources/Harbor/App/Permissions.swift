import Foundation

/// Evidence belongs to the current connection. Reading a form never establishes write access.
struct Permissions {
    let id = UUID()
    var pages: [SectionID: AccessResult] = [:]
    var editors: [Resource: APICheck] = [:]
    var deniedWrites: [Resource: String] = [:]
    var vpn: AccessResult?
    var firmware: AccessResult?
    var checked: Date?
    var running = false

    mutating func record(_ section: SectionID, error: Error?) {
        let result = AccessResult(error, path: section.path)
        // A timeout should neither grant nor revoke a privilege.
        if result.state == .unknown, pages[section]?.blocked == true { return }
        pages[section] = result
    }

    mutating func record(_ check: APICheck) {
        if check.result.state == .unknown, editors[check.resource]?.result.blocked == true { return }
        editors[check.resource] = check
    }

    func restriction(_ kind: Resource) -> String? {
        if let reason = deniedWrites[kind] { return reason }
        if let form = editors[kind], form.result.blocked { return form.message }
        if let page = pages[kind.section], page.blocked { return page.message }
        return nil
    }
}

struct AccessResult: Sendable {
    enum State: String, Sendable {
        case readable = "Readable"
        case denied = "Access denied"
        case unavailable = "Unavailable"
        case unknown = "Check failed"
    }
    let state: State
    let message: String
    var blocked: Bool { state == .denied || state == .unavailable }

    init(_ error: Error?, path: String) {
        message = error?.localizedDescription ?? ""
        if error == nil {
            state = .readable
        } else if error is AccessDenied {
            state = .denied
        } else if error is Problem, message == API.unavailableFeature(path)?.localizedDescription {
            state = .unavailable
        } else {
            state = .unknown
        }
    }
}

extension Monitor {
    var readOnly: Bool { live && profile.readOnly }
    var vpnBlocked: Bool { readOnly || permissions.vpn?.blocked == true }
    var updatesBlocked: Bool { readOnly || permissions.firmware?.blocked == true }
    func suggestionSchema(_ kind: Resource) async throws -> FormSchema {
        if !live { return Demo.schema(kind, rows: rows.all) }
        return try await PolicyClient(api: reader()).prepare(EditRequest(resource: kind)).schema
    }

    func editRestriction(_ kind: Resource) -> String? {
        if readOnly { return "Read-only mode is on. Changes cannot be applied." }
        guard live, let reason = permissions.restriction(kind) else { return nil }
        return reason + " Refresh permissions in Settings → API access after correcting access."
    }

    func pageBlocked(_ section: SectionID) -> Bool {
        // VPN configuration and live tunnel status use different privileges.
        live && ![.system, .overview, .tunnels].contains(section) && permissions.pages[section]?.blocked == true
    }

    func recordWriteFailure(_ error: Error, resource: Resource) {
        guard live else { return }
        let cause = (error as? CommitFailure)?.permissionFailure ?? error
        if (cause as? Problem)?.readOnly == true {
            enforceReadOnly()
        } else if let denial = cause as? AccessDenied, denial.write {
            permissions.deniedWrites[resource] = denial.localizedDescription
        }
    }
}

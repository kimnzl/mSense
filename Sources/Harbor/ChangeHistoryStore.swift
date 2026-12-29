import CryptoKit
import Foundation

/// One bounded, atomic snapshot per firewall. The demo has its own address.
struct ChangeHistoryStore {
    static let root = URL.applicationSupportDirectory.appending(path: "Harbor/ChangeHistory", directoryHint: .isDirectory)
    static let limit = 200
    let folder: URL
    let file: URL

    init(_ address: String, in folder: URL = Self.root) {
        self.folder = folder
        let key = address.hasPrefix("https://") ? "https://" + Profile(address: address).id : address.lowercased()
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        file = folder.appending(path: hash + ".json")
    }

    func load() throws -> [HistoryEntry] {
        do {
            let entries = try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
            return Array(entries.prefix(Self.limit))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func save(_ entries: [HistoryEntry]) throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var directory = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(Array(entries.prefix(Self.limit))).write(to: file, options: .atomic)
    }

    func erase() throws {
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
    }
}

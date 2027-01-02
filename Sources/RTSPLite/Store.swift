import Foundation

struct Camera: Codable, Equatable {
    var id = UUID()
    var name: String
    var url: String
    /// Fallback addresses, tried in order when `url` (the primary) is unreachable.
    var backups: [String]?
    /// Off unless enabled per camera; nil in files saved before the option existed.
    var audio: Bool?
    /// Skip the UDP attempt on plain rtsp:// addresses.
    var tcpOnly: Bool?
    /// True while the user has switched this camera off: no connection, no tile.
    var disconnected: Bool?
}

/// Settings live in ~/Library/Application Support/Upinel RTSP Lite/cameras.json
/// (owner-only, since camera URLs carry access tokens).
struct Settings: Codable {
    var cameras: [Camera] = []
    var floatOnTop = false

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Upinel RTSP Lite/cameras.json")
    }

    static func load() -> Settings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return settings
    }

    func save() {
        let file = Settings.file
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(self).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            NSLog("Upinel RTSP Lite: could not save settings: \(error)")
        }
    }
}

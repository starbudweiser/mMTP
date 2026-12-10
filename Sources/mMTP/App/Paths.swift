import Foundation

enum Paths {
    static var isDev: Bool {
        (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev")
    }

    static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = isDev ? "mMTP Dev" : "mMTP"
        let dir = base.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var preferencesURL: URL {
        appSupportDir.appendingPathComponent("settings.json")
    }

    static var devicePrefsURL: URL {
        appSupportDir.appendingPathComponent("devices.json")
    }
}

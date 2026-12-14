import Foundation

enum Paths {
    static var isDev: Bool {
        (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev")
    }

    static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = isDev ? "mMTP Dev" : "mMTP"
        let dir = base.appendingPathComponent(folder, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        return dir
    }

    static var preferencesURL: URL {
        appSupportDir.appendingPathComponent("settings.json")
    }

    static var devicePrefsURL: URL {
        appSupportDir.appendingPathComponent("devices.json")
    }
}

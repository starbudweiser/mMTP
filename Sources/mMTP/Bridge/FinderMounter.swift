import AppKit
import Foundation
import NetFS

/// Montage et éjection natifs dans le Finder via NetFS / mount_webdav (sans kext ni macFUSE).
enum FinderMounter {
    enum MountError: LocalizedError {
        case netfsFailed(Int32)
        case mountPointMissing
        case ejectFailed(String)

        var errorDescription: String? {
            switch self {
            case .netfsFailed(let code): return "NetFS (\(code))"
            case .mountPointMissing: return "Point de montage introuvable"
            case .ejectFailed(let msg): return msg
            }
        }
    }

    /// Monte une URL WebDAV locale dans `/Volumes/` et renvoie le point de montage réel.
    static func mount(webdavURL: URL, volumeName: String, user: String? = nil, password: String? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let openOpts = NSMutableDictionary()
                openOpts[kNAUIOptionKey as String] = kNAUIOptionNoUI as String
                openOpts[kNetFSAllowLoopbackKey as String] = true
                if user == nil {
                    openOpts[kNetFSUseGuestKey as String] = true
                }
                var mountpoints: Unmanaged<CFArray>?
                let status = NetFSMountURLSync(
                    webdavURL as CFURL,
                    nil,
                    user as CFString?,
                    password as CFString?,
                    openOpts as CFMutableDictionary,
                    nil,
                    &mountpoints
                )
                if (status == 0 || status == EEXIST),
                   let array = mountpoints?.takeRetainedValue() as? [String],
                   let first = array.first {
                    cont.resume(returning: URL(fileURLWithPath: first))
                    return
                }
                cont.resume(throwing: MountError.netfsFailed(status))
            }
        }
    }

    static func eject(mountURL: URL, force: Bool = false) async throws {
        if !force {
            do {
                try await MainActor.run {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: mountURL)
                }
                return
            } catch {
                // Fallback diskutil
            }
        }
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let args = force ? ["unmount", "force", mountURL.path] : ["unmount", mountURL.path]
                let (code, output) = runProcess("/usr/sbin/diskutil", args)
                if code == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: MountError.ejectFailed(output.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
    }

    @MainActor static func openInFinder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private static func sanitizeVolumeName(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "mMTP Volume" : cleaned
    }

    private static func runProcess(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

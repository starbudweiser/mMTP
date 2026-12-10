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
    static func mount(webdavURL: URL, volumeName: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                // 1. Tentative native via NetFSMountURLSync
                let openOpts: NSMutableDictionary = [kNAUIOptionKey: kNAUIOptionNoUI]
                let mountOpts: NSMutableDictionary = [kNetFSAllowSubMountsKey: true]
                var mountpoints: Unmanaged<CFArray>?
                let status = NetFSMountURLSync(
                    webdavURL as CFURL,
                    nil,
                    nil,
                    nil,
                    openOpts as CFMutableDictionary,
                    mountOpts as CFMutableDictionary,
                    &mountpoints
                )
                if status == 0,
                   let array = mountpoints?.takeRetainedValue() as? [String],
                   let first = array.first {
                    cont.resume(returning: URL(fileURLWithPath: first))
                    return
                }

                // 2. Fallback via /sbin/mount_webdav sur un dossier dédié dans /Volumes
                let safeName = sanitizeVolumeName(volumeName)
                let fallbackPoint = URL(fileURLWithPath: "/Volumes/\(safeName)")
                do {
                    try FileManager.default.createDirectory(at: fallbackPoint, withIntermediateDirectories: true)
                    let (exitCode, output) = runProcess("/sbin/mount_webdav", ["-S", "-v", safeName, webdavURL.absoluteString, fallbackPoint.path])
                    if exitCode == 0 {
                        cont.resume(returning: fallbackPoint)
                    } else {
                        try? FileManager.default.removeItem(at: fallbackPoint)
                        cont.resume(throwing: MountError.ejectFailed(output.isEmpty ? "mount_webdav (\(exitCode))" : output))
                    }
                } catch {
                    cont.resume(throwing: status != 0 ? MountError.netfsFailed(status) : error)
                }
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

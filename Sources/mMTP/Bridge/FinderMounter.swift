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

    /// Démonte d'anciens volumes WebDAV `127.0.0.1` dont le port ne répond plus (évite les doublons `-1` et timeouts Finder).
    static func cleanupStaleMounts(matchingSlug slug: String) {
        let (_, output) = runProcess("/sbin/mount", [])
        for line in output.components(separatedBy: .newlines) {
            // Exemple : http://127.0.0.1:52190/huion-note-e/ on /Volumes/huion-note-e (webdav, ...)
            guard line.hasPrefix("http://127.0.0.1:"),
                  let onRange = line.range(of: " on "),
                  let parenRange = line.range(of: " (webdav") else { continue }
            let urlStr = String(line[..<onRange.lowerBound])
            let mountPath = String(line[onRange.upperBound..<parenRange.lowerBound])
            guard let url = URL(string: urlStr),
                  let port = url.port,
                  url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == slug else { continue }
            if mountPath.hasPrefix("/Volumes/"), !isLocalPortListening(UInt16(port)) {
                _ = runProcess("/usr/sbin/diskutil", ["unmount", "force", mountPath])
            }
        }
    }

    private static func isLocalPortListening(_ port: UInt16) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = port.bigEndian
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    /// Monte une URL WebDAV locale dans `/Volumes/` et renvoie le point de montage réel.
    static func mount(webdavURL: URL, volumeName: String, user: String? = nil, password: String? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let slug = webdavURL.lastPathComponent
                if !slug.isEmpty {
                    cleanupStaleMounts(matchingSlug: slug)
                }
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

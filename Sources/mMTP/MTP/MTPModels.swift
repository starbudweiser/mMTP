import Foundation

enum MTPError: LocalizedError, Equatable {
    case deviceNotFound
    case interfaceBusy
    case permissionDenied
    case protocolError(UInt16)
    case usbError(Int32)
    case timeout
    case invalidResponse
    case disconnected
    case notFound
    case readOnly

    var errorDescription: String? {
        switch self {
        case .deviceNotFound: return L.t("err.device_not_found")
        case .interfaceBusy: return L.t("err.usb_claim")
        case .permissionDenied: return L.t("state.auth_required")
        case .protocolError(let code): return String(format: "MTP 0x%04X", code)
        case .usbError(let code): return String(format: "IOKit USB 0x%08X", UInt32(bitPattern: code))
        case .timeout: return L.t("err.timeout")
        case .invalidResponse: return L.t("err.invalid_response")
        case .disconnected: return L.t("err.disconnected")
        case .notFound: return L.t("err.not_found")
        case .readOnly: return L.t("err.read_only")
        }
    }
}

struct MTPDeviceDescriptor: Identifiable, Hashable, Sendable {
    let id: String              // ex. "usb-0x14200000"
    let locationID: UInt32
    let vendorID: UInt16
    let productID: UInt16
    let productName: String
    let manufacturer: String
    let serialNumber: String
    let speedLabel: String

    /// Clé des préférences : suit l'appareil (numéro de série) et non le port USB.
    var prefsKey: String {
        "\(vendorID)-\(productID)-\(serialNumber)"
    }

    var hexIDs: String {
        String(format: "0x%04X:0x%04X", vendorID, productID)
    }

    var monogram: String {
        let words = productName.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count >= 2 {
            return String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
        }
        return String(productName.prefix(2)).uppercased()
    }

    var slug: String {
        Self.asciiSlug(productName, fallback: "device-\(locationID)")
    }

    static func asciiSlug(_ raw: String, fallback: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let mapped = folded.unicodeScalars.map { scalar -> Character in
            if scalar.isASCII && ((scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)) {
                return Character(scalar)
            }
            return "-"
        }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? fallback : collapsed
    }
}

struct MTPStorageInfo: Identifiable, Hashable, Sendable {
    var id: UInt32 { storageID }
    let storageID: UInt32
    let storageType: UInt16
    let filesystemType: UInt16
    let accessCapability: UInt16
    let maxCapacity: UInt64
    let freeSpaceInBytes: UInt64
    let description: String
    let volumeLabel: String

    var displayName: String {
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDesc.isEmpty { return trimmedDesc }
        let trimmedLabel = volumeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty { return trimmedLabel }
        return String(format: "Storage %08X", storageID)
    }

    var usedBytes: UInt64 {
        maxCapacity >= freeSpaceInBytes ? maxCapacity - freeSpaceInBytes : 0
    }

    var usedRatio: Double {
        guard maxCapacity > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(maxCapacity)))
    }

    var isReadOnly: Bool {
        accessCapability == 0x0001 || accessCapability == 0x0002
    }

    var slug: String {
        MTPDeviceDescriptor.asciiSlug(displayName, fallback: String(format: "vol-%08x", storageID))
    }
}

struct MTPObjectInfo: Identifiable, Hashable, Sendable {
    var id: UInt32 { handle }
    let handle: UInt32
    let storageID: UInt32
    let formatCode: UInt16
    let parentHandle: UInt32
    let filename: String
    let size: UInt64
    let modificationDate: Date
    let creationDate: Date

    var isFolder: Bool { formatCode == 0x3001 }
}

enum VolumeMountStatus: Equatable, Sendable {
    case available
    case mounting
    case mounted(URL)
    case ejecting
    case error(String)

    var isMounted: Bool {
        if case .mounted = self { return true }
        return false
    }

    var mountURL: URL? {
        if case .mounted(let url) = self { return url }
        return nil
    }
}

struct MTPVolumeState: Identifiable, Equatable, Sendable {
    let id: String          // "\(deviceID)/\(storageID)"
    let deviceID: String
    let storage: MTPStorageInfo
    let webdavPath: String  // ex. "/huion-x50-internal"
    var status: VolumeMountStatus
}

enum DeviceConnectionState: Equatable, Sendable {
    case ready
    case authRequired
    case busy(String)
}

struct DeviceBehaviorPrefs: Codable, Equatable, Sendable {
    var autoMount: Bool = true
    var openFinderOnMount: Bool = true
    var showHiddenFiles: Bool = false
}

struct MTPDeviceState: Identifiable, Equatable, Sendable {
    let descriptor: MTPDeviceDescriptor
    var connectionState: DeviceConnectionState
    var volumes: [MTPVolumeState]
    var behavior: DeviceBehaviorPrefs

    var id: String { descriptor.id }
    var mountedCount: Int { volumes.filter(\.status.isMounted).count }
    var totalFreeBytes: UInt64 { volumes.reduce(0) { $0 + $1.storage.freeSpaceInBytes } }
}

struct ActivityEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case read, write, mount, eject, usb, error
    }

    let id: UUID
    let timestamp: Date
    let kind: Kind
    let name: String
    let detail: String

    init(kind: Kind, name: String, detail: String, timestamp: Date = Date()) {
        self.id = UUID()
        self.timestamp = timestamp
        self.kind = kind
        self.name = name
        self.detail = detail
    }
}

enum ByteFormatter {
    /// Unités écrites dans la langue choisie dans l'appli (« Go » en français, « GB » ailleurs).
    static func format(_ bytes: UInt64) -> String {
        Int64(min(bytes, UInt64(Int64.max))).formatted(ByteCountFormatStyle(
            style: .file,
            allowedUnits: [.kb, .mb, .gb, .tb],
            spellsOutZero: false,
            locale: Locale(identifier: L.currentCode)
        ))
    }
}

import Foundation

/// Interface abstraite d'un client MTP (permet le matériel USB réel et les tests unitaires en mémoire).
protocol MTPClientProtocol: AnyObject {
    func openSession() throws
    func closeSession()
    func listStorages() throws -> [MTPStorageInfo]
    func listChildren(storageID: UInt32, parentHandle: UInt32) throws -> [MTPObjectInfo]
    func resolvePath(storageID: UInt32, pathComponents: [String]) throws -> MTPObjectInfo?
    func readObject(handle: UInt32, offset: UInt64, length: UInt64?) throws -> Data
    func createFolder(storageID: UInt32, parentHandle: UInt32, name: String) throws -> MTPObjectInfo
    func writeFile(storageID: UInt32, parentHandle: UInt32, name: String, data: Data) throws -> MTPObjectInfo
    func deleteObject(handle: UInt32, storageID: UInt32, parentHandle: UInt32) throws
    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, newName: String) throws
    func invalidateCache(storageID: UInt32?)
}

// MARK: - Codes PTP / MTP 1.1

enum MTPOpCode: UInt16 {
    case getDeviceInfo      = 0x1001
    case openSession        = 0x1002
    case closeSession       = 0x1003
    case getStorageIDs      = 0x1004
    case getStorageInfo     = 0x1005
    case getObjectHandles   = 0x1007
    case getObjectInfo      = 0x1008
    case getObject          = 0x1009
    case deleteObject       = 0x100B
    case sendObjectInfo     = 0x100C
    case sendObject         = 0x100D
    case moveObject         = 0x1019
    case getPartialObject   = 0x101B
    case getObjectPropValue = 0x9803
    case setObjectPropValue = 0x9804
}

enum MTPResponseCode: UInt16 {
    case ok                     = 0x2001
    case sessionNotOpen         = 0x2003
    case invalidTransactionID   = 0x2004
    case operationNotSupported  = 0x2005
    case parameterNotSupported  = 0x2006
    case incompleteTransfer     = 0x2007
    case invalidStorageID       = 0x2008
    case invalidObjectHandle    = 0x2009
    case storeFull              = 0x200C
    case objectWriteProtected   = 0x200D
    case storeReadOnly          = 0x200E
    case accessDenied           = 0x200F
    case sessionAlreadyOpen     = 0x201E
}

enum MTPContainerType: UInt16 {
    case command  = 1
    case data     = 2
    case response = 3
    case event    = 4
}

// MARK: - Helpers binaires PTP/MTP

struct MTPBinaryReader {
    let data: Data
    var offset: Int = 0

    mutating func readUInt8() -> UInt8? {
        guard offset + 1 <= data.count else { return nil }
        let v = data[offset]
        offset += 1
        return v
    }

    mutating func readUInt16() -> UInt16? {
        guard offset + 2 <= data.count else { return nil }
        let v = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        offset += 2
        return v
    }

    mutating func readUInt32() -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let v = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        offset += 4
        return v
    }

    mutating func readUInt64() -> UInt64? {
        guard let lo = readUInt32(), let hi = readUInt32() else { return nil }
        return UInt64(lo) | (UInt64(hi) << 32)
    }

    mutating func readUInt32Array() -> [UInt32] {
        guard let count = readUInt32() else { return [] }
        var arr: [UInt32] = []
        arr.reserveCapacity(Int(min(count, 100_000)))
        for _ in 0..<count {
            guard let v = readUInt32() else { break }
            arr.append(v)
        }
        return arr
    }

    /// Chaîne PTP : 1 octet de longueur (en unités UTF-16 incluant le NUL final) + UTF-16LE.
    mutating func readPTPString() -> String {
        guard let count = readUInt8(), count > 0 else { return "" }
        let byteLen = Int(count) * 2
        guard offset + byteLen <= data.count else {
            offset = data.count
            return ""
        }
        let slice = data[offset..<(offset + byteLen)]
        offset += byteLen
        var units: [UInt16] = []
        units.reserveCapacity(Int(count))
        var i = slice.startIndex
        while i < slice.endIndex {
            let u = UInt16(slice[i]) | (UInt16(slice[slice.index(after: i)]) << 8)
            if u == 0 { break }
            units.append(u)
            i = slice.index(i, offsetBy: 2)
        }
        return String(utf16CodeUnits: units, count: units.count)
    }
}

enum MTPBinaryWriter {
    static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    static func append(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    static func appendPTPString(_ string: String, to data: inout Data) {
        if string.isEmpty {
            data.append(0)
            return
        }
        let units = Array(string.utf16)
        let clamped = Array(units.prefix(254))
        data.append(UInt8(clamped.count + 1))
        for u in clamped { append(u, to: &data) }
        append(UInt16(0), to: &data)
    }

    static func makeContainer(type: MTPContainerType, code: UInt16, transactionID: UInt32, payload: Data = Data()) -> Data {
        var out = Data(capacity: 12 + payload.count)
        let total = UInt32(12 + payload.count)
        append(total, to: &out)
        append(type.rawValue, to: &out)
        append(code, to: &out)
        append(transactionID, to: &out)
        out.append(payload)
        return out
    }

    static func makeCommand(_ op: MTPOpCode, transactionID: UInt32, params: [UInt32] = []) -> Data {
        var payload = Data(capacity: params.count * 4)
        for p in params { append(p, to: &payload) }
        return makeContainer(type: .command, code: op.rawValue, transactionID: transactionID, payload: payload)
    }

    static func makeObjectInfo(storageID: UInt32, formatCode: UInt16, size: UInt32, parentHandle: UInt32, filename: String) -> Data {
        var d = Data(capacity: 64 + filename.count * 2)
        append(storageID, to: &d)      // StorageID
        append(formatCode, to: &d)     // ObjectFormat (0x3001 = Association/Folder, 0x3000 = Undefined file)
        append(UInt16(0), to: &d)      // ProtectionStatus
        append(size, to: &d)           // ObjectCompressedSize
        append(UInt16(0), to: &d)      // ThumbFormat
        append(UInt32(0), to: &d)      // ThumbCompressedSize
        append(UInt32(0), to: &d)      // ThumbPixWidth
        append(UInt32(0), to: &d)      // ThumbPixHeight
        append(UInt32(0), to: &d)      // ImagePixWidth
        append(UInt32(0), to: &d)      // ImagePixHeight
        append(UInt32(0), to: &d)      // ImageBitDepth
        append(parentHandle, to: &d)   // ParentObject
        append(UInt16(formatCode == 0x3001 ? 1 : 0), to: &d) // AssociationType (GenericFolder = 1)
        append(UInt32(0), to: &d)      // AssociationDesc
        append(UInt32(0), to: &d)      // SequenceNumber
        appendPTPString(filename, to: &d)
        appendPTPString("", to: &d)    // CaptureDate
        appendPTPString("", to: &d)    // ModificationDate
        appendPTPString("", to: &d)    // Keywords
        return d
    }

    static func parsePTPDate(_ s: String) -> Date {
        guard s.count >= 15 else { return Date() }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyyMMdd'T'HHmmss"
        let prefix = String(s.prefix(15))
        return df.date(from: prefix) ?? Date()
    }
}

// MARK: - Client MTP 1.1 natif

final class MTPClient: MTPClientProtocol {
    static let rootParentHandle: UInt32 = 0xFFFF_FFFF

    private let transport: MTPTransport
    private let lock = NSRecursiveLock()
    private var nextTxID: UInt32 = 1
    private var sessionOpen = false

    private struct CacheKey: Hashable {
        let storageID: UInt32
        let parentHandle: UInt32
    }
    private struct CacheEntry {
        let items: [MTPObjectInfo]
        let fetchedAt: Date
    }
    private var dirCache: [CacheKey: CacheEntry] = [:]
    private let cacheTTL: TimeInterval = 5.0

    init(transport: MTPTransport) {
        self.transport = transport
    }

    deinit {
        closeSession()
    }

    func openSession() throws {
        lock.lock(); defer { lock.unlock() }
        try transport.open()
        nextTxID = 1
        let (code, _, _) = try transaction(.openSession, params: [1])
        if code == MTPResponseCode.ok.rawValue || code == MTPResponseCode.sessionAlreadyOpen.rawValue {
            sessionOpen = true
        } else {
            throw MTPError.protocolError(code)
        }
    }

    func closeSession() {
        lock.lock(); defer { lock.unlock() }
        if sessionOpen {
            _ = try? transaction(.closeSession, params: [])
            sessionOpen = false
        }
        dirCache.removeAll()
        transport.close()
    }

    func listStorages() throws -> [MTPStorageInfo] {
        lock.lock(); defer { lock.unlock() }
        let (code, data, _) = try transaction(.getStorageIDs, params: [])
        guard code == MTPResponseCode.ok.rawValue else {
            if code == MTPResponseCode.accessDenied.rawValue { throw MTPError.permissionDenied }
            throw MTPError.protocolError(code)
        }
        var reader = MTPBinaryReader(data: data)
        let ids = reader.readUInt32Array()
        var storages: [MTPStorageInfo] = []
        for sid in ids {
            if let info = try? getStorageInfo(storageID: sid) {
                storages.append(info)
            }
        }
        return storages
    }

    private func getStorageInfo(storageID: UInt32) throws -> MTPStorageInfo {
        let (code, data, _) = try transaction(.getStorageInfo, params: [storageID])
        guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
        var r = MTPBinaryReader(data: data)
        let sType = r.readUInt16() ?? 0
        let fsType = r.readUInt16() ?? 0
        let access = r.readUInt16() ?? 0
        let maxCap = r.readUInt64() ?? 0
        let freeBytes = r.readUInt64() ?? 0
        _ = r.readUInt32() // FreeSpaceInImages
        let desc = r.readPTPString()
        let label = r.readPTPString()
        return MTPStorageInfo(
            storageID: storageID,
            storageType: sType,
            filesystemType: fsType,
            accessCapability: access,
            maxCapacity: maxCap,
            freeSpaceInBytes: freeBytes,
            description: desc,
            volumeLabel: label
        )
    }

    func listChildren(storageID: UInt32, parentHandle: UInt32) throws -> [MTPObjectInfo] {
        lock.lock(); defer { lock.unlock() }
        let key = CacheKey(storageID: storageID, parentHandle: parentHandle)
        if let cached = dirCache[key], Date().timeIntervalSince(cached.fetchedAt) < cacheTTL {
            return cached.items
        }
        let (code, data, _) = try transaction(.getObjectHandles, params: [storageID, 0, parentHandle])
        guard code == MTPResponseCode.ok.rawValue else {
            throw MTPError.protocolError(code)
        }
        var r = MTPBinaryReader(data: data)
        let handles = r.readUInt32Array()
        var items: [MTPObjectInfo] = []
        items.reserveCapacity(handles.count)
        for h in handles {
            if let info = try? getObjectInfo(handle: h, fallbackStorage: storageID, fallbackParent: parentHandle) {
                items.append(info)
            }
        }
        dirCache[key] = CacheEntry(items: items, fetchedAt: Date())
        return items
    }

    private func getObjectInfo(handle: UInt32, fallbackStorage: UInt32, fallbackParent: UInt32) throws -> MTPObjectInfo {
        let (code, data, _) = try transaction(.getObjectInfo, params: [handle])
        guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
        var r = MTPBinaryReader(data: data)
        let sid = r.readUInt32() ?? fallbackStorage
        let fmt = r.readUInt16() ?? 0x3000
        _ = r.readUInt16() // ProtectionStatus
        let size32 = r.readUInt32() ?? 0
        _ = r.readUInt16() // ThumbFormat
        _ = r.readUInt32() // ThumbCompressedSize
        _ = r.readUInt32() // ThumbPixWidth
        _ = r.readUInt32() // ThumbPixHeight
        _ = r.readUInt32() // ImagePixWidth
        _ = r.readUInt32() // ImagePixHeight
        _ = r.readUInt32() // ImageBitDepth
        let parent = r.readUInt32() ?? fallbackParent
        _ = r.readUInt16() // AssociationType
        _ = r.readUInt32() // AssociationDesc
        _ = r.readUInt32() // SequenceNumber
        let filename = r.readPTPString()
        let captureDateStr = r.readPTPString()
        let modDateStr = r.readPTPString()

        var realSize = UInt64(size32)
        if size32 == 0xFFFF_FFFF, let size64 = try? getObjectSize64(handle: handle) {
            realSize = size64
        }

        let modDate = MTPBinaryWriter.parsePTPDate(modDateStr.isEmpty ? captureDateStr : modDateStr)
        let createDate = MTPBinaryWriter.parsePTPDate(captureDateStr.isEmpty ? modDateStr : captureDateStr)

        return MTPObjectInfo(
            handle: handle,
            storageID: sid,
            formatCode: fmt,
            parentHandle: parent == 0 ? Self.rootParentHandle : parent,
            filename: filename,
            size: realSize,
            modificationDate: modDate,
            creationDate: createDate
        )
    }

    private func getObjectSize64(handle: UInt32) throws -> UInt64 {
        let (code, data, _) = try transaction(.getObjectPropValue, params: [handle, 0xDC04])
        guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
        var r = MTPBinaryReader(data: data)
        return r.readUInt64() ?? 0
    }

    func resolvePath(storageID: UInt32, pathComponents: [String]) throws -> MTPObjectInfo? {
        lock.lock(); defer { lock.unlock() }
        if pathComponents.isEmpty { return nil }
        var currentParent = Self.rootParentHandle
        var found: MTPObjectInfo?
        for (idx, comp) in pathComponents.enumerated() {
            let children = try listChildren(storageID: storageID, parentHandle: currentParent)
            guard let match = children.first(where: { $0.filename == comp }) else {
                return nil
            }
            found = match
            if idx < pathComponents.count - 1 {
                guard match.isFolder else { return nil }
                currentParent = match.handle
            }
        }
        return found
    }

    func readObject(handle: UInt32, offset: UInt64, length: UInt64?) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if offset == 0 && length == nil {
            let (code, data, _) = try transaction(.getObject, params: [handle])
            guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
            return data
        }
        let maxBytes = UInt32(min(length ?? UInt64(UInt32.max), UInt64(16 * 1024 * 1024)))
        let (code, data, _) = try transaction(.getPartialObject, params: [handle, UInt32(clamping: offset), maxBytes])
        if code == MTPResponseCode.ok.rawValue {
            return data
        }
        // Fallback GetObject complet si GetPartialObject non supporté
        let (fullCode, fullData, _) = try transaction(.getObject, params: [handle])
        guard fullCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(fullCode) }
        let start = Int(min(offset, UInt64(fullData.count)))
        let end = length.map { min(fullData.count, start + Int($0)) } ?? fullData.count
        return Data(fullData[start..<end])
    }

    func createFolder(storageID: UInt32, parentHandle: UInt32, name: String) throws -> MTPObjectInfo {
        lock.lock(); defer { lock.unlock() }
        let parentParam = parentHandle == Self.rootParentHandle ? 0 : parentHandle
        let objInfo = MTPBinaryWriter.makeObjectInfo(
            storageID: storageID,
            formatCode: 0x3001,
            size: 0,
            parentHandle: parentParam,
            filename: name
        )
        let (code, _, respParams) = try transaction(.sendObjectInfo, params: [storageID, parentParam], sendData: objInfo)
        guard code == MTPResponseCode.ok.rawValue, let newHandle = respParams.dropFirst(2).first ?? respParams.last else {
            throw MTPError.protocolError(code)
        }
        invalidateCache(storageID: storageID)
        return MTPObjectInfo(
            handle: newHandle,
            storageID: storageID,
            formatCode: 0x3001,
            parentHandle: parentHandle,
            filename: name,
            size: 0,
            modificationDate: Date(),
            creationDate: Date()
        )
    }

    func writeFile(storageID: UInt32, parentHandle: UInt32, name: String, data: Data) throws -> MTPObjectInfo {
        lock.lock(); defer { lock.unlock() }
        // Supprimer l'existant si déjà présent (comportement PUT WebDAV)
        if let existing = try listChildren(storageID: storageID, parentHandle: parentHandle).first(where: { $0.filename == name }) {
            try? deleteObject(handle: existing.handle, storageID: storageID, parentHandle: parentHandle)
        }
        let parentParam = parentHandle == Self.rootParentHandle ? 0 : parentHandle
        let objInfo = MTPBinaryWriter.makeObjectInfo(
            storageID: storageID,
            formatCode: 0x3000,
            size: UInt32(min(data.count, Int(UInt32.max))),
            parentHandle: parentParam,
            filename: name
        )
        let (infoCode, _, respParams) = try transaction(.sendObjectInfo, params: [storageID, parentParam], sendData: objInfo)
        guard infoCode == MTPResponseCode.ok.rawValue, let newHandle = respParams.dropFirst(2).first ?? respParams.last else {
            throw MTPError.protocolError(infoCode)
        }
        let (sendCode, _, _) = try transaction(.sendObject, params: [], sendData: data)
        guard sendCode == MTPResponseCode.ok.rawValue else {
            throw MTPError.protocolError(sendCode)
        }
        invalidateCache(storageID: storageID)
        return MTPObjectInfo(
            handle: newHandle,
            storageID: storageID,
            formatCode: 0x3000,
            parentHandle: parentHandle,
            filename: name,
            size: UInt64(data.count),
            modificationDate: Date(),
            creationDate: Date()
        )
    }

    func deleteObject(handle: UInt32, storageID: UInt32, parentHandle: UInt32) throws {
        lock.lock(); defer { lock.unlock() }
        let (code, _, _) = try transaction(.deleteObject, params: [handle, 0])
        guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
        invalidateCache(storageID: storageID)
    }

    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, newName: String) throws {
        lock.lock(); defer { lock.unlock() }
        if oldParent != newParent {
            let destParam = newParent == Self.rootParentHandle ? 0 : newParent
            let (moveCode, _, _) = try transaction(.moveObject, params: [handle, storageID, destParam])
            guard moveCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(moveCode) }
        }
        var namePayload = Data()
        MTPBinaryWriter.appendPTPString(newName, to: &namePayload)
        let (renCode, _, _) = try transaction(.setObjectPropValue, params: [handle, 0xDC07], sendData: namePayload)
        guard renCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(renCode) }
        invalidateCache(storageID: storageID)
    }

    func invalidateCache(storageID: UInt32?) {
        lock.lock(); defer { lock.unlock() }
        if let sid = storageID {
            dirCache = dirCache.filter { $0.key.storageID != sid }
        } else {
            dirCache.removeAll()
        }
    }

    // MARK: - Transaction PTP/MTP

    private func transaction(_ op: MTPOpCode, params: [UInt32], sendData: Data? = nil) throws -> (UInt16, Data, [UInt32]) {
        let tx = nextTxID
        nextTxID &+= 1
        if nextTxID == 0 { nextTxID = 1 }

        let cmd = MTPBinaryWriter.makeCommand(op, transactionID: tx, params: params)
        try transport.writeBulk(cmd, timeoutMs: 15_000)

        if let sendData {
            let dataContainer = MTPBinaryWriter.makeContainer(type: .data, code: op.rawValue, transactionID: tx, payload: sendData)
            try transport.writeBulk(dataContainer, timeoutMs: 60_000)
        }

        var responseData = Data()
        while true {
            let first = try transport.readBulk(maxLength: 65_536, timeoutMs: 30_000)
            guard first.count >= 12 else { throw MTPError.invalidResponse }
            var r = MTPBinaryReader(data: first)
            let totalLen = Int(r.readUInt32() ?? 0)
            let typeRaw = r.readUInt16() ?? 0
            let code = r.readUInt16() ?? 0
            _ = r.readUInt32() // txID

            var packet = first
            while packet.count < totalLen && totalLen < 512 * 1024 * 1024 {
                let remaining = totalLen - packet.count
                let chunk = try transport.readBulk(maxLength: min(remaining, 262_144), timeoutMs: 30_000)
                if chunk.isEmpty { break }
                packet.append(chunk)
            }

            if typeRaw == MTPContainerType.data.rawValue {
                responseData = Data(packet.dropFirst(12))
                continue
            }
            if typeRaw == MTPContainerType.response.rawValue {
                var pr = MTPBinaryReader(data: Data(packet.dropFirst(12)))
                var respParams: [UInt32] = []
                while let p = pr.readUInt32() { respParams.append(p) }
                return (code, responseData, respParams)
            }
            throw MTPError.invalidResponse
        }
    }
}

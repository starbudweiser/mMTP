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

    static func makeHeader(type: MTPContainerType, code: UInt16, transactionID: UInt32, payloadLength: Int) -> Data {
        var out = Data(capacity: 12)
        let total = UInt32(clamping: 12 + payloadLength)
        append(total, to: &out)
        append(type.rawValue, to: &out)
        append(code, to: &out)
        append(transactionID, to: &out)
        return out
    }

    static func makeContainer(type: MTPContainerType, code: UInt16, transactionID: UInt32, payload: Data = Data()) -> Data {
        var out = Data(capacity: 12 + payload.count)
        let total = UInt32(clamping: 12 + payload.count)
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

    /// Parseur PTP ISO (`yyyyMMdd'T'HHmmss[Z]`) sans allocation `DateFormatter`.
    static func parsePTPDate(_ s: String) -> Date {
        let bytes = Array(s.utf8)
        guard bytes.count >= 15, bytes[8] == 0x54 else { return Date() } // 'T'
        func digits(_ start: Int, _ len: Int) -> Int32? {
            var v: Int32 = 0
            for i in start..<(start + len) {
                let b = bytes[i]
                guard b >= 0x30 && b <= 0x39 else { return nil }
                v = v * 10 + Int32(b - 0x30)
            }
            return v
        }
        guard let year = digits(0, 4),
              let month = digits(4, 2), (1...12).contains(month),
              let day = digits(6, 2), (1...31).contains(day),
              let hour = digits(9, 2), (0...23).contains(hour),
              let minute = digits(11, 2), (0...59).contains(minute),
              let second = digits(13, 2), (0...60).contains(second) else {
            return Date()
        }
        var t = tm()
        t.tm_year = year - 1900
        t.tm_mon = month - 1
        t.tm_mday = day
        t.tm_hour = hour
        t.tm_min = minute
        t.tm_sec = second
        t.tm_isdst = -1
        let isUTC = bytes.last == 0x5A || bytes.last == 0x7A // 'Z' / 'z'
        let epoch = isUTC ? timegm(&t) : mktime(&t)
        return epoch == -1 ? Date() : Date(timeIntervalSince1970: TimeInterval(epoch))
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
    private let cacheTTL: TimeInterval = 15.0
    private let maxCacheEntries = 256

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
        pruneDirCacheIfNeeded()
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
        let normalizedName = name.precomposedStringWithCanonicalMapping
        let parentParam = parentHandle == Self.rootParentHandle ? 0 : parentHandle
        let objInfo = MTPBinaryWriter.makeObjectInfo(
            storageID: storageID,
            formatCode: 0x3001,
            size: 0,
            parentHandle: parentParam,
            filename: normalizedName
        )
        let (code, _, respParams) = try transaction(.sendObjectInfo, params: [storageID, parentParam], sendData: objInfo)
        guard code == MTPResponseCode.ok.rawValue, let newHandle = respParams.dropFirst(2).first ?? respParams.last else {
            throw MTPError.protocolError(code)
        }
        let created = MTPObjectInfo(
            handle: newHandle,
            storageID: storageID,
            formatCode: 0x3001,
            parentHandle: parentHandle,
            filename: normalizedName,
            size: 0,
            modificationDate: Date(),
            creationDate: Date()
        )
        updateCacheOnAdd(created, storageID: storageID, parentHandle: parentHandle)
        return created
    }

    func writeFile(storageID: UInt32, parentHandle: UInt32, name: String, data: Data) throws -> MTPObjectInfo {
        lock.lock(); defer { lock.unlock() }
        let normalizedName = name.precomposedStringWithCanonicalMapping
        // Supprimer l'existant si déjà présent (comportement PUT WebDAV)
        if let existing = try listChildren(storageID: storageID, parentHandle: parentHandle).first(where: { $0.filename == normalizedName }) {
            try? deleteObject(handle: existing.handle, storageID: storageID, parentHandle: parentHandle)
        }
        let parentParam = parentHandle == Self.rootParentHandle ? 0 : parentHandle
        let objInfo = MTPBinaryWriter.makeObjectInfo(
            storageID: storageID,
            formatCode: 0x3000,
            size: UInt32(min(data.count, Int(UInt32.max))),
            parentHandle: parentParam,
            filename: normalizedName
        )
        let (infoCode, _, respParams) = try transaction(.sendObjectInfo, params: [storageID, parentParam], sendData: objInfo)
        guard infoCode == MTPResponseCode.ok.rawValue, let newHandle = respParams.dropFirst(2).first ?? respParams.last else {
            throw MTPError.protocolError(infoCode)
        }
        let (sendCode, _, _) = try transaction(.sendObject, params: [], sendData: data)
        guard sendCode == MTPResponseCode.ok.rawValue else {
            throw MTPError.protocolError(sendCode)
        }
        let created = MTPObjectInfo(
            handle: newHandle,
            storageID: storageID,
            formatCode: 0x3000,
            parentHandle: parentHandle,
            filename: normalizedName,
            size: UInt64(data.count),
            modificationDate: Date(),
            creationDate: Date()
        )
        updateCacheOnAdd(created, storageID: storageID, parentHandle: parentHandle)
        return created
    }

    func deleteObject(handle: UInt32, storageID: UInt32, parentHandle: UInt32) throws {
        lock.lock(); defer { lock.unlock() }
        let (code, _, _) = try transaction(.deleteObject, params: [handle, 0])
        guard code == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(code) }
        let key = CacheKey(storageID: storageID, parentHandle: parentHandle)
        if let cached = dirCache[key] {
            let filtered = cached.items.filter { $0.handle != handle }
            dirCache[key] = CacheEntry(items: filtered, fetchedAt: Date())
        }
        // Invalider aussi le sous-dossier supprimé s'il était en cache
        dirCache.removeValue(forKey: CacheKey(storageID: storageID, parentHandle: handle))
    }

    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, newName: String) throws {
        lock.lock(); defer { lock.unlock() }
        let normalizedName = newName.precomposedStringWithCanonicalMapping
        if oldParent != newParent {
            let destParam = newParent == Self.rootParentHandle ? 0 : newParent
            let (moveCode, _, _) = try transaction(.moveObject, params: [handle, storageID, destParam])
            guard moveCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(moveCode) }
        }
        var namePayload = Data()
        MTPBinaryWriter.appendPTPString(normalizedName, to: &namePayload)
        let (renCode, _, _) = try transaction(.setObjectPropValue, params: [handle, 0xDC07], sendData: namePayload)
        guard renCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(renCode) }
        dirCache.removeValue(forKey: CacheKey(storageID: storageID, parentHandle: oldParent))
        dirCache.removeValue(forKey: CacheKey(storageID: storageID, parentHandle: newParent))
    }

    private func updateCacheOnAdd(_ item: MTPObjectInfo, storageID: UInt32, parentHandle: UInt32) {
        let key = CacheKey(storageID: storageID, parentHandle: parentHandle)
        if let cached = dirCache[key] {
            var updated = cached.items.filter { $0.handle != item.handle && $0.filename != item.filename }
            updated.append(item)
            dirCache[key] = CacheEntry(items: updated, fetchedAt: Date())
        }
        if item.isFolder {
            dirCache[CacheKey(storageID: storageID, parentHandle: item.handle)] = CacheEntry(items: [], fetchedAt: Date())
            pruneDirCacheIfNeeded()
        }
    }

    private func pruneDirCacheIfNeeded() {
        guard dirCache.count > maxCacheEntries else { return }
        let now = Date()
        dirCache = dirCache.filter { now.timeIntervalSince($0.value.fetchedAt) < cacheTTL }
        if dirCache.count > maxCacheEntries {
            let sorted = dirCache.sorted { $0.value.fetchedAt < $1.value.fetchedAt }
            for (key, _) in sorted.prefix(dirCache.count - maxCacheEntries) {
                dirCache.removeValue(forKey: key)
            }
        }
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
        do {
            try transport.writeBulk(cmd, timeoutMs: 15_000)
            if let sendData {
                let header = MTPBinaryWriter.makeHeader(
                    type: .data,
                    code: op.rawValue,
                    transactionID: tx,
                    payloadLength: sendData.count
                )
                try transport.writeBulkContainer(header: header, payload: sendData, timeoutMs: 30_000)
            }
        } catch {
            transport.clearStall()
            throw error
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
            guard totalLen >= 12, totalLen <= 512 * 1024 * 1024 else { throw MTPError.invalidResponse }

            let expectedPayload = totalLen - 12
            if typeRaw == MTPContainerType.data.rawValue {
                var payload = Data()
                payload.reserveCapacity(min(expectedPayload, 64 * 1024 * 1024))
                if first.count > 12 {
                    payload.append(first[12..<min(first.count, totalLen)])
                }
                while payload.count < expectedPayload {
                    let remaining = expectedPayload - payload.count
                    let chunk = try transport.readBulk(maxLength: min(remaining, 262_144), timeoutMs: 30_000)
                    if chunk.isEmpty { break }
                    payload.append(chunk)
                }
                responseData = payload
                continue
            }
            if typeRaw == MTPContainerType.response.rawValue {
                var packet = first
                while packet.count < totalLen {
                    let remaining = totalLen - packet.count
                    let chunk = try transport.readBulk(maxLength: min(remaining, 65_536), timeoutMs: 30_000)
                    if chunk.isEmpty { break }
                    packet.append(chunk)
                }
                var pr = MTPBinaryReader(data: Data(packet.dropFirst(12)))
                var respParams: [UInt32] = []
                while let p = pr.readUInt32() { respParams.append(p) }
                return (code, responseData, respParams)
            }
            throw MTPError.invalidResponse
        }
    }
}

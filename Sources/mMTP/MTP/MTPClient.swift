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
    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, oldName: String, newName: String, isFolder: Bool) throws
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

    /// Parseur PTP ISO (`yyyyMMdd'T'HHmmss[Z]`) sans allocation `DateFormatter` ni `Array`.
    static func parsePTPDate(_ s: String) -> Date {
        let utf8 = s.utf8
        guard utf8.count >= 15 else { return Date() }
        var idx = utf8.startIndex
        func nextByte() -> UInt8 {
            let b = utf8[idx]
            idx = utf8.index(after: idx)
            return b
        }
        func digits(_ len: Int) -> Int32? {
            var v: Int32 = 0
            for _ in 0..<len {
                let b = nextByte()
                guard b >= 0x30 && b <= 0x39 else { return nil }
                v = v * 10 + Int32(b - 0x30)
            }
            return v
        }
        guard let year = digits(4),
              let month = digits(2), (1...12).contains(month),
              let day = digits(2), (1...31).contains(day),
              nextByte() == 0x54, // 'T'
              let hour = digits(2), (0...23).contains(hour),
              let minute = digits(2), (0...59).contains(minute),
              let second = digits(2), (0...60).contains(second) else {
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
        let lastByte = utf8.last
        let isUTC = lastByte == 0x5A || lastByte == 0x7A // 'Z' / 'z'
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
    private var sessionDesynced = false
    /// Objet créé par SendObjectInfo dont le contenu n'est pas encore confirmé.
    private var pendingUploadHandle: UInt32?

    private struct CacheKey: Hashable {
        let storageID: UInt32
        let parentHandle: UInt32
    }
    private struct CacheEntry {
        let items: [MTPObjectInfo]
        let fetchedAt: Date
    }
    private var dirCache: [CacheKey: CacheEntry] = [:]
    private let cacheTTL: TimeInterval = 30.0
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
        transport.resetAndDrain()
        nextTxID = 1
        do {
            let (code, _, _) = try rawTransaction(.openSession, params: [1], allowSkipAnyStaleTx: true)
            if code == MTPResponseCode.ok.rawValue || code == MTPResponseCode.sessionAlreadyOpen.rawValue {
                sessionOpen = true
                sessionDesynced = false
                return
            }
            throw MTPError.protocolError(code)
        } catch {
            // Si une ancienne session USB était bloquée, envoyer un reset classe MTP, purger et réessayer
            transport.mtpClassReset()
            transport.resetAndDrain()
            _ = try? rawTransaction(.closeSession, params: [], allowSkipAnyStaleTx: true)
            transport.resetAndDrain()
            nextTxID = 1
            let (code, _, _) = try rawTransaction(.openSession, params: [1], allowSkipAnyStaleTx: true)
            if code == MTPResponseCode.ok.rawValue || code == MTPResponseCode.sessionAlreadyOpen.rawValue {
                sessionOpen = true
                sessionDesynced = false
            } else {
                throw MTPError.protocolError(code)
            }
        }
    }

    func closeSession() {
        lock.lock(); defer { lock.unlock() }
        if sessionOpen {
            _ = try? transaction(.closeSession, params: [])
            sessionOpen = false
        }
        sessionDesynced = false
        dirCache.removeAll()
        transport.close()
    }

    private func recoverSessionIfNeeded() throws {
        guard sessionDesynced else { return }
        dirCache.removeAll()

        // Niveau 1 : reset classe MTP (0x66) + purge FIFO + réouverture de session
        if trySoftRecovery() {
            return
        }

        // Niveau 2 : réouverture complète de l'interface USB IOKit (sans perdre le montage Finder)
        try transport.reopen()
        sessionOpen = false
        sessionDesynced = false
        nextTxID = 1
        let (code, _, _) = try rawTransaction(.openSession, params: [1], allowSkipAnyStaleTx: true)
        if code == MTPResponseCode.ok.rawValue || code == MTPResponseCode.sessionAlreadyOpen.rawValue {
            sessionOpen = true
            sessionDesynced = false
        } else {
            sessionDesynced = true
            throw MTPError.protocolError(code)
        }
    }

    private func trySoftRecovery() -> Bool {
        transport.resetAndDrain()
        transport.mtpClassReset()
        usleep(100_000)
        transport.resetAndDrain()
        sessionDesynced = false
        if sessionOpen {
            _ = try? rawTransaction(.closeSession, params: [], allowSkipAnyStaleTx: true)
            transport.resetAndDrain()
        }
        nextTxID = 1
        if let (code, _, _) = try? rawTransaction(.openSession, params: [1], allowSkipAnyStaleTx: true),
           code == MTPResponseCode.ok.rawValue || code == MTPResponseCode.sessionAlreadyOpen.rawValue {
            sessionOpen = true
            sessionDesynced = false
            return true
        }
        sessionDesynced = true
        return false
    }

    func listStorages() throws -> [MTPStorageInfo] {
        lock.lock(); defer { lock.unlock() }
        return try withReadRecovery {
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
        if !sessionDesynced, let cached = dirCache[key], Date().timeIntervalSince(cached.fetchedAt) < cacheTTL {
            return cached.items
        }
        return try withReadRecovery {
            let (code, data, _) = try transaction(.getObjectHandles, params: [storageID, 0, parentHandle])
            guard code == MTPResponseCode.ok.rawValue else {
                throw MTPError.protocolError(code)
            }
            var r = MTPBinaryReader(data: data)
            let handles = r.readUInt32Array()
            var items: [MTPObjectInfo] = []
            items.reserveCapacity(handles.count)
            for h in handles {
                do {
                    let info = try getObjectInfo(handle: h, fallbackStorage: storageID, fallbackParent: parentHandle)
                    items.append(info)
                } catch MTPError.protocolError(let pcode) where pcode == MTPResponseCode.invalidObjectHandle.rawValue {
                    // Objet disparu entre GetObjectHandles et GetObjectInfo : ignorer uniquement ce handle
                    continue
                }
            }
            dirCache[key] = CacheEntry(items: items, fetchedAt: Date())
            pruneDirCacheIfNeeded()
            return items
        }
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
        // GetPartialObject n'adresse que 32 bits : au-delà de 4 Go, échouer plutôt que renvoyer d'autres octets
        guard offset <= UInt64(UInt32.max) else {
            throw MTPError.protocolError(MTPResponseCode.parameterNotSupported.rawValue)
        }
        return try withReadRecovery {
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
    }

    func createFolder(storageID: UInt32, parentHandle: UInt32, name: String) throws -> MTPObjectInfo {
        lock.lock(); defer { lock.unlock() }
        try recoverSessionIfNeeded()
        do {
            return try createFolderOnce(storageID: storageID, parentHandle: parentHandle, name: name)
        } catch {
            guard sessionDesynced else { throw error }
            try recoverSessionIfNeeded()
            let normalizedName = name.precomposedStringWithCanonicalMapping
            if let existing = try? listChildren(storageID: storageID, parentHandle: parentHandle)
                .first(where: { $0.filename == normalizedName && $0.isFolder }) {
                return existing
            }
            return try createFolderOnce(storageID: storageID, parentHandle: parentHandle, name: name)
        }
    }

    private func createFolderOnce(storageID: UInt32, parentHandle: UInt32, name: String) throws -> MTPObjectInfo {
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
        guard code == MTPResponseCode.ok.rawValue,
              respParams.count >= 3 else {
            throw MTPError.protocolError(code)
        }
        let newHandle = respParams[2]
        guard newHandle != 0, newHandle != Self.rootParentHandle, newHandle != parentHandle else {
            throw MTPError.invalidResponse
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
        try recoverSessionIfNeeded()
        do {
            return try writeFileOnce(storageID: storageID, parentHandle: parentHandle, name: name, data: data)
        } catch {
            let desynced = sessionDesynced
            discardPendingUpload(storageID: storageID, parentHandle: parentHandle)
            guard desynced else { throw error }
            try recoverSessionIfNeeded()
            do {
                return try writeFileOnce(storageID: storageID, parentHandle: parentHandle, name: name, data: data)
            } catch {
                discardPendingUpload(storageID: storageID, parentHandle: parentHandle)
                throw error
            }
        }
    }

    /// Nom provisoire sur l'appareil, assez court pour le système de fichiers Android (255 octets).
    static func sideName(_ tag: String, _ name: String) -> String {
        var tail = Substring(name)
        while tail.utf8.count > 200 { tail = tail.dropFirst() }
        return "mmtp-\(tag)-\(UUID().uuidString.prefix(8))-\(tail)"
    }

    /// Un fichier n'est remplacé qu'une fois son nouveau contenu entièrement écrit sur l'appareil.
    private func writeFileOnce(storageID: UInt32, parentHandle: UInt32, name: String, data: Data) throws -> MTPObjectInfo {
        let normalizedName = name.precomposedStringWithCanonicalMapping
        let existing = try listChildren(storageID: storageID, parentHandle: parentHandle)
            .first(where: { $0.filename == normalizedName })
        guard let existing else {
            return try uploadObject(storageID: storageID, parentHandle: parentHandle, name: normalizedName, data: data)
        }
        // Comportement PUT WebDAV : remplacer un fichier, JAMAIS un dossier
        guard !existing.isFolder else {
            throw MTPError.protocolError(MTPResponseCode.accessDenied.rawValue)
        }
        // Fichier vide (le Finder en crée un avant d'envoyer le contenu) : rien à préserver
        if existing.size == 0 {
            try deleteObject(handle: existing.handle, storageID: storageID, parentHandle: parentHandle)
            return try uploadObject(storageID: storageID, parentHandle: parentHandle, name: normalizedName, data: data)
        }

        let staged = try uploadObject(storageID: storageID, parentHandle: parentHandle,
                                      name: Self.sideName("new", normalizedName), data: data)
        func rename(_ object: MTPObjectInfo, _ from: String, to newName: String) throws {
            try renameOrMoveObject(handle: object.handle, storageID: storageID, oldParent: parentHandle,
                                   newParent: parentHandle, oldName: from, newName: newName, isFolder: false)
        }
        let backupName = Self.sideName("old", normalizedName)
        do {
            try rename(existing, normalizedName, to: backupName)
        } catch MTPError.protocolError where !sessionDesynced {
            // L'appareil ne sait pas renommer : la copie provisoire protège le nouveau contenu
            // pendant que le fichier est réécrit sous son vrai nom.
            try deleteObject(handle: existing.handle, storageID: storageID, parentHandle: parentHandle)
            let final = try uploadObject(storageID: storageID, parentHandle: parentHandle, name: normalizedName, data: data)
            try? deleteObject(handle: staged.handle, storageID: storageID, parentHandle: parentHandle)
            return final
        }
        do {
            try rename(staged, staged.filename, to: normalizedName)
        } catch {
            try? rename(existing, backupName, to: normalizedName)
            try? deleteObject(handle: staged.handle, storageID: storageID, parentHandle: parentHandle)
            throw error
        }
        try? deleteObject(handle: existing.handle, storageID: storageID, parentHandle: parentHandle)
        return MTPObjectInfo(handle: staged.handle, storageID: storageID, formatCode: staged.formatCode,
                             parentHandle: parentHandle, filename: normalizedName, size: staged.size,
                             modificationDate: staged.modificationDate, creationDate: staged.creationDate)
    }

    private func discardPendingUpload(storageID: UInt32, parentHandle: UInt32) {
        guard let handle = pendingUploadHandle else { return }
        pendingUploadHandle = nil
        try? deleteObject(handle: handle, storageID: storageID, parentHandle: parentHandle)
    }

    private func uploadObject(storageID: UInt32, parentHandle: UInt32, name normalizedName: String, data: Data) throws -> MTPObjectInfo {
        let parentParam = parentHandle == Self.rootParentHandle ? 0 : parentHandle
        let objInfo = MTPBinaryWriter.makeObjectInfo(
            storageID: storageID,
            formatCode: 0x3000,
            size: UInt32(min(data.count, Int(UInt32.max))),
            parentHandle: parentParam,
            filename: normalizedName
        )
        let (infoCode, _, respParams) = try transaction(.sendObjectInfo, params: [storageID, parentParam], sendData: objInfo)
        guard infoCode == MTPResponseCode.ok.rawValue,
              respParams.count >= 3 else {
            throw MTPError.protocolError(infoCode)
        }
        let newHandle = respParams[2]
        guard newHandle != 0, newHandle != Self.rootParentHandle, newHandle != parentHandle else {
            throw MTPError.invalidResponse
        }
        pendingUploadHandle = newHandle
        let (sendCode, _, _) = try transaction(.sendObject, params: [], sendData: data)
        guard sendCode == MTPResponseCode.ok.rawValue else {
            throw MTPError.protocolError(sendCode)
        }
        pendingUploadHandle = nil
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
        // Garde-fou critique : en PTP/MTP 0xFFFFFFFF supprime TOUT le stockage, 0 est invalide
        guard handle != 0 && handle != Self.rootParentHandle else {
            throw MTPError.invalidResponse
        }
        try recoverSessionIfNeeded()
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

    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, oldName: String, newName: String, isFolder: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        guard handle != 0 && handle != Self.rootParentHandle else {
            throw MTPError.invalidResponse
        }
        try recoverSessionIfNeeded()
        let normalizedOld = oldName.precomposedStringWithCanonicalMapping
        let normalizedNew = newName.precomposedStringWithCanonicalMapping

        if oldParent == newParent && normalizedOld == normalizedNew {
            return
        }

        if oldParent != newParent {
            let destParam = newParent == Self.rootParentHandle ? 0 : newParent
            let (moveCode, _, _) = try transaction(.moveObject, params: [handle, storageID, destParam])
            if moveCode == MTPResponseCode.ok.rawValue {
                // Ne renommer que si le nom a réellement changé (Android échoue souvent sur un renommage identique après MoveObject)
                if normalizedOld != normalizedNew {
                    var namePayload = Data()
                    MTPBinaryWriter.appendPTPString(normalizedNew, to: &namePayload)
                    let (renCode, _, _) = try transaction(.setObjectPropValue, params: [handle, 0xDC07], sendData: namePayload)
                    guard renCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(renCode) }
                }
            } else if moveCode == MTPResponseCode.operationNotSupported.rawValue
                        || moveCode == MTPResponseCode.parameterNotSupported.rawValue {
                // Fallback universel pour les appareils Android dont MtpServer ne supporte pas MoveObject (0x1019)
                try copyAndDeleteFallback(
                    handle: handle,
                    storageID: storageID,
                    oldParent: oldParent,
                    newParent: newParent,
                    newName: normalizedNew,
                    isFolder: isFolder
                )
            } else {
                throw MTPError.protocolError(moveCode)
            }
        } else {
            var namePayload = Data()
            MTPBinaryWriter.appendPTPString(normalizedNew, to: &namePayload)
            let (renCode, _, _) = try transaction(.setObjectPropValue, params: [handle, 0xDC07], sendData: namePayload)
            guard renCode == MTPResponseCode.ok.rawValue else { throw MTPError.protocolError(renCode) }
        }

        dirCache.removeValue(forKey: CacheKey(storageID: storageID, parentHandle: oldParent))
        dirCache.removeValue(forKey: CacheKey(storageID: storageID, parentHandle: newParent))
    }

    /// Fallback copier-puis-supprimer lorsque l'appareil Android retourne 0x2005/0x2006 sur MoveObject (0x1019).
    private func copyAndDeleteFallback(
        handle: UInt32,
        storageID: UInt32,
        oldParent: UInt32,
        newParent: UInt32,
        newName: String,
        isFolder: Bool
    ) throws {
        if isFolder {
            let newFolder = try createFolder(storageID: storageID, parentHandle: newParent, name: newName)
            let children = try listChildren(storageID: storageID, parentHandle: handle)
            for child in children {
                try copyAndDeleteFallback(
                    handle: child.handle,
                    storageID: storageID,
                    oldParent: handle,
                    newParent: newFolder.handle,
                    newName: child.filename,
                    isFolder: child.isFolder
                )
            }
            try deleteObject(handle: handle, storageID: storageID, parentHandle: oldParent)
        } else {
            let data = try readObject(handle: handle, offset: 0, length: nil)
            _ = try writeFile(storageID: storageID, parentHandle: newParent, name: newName, data: data)
            try deleteObject(handle: handle, storageID: storageID, parentHandle: oldParent)
        }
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

    // MARK: - Transaction PTP/MTP (tolérant ZLP, paquets coalescés et contrôle strict txID)

    /// Réessaie une fois les opérations de lecture idempotentes après reconnexion automatique en cas de désynchronisation USB.
    private func withReadRecovery<T>(_ body: () throws -> T) throws -> T {
        try recoverSessionIfNeeded()
        do {
            return try body()
        } catch {
            guard sessionDesynced else { throw error }
            try recoverSessionIfNeeded()
            return try body()
        }
    }

    private func transaction(_ op: MTPOpCode, params: [UInt32], sendData: Data? = nil) throws -> (UInt16, Data, [UInt32]) {
        if op != .openSession && op != .closeSession {
            try recoverSessionIfNeeded()
        }
        return try rawTransaction(op, params: params, sendData: sendData)
    }

    private func rawTransaction(
        _ op: MTPOpCode,
        params: [UInt32],
        sendData: Data? = nil,
        allowSkipAnyStaleTx: Bool = false
    ) throws -> (UInt16, Data, [UInt32]) {
        let tx = nextTxID
        nextTxID &+= 1
        if nextTxID == 0 { nextTxID = 1 }

        let readTimeoutMs: UInt32 = (op == .sendObject) ? 90_000 : 30_000
        let maxPkt = max(512, Int(transport.maxPacketIn))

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
            sessionDesynced = true
            transport.resetAndDrain()
            throw error
        }

        var responseData = Data()
        var pendingIn = Data()
        var emptyReads = 0
        var stalePackets = 0
        let maxStalePackets = allowSkipAnyStaleTx ? 16 : 4

        func readNextContainerChunk() throws -> Data {
            if !pendingIn.isEmpty {
                let buf = pendingIn
                pendingIn = Data()
                return buf
            }
            return try transport.readBulk(maxLength: 65_536, timeoutMs: readTimeoutMs)
        }

        do {
            while true {
                var first = try readNextContainerChunk()
                if first.isEmpty {
                    // ZLP (Zero-Length Packet) émis par Android après un conteneur Data multiple exact de maxPacketIn (512/1024 o)
                    emptyReads += 1
                    if emptyReads > 4 { throw MTPError.invalidResponse }
                    continue
                }
                emptyReads = 0

                while first.count < 12 {
                    let more = try transport.readBulk(maxLength: 65_536, timeoutMs: readTimeoutMs)
                    if more.isEmpty { throw MTPError.invalidResponse }
                    first.append(more)
                }
                var r = MTPBinaryReader(data: first)
                let totalLen = Int(r.readUInt32() ?? 0)
                let typeRaw = r.readUInt16() ?? 0
                let code = r.readUInt16() ?? 0
                let respTx = r.readUInt32() ?? 0
                guard totalLen >= 12, totalLen <= Int(UInt32.max) else { throw MTPError.invalidResponse }

                let expectedPayload = totalLen - 12

                // Lire l'intégralité du conteneur courant en zéro-copie directe (avec surplus éventuel conservé dans pendingIn)
                let payload: Data
                if expectedPayload == 0 {
                    payload = Data()
                    if first.count > totalLen {
                        pendingIn = Data(first[totalLen..<first.count])
                    }
                } else {
                    let initialCopy = first.count > 12 ? min(first.count - 12, expectedPayload) : 0
                    if first.count > totalLen {
                        pendingIn = Data(first[totalLen..<first.count])
                    }
                    if initialCopy == expectedPayload {
                        payload = Data(first[12..<(12 + expectedPayload)])
                    } else {
                        // Pré-allouer un tampon aligné (avec marge maxPkt pour éviter tout dépassement sur la dernière lecture alignée)
                        let allocSize = expectedPayload + maxPkt
                        let rawBuf = UnsafeMutableRawPointer.allocate(byteCount: allocSize, alignment: 64)
                        var received = 0
                        do {
                            if initialCopy > 0 {
                                first.withUnsafeBytes { src in
                                    if let base = src.baseAddress {
                                        rawBuf.copyMemory(from: base.advanced(by: 12), byteCount: initialCopy)
                                    }
                                }
                                received = initialCopy
                            }
                            while received < expectedPayload {
                                let remaining = expectedPayload - received
                                // Toujours aligner maxLength sur un multiple de maxPacketIn (512/1024 o) pour éviter kIOReturnOverrun sous IOKit XHCI
                                let rawWant = min(remaining, 524_288)
                                let alignedWant = ((rawWant + maxPkt - 1) / maxPkt) * maxPkt
                                let n = try transport.readBulkInto(
                                    rawBuf.advanced(by: received),
                                    maxLength: alignedWant,
                                    timeoutMs: readTimeoutMs
                                )
                                if n == 0 {
                                    throw MTPError.protocolError(MTPResponseCode.incompleteTransfer.rawValue)
                                }
                                if n > remaining {
                                    let extra = n - remaining
                                    pendingIn = Data(bytes: rawBuf.advanced(by: expectedPayload), count: extra)
                                    received = expectedPayload
                                } else {
                                    received += n
                                }
                            }
                            payload = Data(bytesNoCopy: rawBuf, count: expectedPayload, deallocator: .custom { ptr, _ in ptr.deallocate() })
                        } catch {
                            rawBuf.deallocate()
                            throw error
                        }
                    }
                }

                // Ignorer les événements asynchrones éventuels
                if typeRaw == MTPContainerType.event.rawValue {
                    continue
                }

                // Vérification stricte de l'ID de transaction (évite tout décalage de phase silencieux)
                if respTx != tx {
                    if (allowSkipAnyStaleTx || respTx < tx) && stalePackets < maxStalePackets {
                        stalePackets += 1
                        continue
                    }
                    throw MTPError.invalidResponse
                }

                if typeRaw == MTPContainerType.data.rawValue {
                    responseData = payload
                    continue
                }
                if typeRaw == MTPContainerType.response.rawValue {
                    var pr = MTPBinaryReader(data: payload)
                    var respParams: [UInt32] = []
                    while let p = pr.readUInt32() { respParams.append(p) }
                    return (code, responseData, respParams)
                }
                throw MTPError.invalidResponse
            }
        } catch {
            sessionDesynced = true
            dirCache.removeAll()
            transport.resetAndDrain()
            throw error
        }
    }
}

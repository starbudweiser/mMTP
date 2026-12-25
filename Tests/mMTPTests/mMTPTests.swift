import XCTest
@testable import mMTP

final class MockMTPClient: MTPClientProtocol {
    var storages: [MTPStorageInfo] = [
        MTPStorageInfo(
            storageID: 0x0001_0001,
            storageType: 3,
            filesystemType: 2,
            accessCapability: 0,
            maxCapacity: 256_000_000_000,
            freeSpaceInBytes: 144_000_000_000,
            description: "Stockage interne",
            volumeLabel: "Huion X50"
        )
    ]
    var objects: [UInt32: MTPObjectInfo] = [:]
    var payloads: [UInt32: Data] = [:]
    private var nextHandle: UInt32 = 100

    init() {
        let folder = MTPObjectInfo(
            handle: 10,
            storageID: 0x0001_0001,
            formatCode: 0x3001,
            parentHandle: MTPClient.rootParentHandle,
            filename: "DCIM",
            size: 0,
            modificationDate: Date(),
            creationDate: Date()
        )
        let file = MTPObjectInfo(
            handle: 11,
            storageID: 0x0001_0001,
            formatCode: 0x3000,
            parentHandle: 10,
            filename: "Croquis.CLIP",
            size: 12,
            modificationDate: Date(),
            creationDate: Date()
        )
        objects[10] = folder
        objects[11] = file
        payloads[11] = Data("HELLO_HUION!".utf8)
    }

    func openSession() throws {}
    func closeSession() {}
    func listStorages() throws -> [MTPStorageInfo] { storages }

    func listChildren(storageID: UInt32, parentHandle: UInt32) throws -> [MTPObjectInfo] {
        objects.values.filter { $0.storageID == storageID && $0.parentHandle == parentHandle }
    }

    func resolvePath(storageID: UInt32, pathComponents: [String]) throws -> MTPObjectInfo? {
        var parent = MTPClient.rootParentHandle
        var current: MTPObjectInfo?
        for comp in pathComponents {
            guard let found = try listChildren(storageID: storageID, parentHandle: parent).first(where: { $0.filename == comp }) else {
                return nil
            }
            current = found
            parent = found.handle
        }
        return current
    }

    func readObject(handle: UInt32, offset: UInt64, length: UInt64?) throws -> Data {
        guard let d = payloads[handle] else { throw MTPError.notFound }
        let start = Int(min(offset, UInt64(d.count)))
        let end = length.map { min(d.count, start + Int($0)) } ?? d.count
        return Data(d[start..<end])
    }

    func createFolder(storageID: UInt32, parentHandle: UInt32, name: String) throws -> MTPObjectInfo {
        let h = nextHandle; nextHandle += 1
        let obj = MTPObjectInfo(handle: h, storageID: storageID, formatCode: 0x3001, parentHandle: parentHandle, filename: name, size: 0, modificationDate: Date(), creationDate: Date())
        objects[h] = obj
        return obj
    }

    func writeFile(storageID: UInt32, parentHandle: UInt32, name: String, data: Data) throws -> MTPObjectInfo {
        let h = nextHandle; nextHandle += 1
        let obj = MTPObjectInfo(handle: h, storageID: storageID, formatCode: 0x3000, parentHandle: parentHandle, filename: name, size: UInt64(data.count), modificationDate: Date(), creationDate: Date())
        objects[h] = obj
        payloads[h] = data
        return obj
    }

    func deleteObject(handle: UInt32, storageID: UInt32, parentHandle: UInt32) throws {
        objects.removeValue(forKey: handle)
        payloads.removeValue(forKey: handle)
    }

    func renameOrMoveObject(handle: UInt32, storageID: UInt32, oldParent: UInt32, newParent: UInt32, oldName: String, newName: String, isFolder: Bool) throws {
        guard let old = objects[handle] else { throw MTPError.notFound }
        objects[handle] = MTPObjectInfo(
            handle: handle,
            storageID: storageID,
            formatCode: old.formatCode,
            parentHandle: newParent,
            filename: newName,
            size: old.size,
            modificationDate: Date(),
            creationDate: old.creationDate
        )
    }

    func invalidateCache(storageID: UInt32?) {}
}

final class mMTPTests: XCTestCase {
    func testL10nParityAcrossFourLanguages() {
        guard let frKeys = L.tables["fr"].map({ Set($0.keys) }) else {
            return XCTFail("Missing fr table")
        }
        for lang in ["en", "es", "it"] {
            guard let table = L.tables[lang] else {
                XCTFail("Missing \(lang) table")
                continue
            }
            let keys = Set(table.keys)
            XCTAssertEqual(frKeys.subtracting(keys), [], "Missing keys in \(lang)")
            XCTAssertEqual(keys.subtracting(frKeys), [], "Extra keys in \(lang)")
        }
        // Vérification obligatoire des clés about.* et upd.*
        for req in ["about.menu", "about.version", "about.tagline", "about.authors", "about.license", "about.disclaimer", "about.support", "upd.auto", "upd.check"] {
            XCTAssertTrue(frKeys.contains(req), "Missing required key \(req)")
        }
    }

    func testMTPBinaryStringAndContainerRoundTrip() {
        var data = Data()
        MTPBinaryWriter.appendPTPString("Huion X50", to: &data)
        var reader = MTPBinaryReader(data: data)
        XCTAssertEqual(reader.readPTPString(), "Huion X50")

        let cmd = MTPBinaryWriter.makeCommand(.openSession, transactionID: 7, params: [1])
        XCTAssertEqual(cmd.count, 16)
        var cr = MTPBinaryReader(data: cmd)
        XCTAssertEqual(cr.readUInt32(), 16)
        XCTAssertEqual(cr.readUInt16(), MTPContainerType.command.rawValue)
        XCTAssertEqual(cr.readUInt16(), MTPOpCode.openSession.rawValue)
        XCTAssertEqual(cr.readUInt32(), 7)
        XCTAssertEqual(cr.readUInt32(), 1)
    }

    func testWebDAVOperationsAndMacMetadataIsolation() {
        let server = WebDAVServer()
        let mock = MockMTPClient()
        server.registerShare(WebDAVMountedShare(
            slug: "huion",
            storageID: 0x0001_0001,
            displayName: "Huion X50",
            client: mock,
            showHiddenFiles: { false },
            storageInfo: { mock.storages[0] }
        ))

        let authToken = Data("\(server.authUser):\(server.authPass)".utf8).base64EncodedString()
        let auth: [String: String] = ["authorization": "Basic \(authToken)"]

        // Sans auth -> 401
        let unauth = server.processRequest(method: "OPTIONS", rawTarget: "/huion/", headers: [:], body: Data())
        XCTAssertEqual(unauth.status, 401)

        // OPTIONS
        let opt = server.processRequest(method: "OPTIONS", rawTarget: "/huion/", headers: auth, body: Data())
        XCTAssertEqual(opt.status, 200)
        XCTAssertEqual(opt.headers["DAV"], "1, 2")

        // PROPFIND racine
        var pfHeaders = auth; pfHeaders["depth"] = "1"
        let pf = server.processRequest(method: "PROPFIND", rawTarget: "/huion/", headers: pfHeaders, body: Data())
        XCTAssertEqual(pf.status, 207)
        let pfBody = String(decoding: pf.body, as: UTF8.self)
        XCTAssertTrue(pfBody.contains("DCIM"))
        XCTAssertTrue(pfBody.contains("<D:collection/>"))

        // PROPFIND quota -> 404 propstat (contournement timeout 90s macOS webdavfs)
        let qpf = server.processRequest(method: "PROPFIND", rawTarget: "/huion/", headers: pfHeaders, body: Data("<D:quota-available-bytes/>".utf8))
        XCTAssertEqual(qpf.status, 207)
        XCTAssertTrue(String(decoding: qpf.body, as: UTF8.self).contains("404 Not Found"))

        // GET avec Range
        var rangeHeaders = auth; rangeHeaders["range"] = "bytes=0-4"
        let getRange = server.processRequest(method: "GET", rawTarget: "/huion/DCIM/Croquis.CLIP", headers: rangeHeaders, body: Data())
        XCTAssertEqual(getRange.status, 206)
        XCTAssertEqual(String(decoding: getRange.body, as: UTF8.self), "HELLO")

        // PUT + GET
        let put = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM/Test.PNG", headers: auth, body: Data("PNGDATA".utf8))
        XCTAssertEqual(put.status, 201)
        let getNew = server.processRequest(method: "GET", rawTarget: "/huion/DCIM/Test.PNG", headers: auth, body: Data())
        XCTAssertEqual(getNew.status, 200)
        XCTAssertEqual(String(decoding: getNew.body, as: UTF8.self), "PNGDATA")

        // Fichiers AppleDouble (._*) et .DS_Store gérés en RAM avec XML LOCK complet (évite EPERM/-8062 Finder)
        let putDot = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM/._Test.PNG", headers: auth, body: Data([0x00, 0x05]))
        XCTAssertEqual(putDot.status, 201)
        XCTAssertFalse(mock.objects.values.contains(where: { $0.filename == "._Test.PNG" }))

        let putDS = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM/.DS_Store", headers: auth, body: Data())
        XCTAssertEqual(putDS.status, 201)
        let lockDS = server.processRequest(method: "LOCK", rawTarget: "/huion/DCIM/.DS_Store", headers: auth, body: Data())
        XCTAssertEqual(lockDS.status, 200)
        XCTAssertNotNil(lockDS.headers["Lock-Token"])
        XCTAssertTrue(String(decoding: lockDS.body, as: UTF8.self).contains("<D:lockdiscovery>"))

        // Sous-arborescence .TemporaryItems gérée en RAM
        let tmpPut = server.processRequest(method: "PUT", rawTarget: "/huion/.TemporaryItems/folders.501/item", headers: auth, body: Data("tmp".utf8))
        XCTAssertEqual(tmpPut.status, 201)

        // MKCOL sur dossier existant -> 405 Method Not Allowed
        let dupMkcol = server.processRequest(method: "MKCOL", rawTarget: "/huion/DCIM", headers: auth, body: Data())
        XCTAssertEqual(dupMkcol.status, 405)

        // ChunkedDecoder incrémental O(N)
        var dec = WebDAVServer.ChunkedDecoder()
        XCTAssertNil(dec.append(Data("5\r\nHe".utf8)))
        XCTAssertNil(dec.append(Data("llo\r\n6\r\n World\r\n".utf8)))
        let decoded = dec.append(Data("0\r\n\r\nNEXT".utf8))
        XCTAssertEqual(decoded, Data("Hello World".utf8))
        XCTAssertEqual(dec.leftover, Data("NEXT".utf8))

        // LOCK / UNLOCK
        let lock = server.processRequest(method: "LOCK", rawTarget: "/huion/DCIM/Test.PNG", headers: auth, body: Data())
        XCTAssertEqual(lock.status, 200)
        XCTAssertNotNil(lock.headers["Lock-Token"])

        // Sécurité : traversal de chemin rejeté (400)
        let traversal = server.processRequest(method: "GET", rawTarget: "/huion/DCIM/../../etc/passwd", headers: auth, body: Data())
        XCTAssertEqual(traversal.status, 400)

        // MOVE d'un fichier temporaire vers .DS_Store : absorbé en RAM, aucun .DS_Store sur MTP
        let putTmp = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM/tmp1234", headers: auth, body: Data("DS".utf8))
        XCTAssertEqual(putTmp.status, 201)
        var moveHeaders = auth
        moveHeaders["destination"] = "http://127.0.0.1:12345/huion/DCIM/.DS_Store"
        let mvDS = server.processRequest(method: "MOVE", rawTarget: "/huion/DCIM/tmp1234", headers: moveHeaders, body: Data())
        XCTAssertEqual(mvDS.status, 201)
        XCTAssertFalse(mock.objects.values.contains(where: { $0.filename == ".DS_Store" }))
        XCTAssertFalse(mock.objects.values.contains(where: { $0.filename == "tmp1234" }))
    }

    func testParsePTPDateAndZeroAllocFormatters() {
        let d = MTPBinaryWriter.parsePTPDate("20261214T102030Z")
        let comps = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: d)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 14)
        XCTAssertEqual(comps.hour, 10)
        XCTAssertEqual(comps.minute, 20)
        XCTAssertEqual(comps.second, 30)

        let hdr = MTPBinaryWriter.makeHeader(type: .data, code: MTPOpCode.sendObject.rawValue, transactionID: 9, payloadLength: 100)
        XCTAssertEqual(hdr.count, 12)
        var r = MTPBinaryReader(data: hdr)
        XCTAssertEqual(r.readUInt32(), 112)
        XCTAssertEqual(r.readUInt16(), MTPContainerType.data.rawValue)
        XCTAssertEqual(r.readUInt16(), MTPOpCode.sendObject.rawValue)
        XCTAssertEqual(r.readUInt32(), 9)
    }

    func testMTPClientHandlesZLPAndCoalescedResponseAndStaleTxID() throws {
        final class ScriptedTransport: MTPTransport {
            var reads: [Data] = []
            var drained = 0
            func open() throws {}
            func close() {}
            func writeBulk(_ data: Data, timeoutMs: UInt32) throws {}
            func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                guard !reads.isEmpty else { throw MTPError.timeout }
                return reads.removeFirst()
            }
            func clearStall() {}
            func resetAndDrain() { drained += 1 }
        }

        let tr = ScriptedTransport()
        let client = MTPClient(transport: tr)

        // 1) OpenSession (tx = 1)
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 1))
        try client.openSession()

        // 2) GetObject (tx = 2) dont la taille totale vaut exactement 512 octets (12 + 500), suivi d'un ZLP (0 octet) puis Response
        let payload500 = Data(repeating: 0xAB, count: 500)
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObject.rawValue, transactionID: 2, payload: payload500))
        tr.reads.append(Data()) // ZLP !
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 2))
        let read1 = try client.readObject(handle: 42, offset: 0, length: nil)
        XCTAssertEqual(read1, payload500)

        // 3) GetObject (tx = 3) avec Data (512 octets) + Response (12 octets) coalescés dans un seul paquet USB (524 octets)
        let payloadCoalesced = Data(repeating: 0xCD, count: 500)
        var combined = MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObject.rawValue, transactionID: 3, payload: payloadCoalesced)
        combined.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 3))
        tr.reads.append(combined)
        let read2 = try client.readObject(handle: 43, offset: 0, length: nil)
        XCTAssertEqual(read2, payloadCoalesced)

        // 4) Paquet résiduel d'une transaction antérieure (tx = 2) suivi de la vraie réponse (tx = 4)
        let payloadOk = Data("SYNC_OK".utf8)
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 2)) // stale
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObject.rawValue, transactionID: 4, payload: payloadOk))
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 4))
        let read3 = try client.readObject(handle: 44, offset: 0, length: nil)
        XCTAssertEqual(read3, payloadOk)

        // 5) Garde-fous critiques : deleteObject refuse 0 et 0xFFFFFFFF (suppression totale MTP)
        XCTAssertThrowsError(try client.deleteObject(handle: 0, storageID: 1, parentHandle: MTPClient.rootParentHandle))
        XCTAssertThrowsError(try client.deleteObject(handle: MTPClient.rootParentHandle, storageID: 1, parentHandle: MTPClient.rootParentHandle))
    }

    func testMTPClientRecoversFromHighTxDesyncAndReopen() throws {
        final class RecoveringTransport: MTPTransport {
            var reads: [Data] = []
            var classResets = 0
            var reopens = 0
            var requestedReadLengths: [Int] = []
            func open() throws {}
            func close() {}
            func reopen() throws { reopens += 1 }
            func writeBulk(_ data: Data, timeoutMs: UInt32) throws {}
            func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                requestedReadLengths.append(maxLength)
                guard !reads.isEmpty else { throw MTPError.timeout }
                return reads.removeFirst()
            }
            func clearStall() {}
            func mtpClassReset() { classResets += 1 }
            func resetAndDrain() {}
        }

        let tr = RecoveringTransport()
        let client = MTPClient(transport: tr)

        // 1) OpenSession initial (tx = 1)
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 1))
        try client.openSession()

        // 2) Lecture échoue sur paquet corrompu -> déclenche récupération niveau 1 avec paquet résiduel respTx=999 > tx=1
        tr.reads.append(Data([0x01, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01, 0x20, 0x02, 0x00, 0x00, 0x00])) // totalLen = 1 (invalide)
        // Récupération niveau 1 : closeSession (tx = 3) timeout/skip, puis openSession (tx = 1) reçoit un vieux paquet tx = 999 puis OK tx = 1
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 3)) // closeSession
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 999)) // stale > tx !
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 1)) // openSession OK
        // Retry automatique de readObject (tx = 2)
        let recoveredData = Data("RECOVERED_OK".utf8)
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObject.rawValue, transactionID: 2, payload: recoveredData))
        tr.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 2))

        let out = try client.readObject(handle: 77, offset: 0, length: nil)
        XCTAssertEqual(out, recoveredData)
        XCTAssertGreaterThanOrEqual(tr.classResets, 1)
        // Vérifier que toutes les lectures USB sont alignées sur un multiple de maxPacketIn (512)
        XCTAssertTrue(tr.requestedReadLengths.allSatisfy { $0 % 512 == 0 })
    }

    func testMTPClientMoveSkipsRedundantRenameAndFallsBackOnUnsupported() throws {
        final class MoveTransport: MTPTransport {
            var sentOps: [UInt16] = []
            var reads: [Data] = []
            func open() throws {}
            func close() {}
            func writeBulk(_ data: Data, timeoutMs: UInt32) throws {
                if data.count >= 8 {
                    var r = MTPBinaryReader(data: data)
                    _ = r.readUInt32()
                    let t = r.readUInt16() ?? 0
                    let code = r.readUInt16() ?? 0
                    if t == MTPContainerType.command.rawValue {
                        sentOps.append(code)
                    }
                }
            }
            func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                guard !reads.isEmpty else { throw MTPError.timeout }
                return reads.removeFirst()
            }
            func clearStall() {}
        }

        // Cas 1 : MoveObject supporté avec nom identique -> NE DOIT PAS appeler SetObjectPropValue (0x9804)
        let tr1 = MoveTransport()
        let c1 = MTPClient(transport: tr1)
        tr1.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 1)) // openSession
        try c1.openSession()
        tr1.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 2)) // moveObject OK
        try c1.renameOrMoveObject(handle: 50, storageID: 1, oldParent: 10, newParent: 20, oldName: "CD1.iso", newName: "CD1.iso", isFolder: false)
        XCTAssertEqual(tr1.sentOps, [MTPOpCode.openSession.rawValue, MTPOpCode.moveObject.rawValue])

        // Cas 2 : MoveObject renvoie 0x2005 OperationNotSupported -> fallback GetObject + SendObjectInfo + SendObject + DeleteObject
        let tr2 = MoveTransport()
        let c2 = MTPClient(transport: tr2)
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 1)) // openSession
        try c2.openSession()
        // tx 2: moveObject -> 0x2005
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.operationNotSupported.rawValue, transactionID: 2))
        // tx 3: getObject -> "ISO"
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObject.rawValue, transactionID: 3, payload: Data("ISO".utf8)))
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 3))
        // tx 4: getObjectHandles (listChildren dans writeFile) -> vide
        var emptyArr = Data()
        MTPBinaryWriter.append(UInt32(0), to: &emptyArr)
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .data, code: MTPOpCode.getObjectHandles.rawValue, transactionID: 4, payload: emptyArr))
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 4))
        // tx 5: sendObjectInfo -> handle 99
        var respParams = Data()
        MTPBinaryWriter.append(UInt32(1), to: &respParams)
        MTPBinaryWriter.append(UInt32(20), to: &respParams)
        MTPBinaryWriter.append(UInt32(99), to: &respParams)
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 5, payload: respParams))
        // tx 6: sendObject -> OK
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 6))
        // tx 7: deleteObject -> OK
        tr2.reads.append(MTPBinaryWriter.makeContainer(type: .response, code: MTPResponseCode.ok.rawValue, transactionID: 7))

        try c2.renameOrMoveObject(handle: 50, storageID: 1, oldParent: 10, newParent: 20, oldName: "CD1.iso", newName: "CD1.iso", isFolder: false)
        XCTAssertTrue(tr2.sentOps.contains(MTPOpCode.moveObject.rawValue))
        XCTAssertTrue(tr2.sentOps.contains(MTPOpCode.getObject.rawValue))
        XCTAssertTrue(tr2.sentOps.contains(MTPOpCode.sendObject.rawValue))
        XCTAssertTrue(tr2.sentOps.contains(MTPOpCode.deleteObject.rawValue))
    }

    func testWebDAVRefusesPutOverExistingFolder() {
        let server = WebDAVServer()
        let mock = MockMTPClient()
        server.registerShare(WebDAVMountedShare(
            slug: "huion",
            storageID: 0x0001_0001,
            displayName: "Huion X50",
            client: mock,
            showHiddenFiles: { false },
            storageInfo: { mock.storages[0] }
        ))
        let authToken = Data("\(server.authUser):\(server.authPass)".utf8).base64EncodedString()
        let auth: [String: String] = ["authorization": "Basic \(authToken)"]

        let resp = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM", headers: auth, body: Data("oops".utf8))
        XCTAssertEqual(resp.status, 405)
        XCTAssertNotNil(mock.objects[10]) // DCIM intact !

        // Sécurité DNS rebinding / SSRF Host
        XCTAssertTrue(WebDAVServer.isAllowedLoopbackHost("127.0.0.1:52234"))
        XCTAssertTrue(WebDAVServer.isAllowedLoopbackHost("localhost:52234"))
        XCTAssertFalse(WebDAVServer.isAllowedLoopbackHost("evil.example.com:52234"))

        var evilMove = auth
        evilMove["destination"] = "http://evil.example.com/huion/DCIM/Photo.JPG"
        let badMove = server.processRequest(method: "MOVE", rawTarget: "/huion/DCIM/Photo.JPG", headers: evilMove, body: Data())
        XCTAssertEqual(badMove.status, 502)
    }

    func testVersionCompare() {
        XCTAssertTrue(VersionCompare.isNewer("1.1.0", than: "1.0.0"))
        XCTAssertTrue(VersionCompare.isNewer("v2.0", than: "1.9.9"))
        XCTAssertFalse(VersionCompare.isNewer("1.0.0", than: "1.0.0"))
        XCTAssertFalse(VersionCompare.isNewer("0.9.5", than: "1.0.0"))
    }

    func testAsciiSlugRemovesDiacritics() {
        XCTAssertEqual(
            MTPDeviceDescriptor.asciiSlug("Espace de stockage interne partagé", fallback: "vol"),
            "espace-de-stockage-interne-partage"
        )
        XCTAssertEqual(
            MTPDeviceDescriptor.asciiSlug("Huion Note E", fallback: "dev"),
            "huion-note-e"
        )
    }

    func testReadBeyondFourGigabytesFailsInsteadOfReturningOtherBytes() throws {
        final class CountingTransport: MTPTransport {
            var writes = 0
            func open() throws {}
            func close() {}
            func writeBulk(_ data: Data, timeoutMs: UInt32) throws { writes += 1 }
            func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data { throw MTPError.timeout }
            func clearStall() {}
        }
        let tr = CountingTransport()
        let client = MTPClient(transport: tr)
        XCTAssertThrowsError(try client.readObject(handle: 5, offset: 5_000_000_000, length: 1024))
        XCTAssertEqual(tr.writes, 0)
    }

    func testBridgeReportsTransferInProgress() {
        let server = WebDAVServer()
        let mock = MockMTPClient()
        server.registerShare(WebDAVMountedShare(
            slug: "huion", storageID: 0x0001_0001, displayName: "Huion X50", client: mock,
            showHiddenFiles: { false }, storageInfo: { mock.storages[0] }
        ))
        let token = Data("\(server.authUser):\(server.authPass)".utf8).base64EncodedString()
        var headers = ["authorization": "Basic \(token)", "depth": "1"]
        _ = server.processRequest(method: "PROPFIND", rawTarget: "/huion/", headers: headers, body: Data())
        XCTAssertFalse(server.isTransferring)
        headers["depth"] = nil
        _ = server.processRequest(method: "PUT", rawTarget: "/huion/DCIM/a.png", headers: headers, body: Data("x".utf8))
        XCTAssertTrue(server.isTransferring)
    }

    func testDevicePrefsFollowDeviceNotPortAndSizesFollowLanguage() {
        func device(_ location: UInt32) -> MTPDeviceDescriptor {
            MTPDeviceDescriptor(id: "usb-\(location)", locationID: location, vendorID: 1, productID: 2,
                                productName: "Tab", manufacturer: "X", serialNumber: "SN1", speedLabel: "USB")
        }
        XCTAssertEqual(device(1).prefsKey, device(2).prefsKey)
        let previous = L.overrideLanguage
        defer { L.overrideLanguage = previous }
        L.overrideLanguage = .fr
        XCTAssertTrue(ByteFormatter.format(2_000_000_000).contains("Go"))
        L.overrideLanguage = .en
        XCTAssertTrue(ByteFormatter.format(2_000_000_000).contains("GB"))
    }

    func testReplacingAFileNeverLosesTheOldContentOnFailure() throws {
        // Envoi qui échoue : l'ancien reste, aucun reste provisoire
        let failing = try FakeDevice.client()
        failing.device.failSendObject = true
        XCTAssertThrowsError(try failing.client.writeFile(storageID: 1, parentHandle: MTPClient.rootParentHandle, name: "a.txt", data: Data("NEW".utf8)))
        XCTAssertEqual(failing.device.contents, ["a.txt": "OLD"])

        // Cas normal
        let ok = try FakeDevice.client()
        _ = try ok.client.writeFile(storageID: 1, parentHandle: MTPClient.rootParentHandle, name: "a.txt", data: Data("NEW".utf8))
        XCTAssertEqual(ok.device.contents, ["a.txt": "NEW"])

        // Renommage final refusé : l'ancien est remis en place
        let half = try FakeDevice.client()
        half.device.refuseRenameTo = { $0 == "a.txt" && $1.hasPrefix("mmtp-new-") }
        XCTAssertThrowsError(try half.client.writeFile(storageID: 1, parentHandle: MTPClient.rootParentHandle, name: "a.txt", data: Data("NEW".utf8)))
        XCTAssertEqual(half.device.contents, ["a.txt": "OLD"])

        // Appareil sans renommage : remplacement quand même, sans reste
        let noRename = try FakeDevice.client()
        noRename.device.refuseRenameTo = { _, _ in true }
        _ = try noRename.client.writeFile(storageID: 1, parentHandle: MTPClient.rootParentHandle, name: "a.txt", data: Data("NEW".utf8))
        XCTAssertEqual(noRename.device.contents, ["a.txt": "NEW"])

        // Sans renommage, réécriture qui échoue : le nouveau contenu reste dans la copie provisoire
        let worst = try FakeDevice.client()
        worst.device.refuseRenameTo = { _, _ in true }
        worst.device.failSendObjectNamed = "a.txt"
        XCTAssertThrowsError(try worst.client.writeFile(storageID: 1, parentHandle: MTPClient.rootParentHandle, name: "a.txt", data: Data("NEW".utf8)))
        XCTAssertEqual(Array(worst.device.contents.values), ["NEW"])
    }

    func testMovingOverAFileKeepsTheOldOneUntilTheMoveSucceeds() throws {
        func move(_ setup: (FakeDevice) -> Void) throws -> (Int, [String: String]) {
            let fake = try FakeDevice.client()
            fake.device.add("b.txt", "SOURCE")
            setup(fake.device)
            let server = WebDAVServer()
            server.registerShare(WebDAVMountedShare(
                slug: "d", storageID: 1, displayName: "D", client: fake.client, showHiddenFiles: { false },
                storageInfo: { MockMTPClient().storages[0] }
            ))
            let token = Data("\(server.authUser):\(server.authPass)".utf8).base64EncodedString()
            let headers = ["authorization": "Basic \(token)", "destination": "/d/a.txt"]
            let response = server.processRequest(method: "MOVE", rawTarget: "/d/b.txt", headers: headers, body: Data())
            return (response.status, fake.device.contents)
        }
        let done = try move { _ in }
        XCTAssertEqual(done.0, 204)
        XCTAssertEqual(done.1, ["a.txt": "SOURCE"])

        let refused = try move { $0.refuseRenameTo = { new, old in new == "a.txt" && old == "b.txt" } }
        XCTAssertEqual(refused.0, 500)
        XCTAssertEqual(refused.1, ["a.txt": "OLD", "b.txt": "SOURCE"])

        let noRename = try move { $0.refuseRenameTo = { _, _ in true } }
        XCTAssertEqual(noRename.0, 204)
        XCTAssertEqual(noRename.1, ["a.txt": "SOURCE"])
    }
}

/// Appareil MTP simulé au niveau des conteneurs USB (un seul dossier, la racine).
final class FakeDevice: MTPTransport {
    private var files: [UInt32: (name: String, data: Data)] = [:]
    private var nextHandle: UInt32 = 10
    private var reads: [Data] = []
    private var pending: (op: UInt16, tx: UInt32, params: [UInt32])?
    private var lastCreated: UInt32 = 0
    var failSendObject = false
    var failSendObjectNamed: String?
    var refuseRenameTo: (_ new: String, _ old: String) -> Bool = { _, _ in false }

    var contents: [String: String] {
        Dictionary(uniqueKeysWithValues: files.values.map { ($0.name, String(decoding: $0.data, as: UTF8.self)) })
    }

    static func client() throws -> (client: MTPClient, device: FakeDevice) {
        let device = FakeDevice()
        device.add("a.txt", "OLD")
        let client = MTPClient(transport: device)
        try client.openSession()
        return (client, device)
    }

    func add(_ name: String, _ content: String) {
        files[nextHandle] = (name, Data(content.utf8)); nextHandle += 1
    }

    func open() throws {}
    func close() {}
    func clearStall() {}
    func resetAndDrain() {}
    func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        guard !reads.isEmpty else { throw MTPError.timeout }
        return reads.removeFirst()
    }

    func writeBulk(_ raw: Data, timeoutMs: UInt32) throws {
        var r = MTPBinaryReader(data: Data(raw))
        _ = r.readUInt32()
        let type = r.readUInt16()!, code = r.readUInt16()!, tx = r.readUInt32()!
        if type == MTPContainerType.command.rawValue {
            var params: [UInt32] = []
            while let p = r.readUInt32() { params.append(p) }
            switch MTPOpCode(rawValue: code)! {
            case .sendObjectInfo, .sendObject, .setObjectPropValue:
                pending = (code, tx, params)
            case .getObjectHandles:
                var out = Data()
                MTPBinaryWriter.append(UInt32(files.count), to: &out)
                for h in files.keys.sorted() { MTPBinaryWriter.append(h, to: &out) }
                send(out, code, tx); answer(tx)
            case .getObjectInfo:
                let f = files[params[0]]!
                send(MTPBinaryWriter.makeObjectInfo(storageID: 1, formatCode: 0x3000, size: UInt32(f.data.count), parentHandle: 0, filename: f.name), code, tx)
                answer(tx)
            case .getObject:
                send(files[params[0]]!.data, code, tx); answer(tx)
            case .deleteObject:
                files.removeValue(forKey: params[0]); answer(tx)
            default:
                answer(tx)
            }
            return
        }
        guard let command = pending else { return }
        pending = nil
        let payload = Data(raw.dropFirst(12))
        switch MTPOpCode(rawValue: command.op)! {
        case .sendObjectInfo:
            var info = MTPBinaryReader(data: Data(payload.dropFirst(52)))
            lastCreated = nextHandle; nextHandle += 1
            files[lastCreated] = (info.readPTPString(), Data())
            answer(command.tx, params: [1, 0, lastCreated])
        case .sendObject:
            if failSendObject || files[lastCreated]?.name == failSendObjectNamed {
                answer(command.tx, code: MTPResponseCode.storeFull.rawValue)
            } else {
                files[lastCreated]?.data = payload
                answer(command.tx)
            }
        default:
            var name = MTPBinaryReader(data: payload)
            let new = name.readPTPString(), handle = command.params[0]
            if refuseRenameTo(new, files[handle]!.name) || files.values.contains(where: { $0.name == new }) {
                answer(command.tx, code: MTPResponseCode.operationNotSupported.rawValue)
            } else {
                files[handle]?.name = new
                answer(command.tx)
            }
        }
    }

    private func send(_ payload: Data, _ op: UInt16, _ tx: UInt32) {
        reads.append(MTPBinaryWriter.makeContainer(type: .data, code: op, transactionID: tx, payload: payload))
    }

    private func answer(_ tx: UInt32, code: UInt16 = MTPResponseCode.ok.rawValue, params: [UInt32] = []) {
        var out = Data()
        for p in params { MTPBinaryWriter.append(p, to: &out) }
        reads.append(MTPBinaryWriter.makeContainer(type: .response, code: code, transactionID: tx, payload: out))
    }
}

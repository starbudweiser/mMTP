import Foundation
import Network
import Security

/// Volume enregistré auprès du serveur WebDAV local.
struct WebDAVMountedShare {
    let slug: String
    let storageID: UInt32
    let displayName: String
    let client: MTPClientProtocol
    let showHiddenFiles: () -> Bool
    let storageInfo: () -> MTPStorageInfo
}

/// Serveur HTTP/1.1 + WebDAV (RFC 4918) écoutant uniquement sur 127.0.0.1 pour le Finder macOS.
final class WebDAVServer {
    private static let maxHeaderBytes = 64 * 1024               // 64 Ko max d'en-têtes HTTP
    private static let maxControlBodyBytes = 1024 * 1024        // 1 Mo max pour PROPFIND/PROPPATCH/LOCK
    private static let maxBodyBytes = Int(UInt32.max)           // Limite MTP 32 bits (~4 Go)
    private static let maxConcurrentConnections = 64
    private static let maxMetadataEntries = 512
    private static let maxMetadataTotalBytes = 16 * 1024 * 1024 // 16 Mo max en RAM pour ._*/.DS_Store

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "fr.stephan.mmtp.webdav", attributes: .concurrent)
    private let stateLock = NSLock()

    private var shares: [String: WebDAVMountedShare] = [:]
    /// Fichiers métadonnées macOS (._*, .DS_Store, .TemporaryItems) bornés en RAM pour éviter l'erreur Finder -36/-8062.
    private var macMetadataFiles: [String: Data] = [:]
    private var macMetadataOrder: [String] = []
    private var macMetadataBytes: Int = 0
    private var locks: [String: String] = [:]
    private var activeConnections: Int = 0
    private var inflightTransfers = 0
    private var lastTransferAt = Date.distantPast
    /// Délai pendant lequel le Finder est considéré comme encore en train de copier (suite de requêtes).
    private static let transferGrace: TimeInterval = 60

    /// Vrai pendant une copie : sert à ne pas installer de mise à jour au milieu d'un transfert.
    var isTransferring: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return inflightTransfers > 0 || Date().timeIntervalSince(lastTransferAt) < Self.transferGrace
    }

    private func noteTransfer(_ delta: Int = 0) {
        stateLock.lock(); defer { stateLock.unlock() }
        inflightTransfers = max(0, inflightTransfers + delta)
        lastTransferAt = Date()
    }

    private(set) var activePort: UInt16 = 0
    private(set) var isRunning = false
    let authUser = "mmtp"
    let authPass: String = WebDAVServer.generateSecretToken()

    private lazy var expectedAuthHeader: [UInt8] = {
        let token = Data("\(authUser):\(authPass)".utf8).base64EncodedString()
        return Array("Basic \(token)".utf8)
    }()

    var onActivity: ((ActivityEntry.Kind, String, String, Int) -> Void)?
    var onDebugLog: ((String) -> Void)?

    private static func generateSecretToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    func start(preferredPort: UInt16?) throws -> UInt16 {
        stop()
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true // Supprime les délais Nagle (40 ms) sur les échanges WebDAV (PROPFIND/MKCOL/LOCK/MOVE)
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: preferredPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        )

        let listener = try NWListener(using: params)
        self.listener = listener

        let sem = DispatchSemaphore(value: 0)
        var startError: Error?

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.activePort = listener.port?.rawValue ?? 0
                self?.isRunning = true
                sem.signal()
            case .failed(let err):
                startError = err
                self?.isRunning = false
                sem.signal()
            case .cancelled:
                self?.isRunning = false
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        listener.start(queue: queue)
        _ = sem.wait(timeout: .now() + 5)

        if let err = startError { throw err }
        guard activePort > 0 else {
            throw NSError(domain: "mMTP.WebDAV", code: 1, userInfo: [NSLocalizedDescriptionKey: L.t("err.bind")])
        }
        return activePort
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        activePort = 0
        stateLock.lock()
        macMetadataFiles.removeAll()
        macMetadataOrder.removeAll()
        macMetadataBytes = 0
        locks.removeAll()
        activeConnections = 0
        stateLock.unlock()
    }

    func registerShare(_ share: WebDAVMountedShare) {
        stateLock.lock()
        shares[share.slug] = share
        stateLock.unlock()
    }

    func unregisterShare(slug: String) {
        stateLock.lock()
        shares.removeValue(forKey: slug)
        let prefix = "\(slug)/"
        for k in macMetadataFiles.keys where k.hasPrefix(prefix) {
            if let removed = macMetadataFiles.removeValue(forKey: k) {
                macMetadataBytes -= removed.count
            }
        }
        macMetadataOrder.removeAll { $0.hasPrefix(prefix) }
        stateLock.unlock()
    }

    func shareURL(for slug: String) -> URL? {
        guard isRunning, activePort > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(activePort)/\(slug)")
    }

    // MARK: - Connexions HTTP/1.1

    private func handleConnection(_ conn: NWConnection) {
        stateLock.lock()
        if activeConnections >= Self.maxConcurrentConnections {
            stateLock.unlock()
            conn.cancel()
            return
        }
        activeConnections += 1
        stateLock.unlock()

        var released = false
        let releaseOnce: () -> Void = { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            if !released {
                released = true
                self.activeConnections = max(0, self.activeConnections - 1)
            }
            self.stateLock.unlock()
        }

        onDebugLog?("CONN OPEN")
        conn.stateUpdateHandler = { [weak self] st in
            self?.onDebugLog?("CONN STATE \(st)")
            switch st {
            case .cancelled, .failed:
                releaseOnce()
            default:
                break
            }
        }
        conn.start(queue: queue)
        receiveRequest(on: conn, buffer: Data())
    }

    private func receiveRequest(on conn: NWConnection, buffer: Data) {
        let sep = Data("\r\n\r\n".utf8)
        if buffer.range(of: sep) != nil {
            handleBufferedRequest(on: conn, acc: buffer)
            return
        }
        if buffer.count > Self.maxHeaderBytes {
            sendResponse(HTTPResponse(status: 431, reason: "Request Header Fields Too Large"), keepAlive: false, leftover: Data(), on: conn)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            if acc.range(of: sep) == nil {
                if acc.count > Self.maxHeaderBytes {
                    self.sendResponse(HTTPResponse(status: 431, reason: "Request Header Fields Too Large"), keepAlive: false, leftover: Data(), on: conn)
                } else if isComplete {
                    conn.cancel()
                } else {
                    self.receiveRequest(on: conn, buffer: acc)
                }
                return
            }
            self.handleBufferedRequest(on: conn, acc: acc)
        }
    }

    private func handleBufferedRequest(on conn: NWConnection, acc: Data) {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerRange = acc.range(of: sep) else { conn.cancel(); return }
        if headerRange.lowerBound > Self.maxHeaderBytes {
            sendResponse(HTTPResponse(status: 431, reason: "Request Header Fields Too Large"), keepAlive: false, leftover: Data(), on: conn)
            return
        }

        let headerData = acc[..<headerRange.lowerBound]
        guard let headerStr = String(data: headerData, encoding: .utf8) else {
            conn.cancel(); return
        }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { conn.cancel(); return }
        let parts = reqLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { conn.cancel(); return }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        var headers: [String: String] = [:]
        headers.reserveCapacity(lines.count)
        var duplicateContentLength = false
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if k == "content-length", let prev = headers[k], prev != v {
                    duplicateContentLength = true
                }
                headers[k] = v
            }
        }
        if duplicateContentLength {
            sendResponse(HTTPResponse(status: 400, reason: "Bad Request"), keepAlive: false, leftover: Data(), on: conn)
            return
        }
        if let host = headers["host"], !Self.isAllowedLoopbackHost(host) {
            sendResponse(HTTPResponse(status: 403, reason: "Forbidden"), keepAlive: false, leftover: Data(), on: conn)
            return
        }

        let contentLength: Int
        if let clRaw = headers["content-length"] {
            guard let parsed = Int(clRaw), parsed >= 0 else {
                sendResponse(HTTPResponse(status: 400, reason: "Bad Request"), keepAlive: false, leftover: Data(), on: conn)
                return
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        let bodyLimit = (method == "PUT") ? Self.maxBodyBytes : Self.maxControlBodyBytes
        if contentLength > bodyLimit {
            sendResponse(HTTPResponse(status: 413, reason: "Payload Too Large"), keepAlive: false, leftover: Data(), on: conn)
            return
        }

        if headers["expect"]?.lowercased() == "100-continue" {
            conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }

        let shouldKeepAlive = headers["connection"]?.lowercased() != "close"
        let bodyStart = headerRange.upperBound
        let existingBody = Data(acc[bodyStart...])
        let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true

        if isChunked {
            let chunkedAcc = ChunkedAccumulator()
            if let body = chunkedAcc.decoder.append(existingBody) {
                let resp = autoreleasepool { self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body) }
                self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: chunkedAcc.decoder.leftover, on: conn)
            } else {
                self.readChunkedBody(conn: conn, acc: chunkedAcc, maxBytes: bodyLimit) { body, leftover in
                    let resp = autoreleasepool { self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body) }
                    self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: leftover, on: conn)
                }
            }
        } else if existingBody.count < contentLength {
            let bodyAcc = FixedBodyAccumulator(capacity: min(contentLength, 256 * 1024 * 1024), initial: existingBody)
            self.readFixedBody(conn: conn, acc: bodyAcc, targetLength: contentLength) { body, leftover in
                let resp = autoreleasepool { self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body) }
                self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: leftover, on: conn)
            }
        } else {
            let body = contentLength > 0 ? Data(existingBody.prefix(contentLength)) : Data()
            let leftover = contentLength < existingBody.count ? Data(existingBody.dropFirst(contentLength)) : Data()
            let resp = autoreleasepool { self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body) }
            self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: leftover, on: conn)
        }
    }

    /// Accumulateur par référence évitant les copies CoW O(N²) de `Data` dans les closures `@escaping` de `NWConnection.receive`.
    private final class FixedBodyAccumulator {
        var data: Data
        init(capacity: Int, initial: Data) {
            self.data = Data(capacity: capacity)
            self.data.append(initial)
        }
    }

    private final class ChunkedAccumulator {
        var decoder = ChunkedDecoder()
        var totalReceived: Int = 0
    }

    private func readFixedBody(conn: NWConnection, acc: FixedBodyAccumulator, targetLength: Int, done: @escaping (Data, Data) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            if let data { acc.data.append(data) }
            if targetLength > Self.maxControlBodyBytes { self.noteTransfer() }
            if acc.data.count >= targetLength {
                let body: Data
                let leftover: Data
                if acc.data.count == targetLength {
                    body = acc.data
                    leftover = Data()
                } else {
                    body = Data(acc.data.prefix(targetLength))
                    leftover = Data(acc.data.dropFirst(targetLength))
                }
                acc.data = Data()
                done(body, leftover)
            } else if isComplete {
                // Connexion TCP coupée avant réception complète : annuler plutôt qu'écrire un fichier tronqué
                acc.data = Data()
                conn.cancel()
            } else {
                self.readFixedBody(conn: conn, acc: acc, targetLength: targetLength, done: done)
            }
        }
    }

    /// Décodeur HTTP Transfer-Encoding: chunked incrémental O(N) avec curseur (évite les décalages mémoire).
    struct ChunkedDecoder {
        private var pending = Data()
        private var cursor: Int = 0
        private var output = Data()
        private var remainingInChunk: Int? = nil
        private var expectingChunkCRLF = false
        private(set) var finished = false
        private(set) var leftover = Data()

        private var availableCount: Int { pending.count - cursor }

        private mutating func compactIfNeeded() {
            if cursor >= 65_536 && cursor > pending.count / 2 {
                pending.removeSubrange(..<cursor)
                cursor = 0
            }
        }

        mutating func append(_ chunk: Data) -> Data? {
            if !chunk.isEmpty { pending.append(chunk) }
            let crlf = Data("\r\n".utf8)
            while !finished {
                if expectingChunkCRLF {
                    guard availableCount >= 2 else { return nil }
                    cursor += 2
                    expectingChunkCRLF = false
                    compactIfNeeded()
                }
                if let rem = remainingInChunk {
                    if availableCount == 0 { return nil }
                    let take = min(rem, availableCount)
                    output.append(pending[cursor..<(cursor + take)])
                    cursor += take
                    compactIfNeeded()
                    if take == rem {
                        remainingInChunk = nil
                        expectingChunkCRLF = true
                    } else {
                        remainingInChunk = rem - take
                        return nil
                    }
                } else {
                    guard let lineEnd = pending.range(of: crlf, in: cursor..<pending.endIndex) else { return nil }
                    let sizeStr = String(data: pending[cursor..<lineEnd.lowerBound], encoding: .utf8)?
                        .split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
                    guard let chunkSize = Int(sizeStr, radix: 16), chunkSize >= 0 else {
                        finished = true
                        return output
                    }
                    let afterLine = lineEnd.upperBound
                    if chunkSize == 0 {
                        if pending[afterLine...].starts(with: crlf) {
                            let nextPos = afterLine + 2
                            if nextPos < pending.endIndex {
                                leftover = Data(pending[nextPos...])
                            }
                            pending.removeAll(keepingCapacity: false)
                            cursor = 0
                            finished = true
                            return output
                        } else if let endTrailers = pending.range(of: Data("\r\n\r\n".utf8), in: afterLine..<pending.endIndex) {
                            let nextPos = endTrailers.upperBound
                            if nextPos < pending.endIndex {
                                leftover = Data(pending[nextPos...])
                            }
                            pending.removeAll(keepingCapacity: false)
                            cursor = 0
                            finished = true
                            return output
                        } else {
                            return nil
                        }
                    } else {
                        cursor = afterLine
                        remainingInChunk = chunkSize
                        compactIfNeeded()
                    }
                }
            }
            return output
        }

        mutating func finishTruncated() -> Data {
            finished = true
            pending.removeAll(keepingCapacity: false)
            return output
        }
    }

    private func readChunkedBody(conn: NWConnection, acc: ChunkedAccumulator, maxBytes: Int, done: @escaping (Data, Data) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            if let data {
                acc.totalReceived += data.count
                if acc.totalReceived > Self.maxControlBodyBytes { self.noteTransfer() }
                if acc.totalReceived > maxBytes {
                    self.sendResponse(HTTPResponse(status: 413, reason: "Payload Too Large"), keepAlive: false, leftover: Data(), on: conn)
                    return
                }
                if let body = acc.decoder.append(data) {
                    done(body, acc.decoder.leftover)
                    return
                }
            }
            if isComplete {
                // Flux chunked interrompu avant le terminateur 0\r\n\r\n : ne pas écrire un fichier tronqué
                conn.cancel()
            } else {
                self.readChunkedBody(conn: conn, acc: acc, maxBytes: maxBytes, done: done)
            }
        }
    }

    static func decodeChunked(_ raw: Data) -> Data? {
        var dec = ChunkedDecoder()
        return dec.append(raw)
    }

    /// Envoi zéro-copie : les en-têtes et le corps sont envoyés en lot sans dupliquer les gros fichiers en RAM.
    private func sendResponse(_ response: HTTPResponse, keepAlive: Bool, leftover: Data, on conn: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(response.reason)\r\n"
        head += "Server: mMTP-WebDAV/1.0\r\n"
        head += "Date: \(Self.rfc1123(Date()))\r\n"
        head += keepAlive ? "Connection: keep-alive\r\n" : "Connection: close\r\n"
        if response.headers["Content-Length"] == nil {
            head += "Content-Length: \(response.body.count)\r\n"
        }
        for (k, v) in response.headers {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        onDebugLog?("RESP \(response.status) len=\(response.body.count) keepAlive=\(keepAlive)")

        let headData = Data(head.utf8)
        let bodyData = response.body

        if keepAlive {
            conn.batch {
                if bodyData.isEmpty {
                    conn.send(content: headData, completion: .contentProcessed { [weak self] err in
                        if err != nil { conn.cancel() }
                        else { self?.receiveRequest(on: conn, buffer: leftover) }
                    })
                } else {
                    conn.send(content: headData, completion: .idempotent)
                    conn.send(content: bodyData, completion: .contentProcessed { [weak self] err in
                        if err != nil { conn.cancel() }
                        else { self?.receiveRequest(on: conn, buffer: leftover) }
                    })
                }
            }
        } else {
            conn.batch {
                if bodyData.isEmpty {
                    conn.send(content: headData, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                } else {
                    conn.send(content: headData, completion: .idempotent)
                    conn.send(content: bodyData, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                }
            }
        }
    }

    // MARK: - Traitement WebDAV

    struct HTTPResponse {
        let status: Int
        let reason: String
        var headers: [String: String] = [:]
        var body: Data = Data()
    }

    func processRequest(method: String, rawTarget: String, headers: [String: String], body: Data) -> HTTPResponse {
        onDebugLog?("REQ \(method) \(rawTarget) body=\(String(decoding: body, as: UTF8.self).prefix(180))")
        let normalizedTarget: String
        if rawTarget.lowercased().hasPrefix("http://"), let u = URL(string: rawTarget) {
            normalizedTarget = u.path
        } else {
            normalizedTarget = rawTarget
        }
        let pathOnly = normalizedTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? normalizedTarget
        let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly
        if decodedPath.contains("\0") {
            return HTTPResponse(status: 400, reason: "Bad Request")
        }
        let components = decodedPath.split(separator: "/").map(String.init)
        if components.contains(".") || components.contains("..") {
            return HTTPResponse(status: 400, reason: "Bad Request")
        }

        if !isAuthorized(headers: headers) {
            return HTTPResponse(status: 401, reason: "Unauthorized", headers: [
                "WWW-Authenticate": "Basic realm=\"mMTP\""
            ])
        }

        if method == "OPTIONS" {
            return HTTPResponse(status: 200, reason: "OK", headers: [
                "DAV": "1, 2",
                "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, PROPPATCH, MKCOL, MOVE, LOCK, UNLOCK",
                "MS-Author-Via": "DAV"
            ])
        }

        if components.isEmpty && method == "PROPFIND" {
            let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">\(Self.davFolderResponse(href: "/", modified: Date(), quotaQuery: false))</D:multistatus>"
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "text/xml; charset=\"utf-8\""], body: Data(xml.utf8))
        }

        guard let slug = components.first else {
            return HTTPResponse(status: 404, reason: "Not Found")
        }

        stateLock.lock()
        let share = shares[slug]
        stateLock.unlock()
        guard let share else {
            return HTTPResponse(status: 404, reason: "Not Found")
        }

        let relComponents = Array(components.dropFirst())
        let metaKey = "\(slug)/" + relComponents.joined(separator: "/")

        // Gestion transparente des fichiers et dossiers métadonnées macOS (._*, .DS_Store, .TemporaryItems…) en RAM
        if relComponents.contains(where: Self.isMacOSMetadataName) {
            return handleMacMetadata(method: method, key: metaKey, href: pathOnly, headers: headers, body: body)
        }

        let isTransfer = ["GET", "PUT", "MKCOL", "DELETE", "MOVE"].contains(method)
        if isTransfer { noteTransfer(1) }
        defer { if isTransfer { noteTransfer(-1) } }

        switch method {
        case "PROPFIND":
            let depth = headers["depth"] ?? "1"
            let bodyStr = String(decoding: body, as: UTF8.self)
            return handlePropfind(share: share, relComponents: relComponents, depth: depth, bodyStr: bodyStr)

        case "PROPPATCH":
            let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>\(Self.xmlEscape(Self.encodePath(["", slug] + relComponents)))</D:href>
                <D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
              </D:response>
            </D:multistatus>
            """
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "text/xml; charset=\"utf-8\""], body: Data(xml.utf8))

        case "GET", "HEAD":
            return handleGet(share: share, relComponents: relComponents, headers: headers, headOnly: method == "HEAD")

        case "PUT":
            return handlePut(share: share, relComponents: relComponents, body: body)

        case "MKCOL":
            return handleMkcol(share: share, relComponents: relComponents)

        case "DELETE":
            return handleDelete(share: share, relComponents: relComponents)

        case "MOVE":
            let dest = headers["destination"] ?? ""
            let overwrite = (headers["overwrite"] ?? "T").uppercased() != "F"
            return handleMove(share: share, slug: slug, relComponents: relComponents, destinationHeader: dest, overwrite: overwrite)

        case "LOCK":
            let token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
            storeLock(key: metaKey, token: token)
            return Self.lockOKResponse(token: token)

        case "UNLOCK":
            stateLock.lock(); locks.removeValue(forKey: metaKey); stateLock.unlock()
            return HTTPResponse(status: 204, reason: "No Content")

        default:
            return HTTPResponse(status: 405, reason: "Method Not Allowed")
        }
    }

    private func handlePropfind(share: WebDAVMountedShare, relComponents: [String], depth: String, bodyStr: String) -> HTTPResponse {
        do {
            let showHidden = share.showHiddenFiles()
            var responsesXML = ""

            if relComponents.isEmpty {
                let isQuotaQuery = bodyStr.contains("quota")
                responsesXML += Self.davFolderResponse(
                    href: Self.encodePath([share.slug], trailingSlash: true),
                    modified: Date(),
                    quotaQuery: isQuotaQuery
                )
                if depth != "0" {
                    let children = try share.client.listChildren(storageID: share.storageID, parentHandle: MTPClient.rootParentHandle)
                    responsesXML.reserveCapacity(responsesXML.utf8.count + children.count * 512)
                    for item in children where showHidden || !item.filename.hasPrefix(".") {
                        responsesXML += Self.davItemResponse(slug: share.slug, parentPath: [], item: item)
                    }
                }
            } else {
                guard let target = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents) else {
                    return HTTPResponse(status: 404, reason: "Not Found")
                }
                responsesXML += Self.davItemResponse(slug: share.slug, parentPath: Array(relComponents.dropLast()), item: target)
                if target.isFolder && depth != "0" {
                    let children = try share.client.listChildren(storageID: share.storageID, parentHandle: target.handle)
                    responsesXML.reserveCapacity(responsesXML.utf8.count + children.count * 512)
                    for item in children where showHidden || !item.filename.hasPrefix(".") {
                        responsesXML += Self.davItemResponse(slug: share.slug, parentPath: relComponents, item: item)
                    }
                }
            }

            let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">\(responsesXML)</D:multistatus>"
            return HTTPResponse(
                status: 207,
                reason: "Multi-Status",
                headers: ["Content-Type": "text/xml; charset=\"utf-8\""],
                body: Data(xml.utf8)
            )
        } catch {
            onActivity?(.error, share.displayName, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleGet(share: WebDAVMountedShare, relComponents: [String], headers: [String: String], headOnly: Bool) -> HTTPResponse {
        do {
            if relComponents.isEmpty {
                return HTTPResponse(status: 200, reason: "OK", headers: ["Content-Type": "text/plain; charset=utf-8"])
            }
            guard let obj = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents) else {
                return HTTPResponse(status: 404, reason: "Not Found")
            }
            if obj.isFolder {
                return HTTPResponse(status: 200, reason: "OK", headers: ["Last-Modified": Self.rfc1123(obj.modificationDate)])
            }
            var respHeaders: [String: String] = [
                "Accept-Ranges": "bytes",
                "Last-Modified": Self.rfc1123(obj.modificationDate),
                "ETag": "\"\(obj.handle)-\(obj.size)\""
            ]
            if headOnly {
                respHeaders["Content-Length"] = "\(obj.size)"
                return HTTPResponse(status: 200, reason: "OK", headers: respHeaders)
            }

            if let rangeHeader = headers["range"], let (start, end) = Self.parseByteRange(rangeHeader, totalSize: obj.size) {
                let len = end - start + 1
                let chunk = try share.client.readObject(handle: obj.handle, offset: start, length: len)
                respHeaders["Content-Range"] = "bytes \(start)-\(start + UInt64(max(0, chunk.count - 1)))/\(obj.size)"
                onActivity?(.read, obj.filename, ByteFormatter.format(UInt64(chunk.count)), chunk.count)
                return HTTPResponse(status: 206, reason: "Partial Content", headers: respHeaders, body: chunk)
            }

            let data = try share.client.readObject(handle: obj.handle, offset: 0, length: nil)
            onActivity?(.read, obj.filename, ByteFormatter.format(UInt64(data.count)), data.count)
            return HTTPResponse(status: 200, reason: "OK", headers: respHeaders, body: data)
        } catch {
            onActivity?(.error, relComponents.last ?? share.displayName, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handlePut(share: WebDAVMountedShare, relComponents: [String], body: Data) -> HTTPResponse {
        guard let filename = relComponents.last else { return HTTPResponse(status: 400, reason: "Bad Request") }
        do {
            let parentPath = Array(relComponents.dropLast())
            let parentHandle: UInt32
            if parentPath.isEmpty {
                parentHandle = MTPClient.rootParentHandle
            } else {
                guard let folder = try share.client.resolvePath(storageID: share.storageID, pathComponents: parentPath),
                      folder.isFolder else {
                    return HTTPResponse(status: 409, reason: "Conflict")
                }
                parentHandle = folder.handle
            }
            // Ne jamais écraser un dossier existant par un PUT fichier
            if let existing = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents),
               existing.isFolder {
                return HTTPResponse(status: 405, reason: "Method Not Allowed")
            }
            _ = try share.client.writeFile(storageID: share.storageID, parentHandle: parentHandle, name: filename, data: body)
            onActivity?(.write, filename, ByteFormatter.format(UInt64(body.count)), body.count)
            return HTTPResponse(status: 201, reason: "Created")
        } catch {
            onActivity?(.error, filename, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleMkcol(share: WebDAVMountedShare, relComponents: [String]) -> HTTPResponse {
        guard let folderName = relComponents.last else { return HTTPResponse(status: 400, reason: "Bad Request") }
        do {
            let parentPath = Array(relComponents.dropLast())
            let parentHandle: UInt32
            if parentPath.isEmpty {
                parentHandle = MTPClient.rootParentHandle
            } else {
                guard let parent = try share.client.resolvePath(storageID: share.storageID, pathComponents: parentPath),
                      parent.isFolder else {
                    return HTTPResponse(status: 409, reason: "Conflict")
                }
                parentHandle = parent.handle
            }
            if (try? share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents)) != nil {
                return HTTPResponse(status: 405, reason: "Method Not Allowed")
            }
            _ = try share.client.createFolder(storageID: share.storageID, parentHandle: parentHandle, name: folderName)
            onActivity?(.write, folderName, "MKCOL", 0)
            return HTTPResponse(status: 201, reason: "Created")
        } catch {
            onActivity?(.error, folderName, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleDelete(share: WebDAVMountedShare, relComponents: [String]) -> HTTPResponse {
        guard !relComponents.isEmpty else { return HTTPResponse(status: 403, reason: "Forbidden") }
        do {
            guard let target = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents) else {
                return HTTPResponse(status: 404, reason: "Not Found")
            }
            try share.client.deleteObject(handle: target.handle, storageID: share.storageID, parentHandle: target.parentHandle)
            onActivity?(.write, target.filename, "DELETE", 0)
            return HTTPResponse(status: 204, reason: "No Content")
        } catch {
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleMove(share: WebDAVMountedShare, slug: String, relComponents: [String], destinationHeader: String, overwrite: Bool = true) -> HTTPResponse {
        let destRawPath: String
        if destinationHeader.lowercased().hasPrefix("http://") || destinationHeader.lowercased().hasPrefix("https://") {
            guard let destURL = URL(string: destinationHeader) else { return HTTPResponse(status: 400, reason: "Bad Request") }
            if let host = destURL.host, !Self.isAllowedLoopbackHost(host) {
                return HTTPResponse(status: 502, reason: "Bad Gateway")
            }
            destRawPath = destURL.path
        } else {
            let trimmed = destinationHeader.split(separator: "?", maxSplits: 1).first.map(String.init) ?? destinationHeader
            destRawPath = trimmed.removingPercentEncoding ?? trimmed
        }
        if destRawPath.contains("\0") { return HTTPResponse(status: 400, reason: "Bad Request") }
        let destParts = destRawPath.split(separator: "/").map(String.init)
        if destParts.contains(".") || destParts.contains("..") { return HTTPResponse(status: 400, reason: "Bad Request") }
        guard destParts.first == slug else { return HTTPResponse(status: 502, reason: "Bad Gateway") }
        let destRel = Array(destParts.dropFirst())
        guard let newName = destRel.last else { return HTTPResponse(status: 400, reason: "Bad Request") }

        do {
            guard let source = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents) else {
                return HTTPResponse(status: 404, reason: "Not Found")
            }
            // Si la destination est une métadonnée macOS (ex. renommage d'un fichier temporaire vers .DS_Store), basculer en RAM
            if destRel.contains(where: Self.isMacOSMetadataName) {
                let data = (try? share.client.readObject(handle: source.handle, offset: 0, length: nil)) ?? Data()
                try? share.client.deleteObject(handle: source.handle, storageID: share.storageID, parentHandle: source.parentHandle)
                let destKey = "\(slug)/" + destRel.joined(separator: "/")
                stateLock.lock()
                storeMetadataLocked(key: destKey, data: data)
                stateLock.unlock()
                return HTTPResponse(status: 201, reason: "Created")
            }
            let newParentPath = Array(destRel.dropLast())
            let newParentHandle: UInt32
            if newParentPath.isEmpty {
                newParentHandle = MTPClient.rootParentHandle
            } else {
                guard let folder = try share.client.resolvePath(storageID: share.storageID, pathComponents: newParentPath),
                      folder.isFolder else {
                    return HTTPResponse(status: 409, reason: "Conflict")
                }
                newParentHandle = folder.handle
            }
            var replaced: MTPObjectInfo?
            var backupName = ""
            func rename(_ object: MTPObjectInfo, from: String, to: String, parent: UInt32) throws {
                try share.client.renameOrMoveObject(handle: object.handle, storageID: share.storageID, oldParent: parent,
                                                    newParent: parent, oldName: from, newName: to, isFolder: object.isFolder)
            }
            if let existing = try share.client.resolvePath(storageID: share.storageID, pathComponents: destRel),
               existing.handle != source.handle {
                guard overwrite else {
                    return HTTPResponse(status: 412, reason: "Precondition Failed")
                }
                if existing.isFolder && !source.isFolder {
                    return HTTPResponse(status: 405, reason: "Method Not Allowed")
                }
                // L'ancien est mis de côté, et supprimé seulement quand le nouveau est à sa place
                backupName = MTPClient.sideName("old", existing.filename)
                do {
                    try rename(existing, from: existing.filename, to: backupName, parent: existing.parentHandle)
                    replaced = existing
                } catch MTPError.protocolError where !source.isFolder && !existing.isFolder {
                    // Appareil sans renommage : réécrire la destination puis supprimer la source
                    let data = try share.client.readObject(handle: source.handle, offset: 0, length: nil)
                    _ = try share.client.writeFile(storageID: share.storageID, parentHandle: newParentHandle, name: newName, data: data)
                    try share.client.deleteObject(handle: source.handle, storageID: share.storageID, parentHandle: source.parentHandle)
                    onActivity?(.write, newName, "MOVE", 0)
                    return HTTPResponse(status: 204, reason: "No Content")
                }
            }
            do {
                try share.client.renameOrMoveObject(
                    handle: source.handle,
                    storageID: share.storageID,
                    oldParent: source.parentHandle,
                    newParent: newParentHandle,
                    oldName: source.filename,
                    newName: newName,
                    isFolder: source.isFolder
                )
            } catch {
                if let replaced {
                    try? rename(replaced, from: backupName, to: replaced.filename, parent: replaced.parentHandle)
                }
                throw error
            }
            if let replaced {
                try? share.client.deleteObject(handle: replaced.handle, storageID: share.storageID, parentHandle: replaced.parentHandle)
            }
            onActivity?(.write, newName, "MOVE", 0)
            return replaced != nil
                ? HTTPResponse(status: 204, reason: "No Content")
                : HTTPResponse(status: 201, reason: "Created")
        } catch {
            onActivity?(.error, newName, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func storeMetadataLocked(key: String, data: Data) {
        if let old = macMetadataFiles[key] {
            macMetadataBytes -= old.count
            macMetadataOrder.removeAll { $0 == key }
        }
        macMetadataFiles[key] = data
        macMetadataBytes += data.count
        macMetadataOrder.append(key)

        while (macMetadataFiles.count > Self.maxMetadataEntries || macMetadataBytes > Self.maxMetadataTotalBytes),
              let oldest = macMetadataOrder.first {
            macMetadataOrder.removeFirst()
            if let evicted = macMetadataFiles.removeValue(forKey: oldest) {
                macMetadataBytes -= evicted.count
            }
        }
    }

    private func storeLock(key: String, token: String) {
        stateLock.lock()
        if locks.count >= Self.maxMetadataEntries {
            locks.removeAll(keepingCapacity: true)
        }
        locks[key] = token
        stateLock.unlock()
    }

    private static func lockOKResponse(token: String) -> HTTPResponse {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:prop xmlns:D="DAV:">
          <D:lockdiscovery><D:activelock>
            <D:locktype><D:write/></D:locktype>
            <D:lockscope><D:exclusive/></D:lockscope>
            <D:depth>0</D:depth>
            <D:timeout>Second-3600</D:timeout>
            <D:locktoken><D:href>\(token)</D:href></D:locktoken>
          </D:activelock></D:lockdiscovery>
        </D:prop>
        """
        return HTTPResponse(
            status: 200,
            reason: "OK",
            headers: ["Content-Type": "text/xml; charset=\"utf-8\"", "Lock-Token": "<\(token)>"],
            body: Data(xml.utf8)
        )
    }

    private func handleMacMetadata(method: String, key: String, href: String, headers: [String: String], body: Data) -> HTTPResponse {
        stateLock.lock(); defer { stateLock.unlock() }
        switch method {
        case "PUT":
            storeMetadataLocked(key: key, data: body)
            return HTTPResponse(status: 201, reason: "Created")
        case "MKCOL":
            storeMetadataLocked(key: key, data: Data())
            return HTTPResponse(status: 201, reason: "Created")
        case "GET", "HEAD":
            guard let data = macMetadataFiles[key] else { return HTTPResponse(status: 404, reason: "Not Found") }
            return HTTPResponse(
                status: 200,
                reason: "OK",
                headers: [
                    "Content-Length": "\(data.count)",
                    "Last-Modified": Self.rfc1123(Date()),
                    "ETag": "\"meta-\(data.count)\""
                ],
                body: method == "HEAD" ? Data() : data
            )
        case "DELETE":
            if let removed = macMetadataFiles.removeValue(forKey: key) {
                macMetadataBytes -= removed.count
            }
            let prefix = key + "/"
            for k in macMetadataFiles.keys where k.hasPrefix(prefix) {
                if let removed = macMetadataFiles.removeValue(forKey: k) {
                    macMetadataBytes -= removed.count
                }
            }
            macMetadataOrder.removeAll { $0 == key || $0.hasPrefix(prefix) }
            return HTTPResponse(status: 204, reason: "No Content")
        case "MOVE":
            if let dest = headers["destination"], let destURL = URL(string: dest) {
                let destParts = destURL.path.split(separator: "/").map(String.init)
                if !destParts.contains(".") && !destParts.contains("..") {
                    let destKey = destParts.joined(separator: "/")
                    if let existing = macMetadataFiles.removeValue(forKey: key) {
                        macMetadataBytes -= existing.count
                        macMetadataOrder.removeAll { $0 == key }
                        storeMetadataLocked(key: destKey, data: existing)
                    }
                }
            }
            return HTTPResponse(status: 201, reason: "Created")
        case "PROPPATCH":
            let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>\(Self.xmlEscape(href))</D:href>
                <D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
              </D:response>
            </D:multistatus>
            """
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "text/xml; charset=\"utf-8\""], body: Data(xml.utf8))
        case "PROPFIND":
            guard let data = macMetadataFiles[key] else { return HTTPResponse(status: 404, reason: "Not Found") }
            let now = Date()
            let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>\(Self.xmlEscape(href))</D:href>
                <D:propstat><D:prop>
                  <D:resourcetype/>
                  <D:getcontentlength>\(data.count)</D:getcontentlength>
                  <D:creationdate>\(Self.iso8601(now))</D:creationdate>
                  <D:getlastmodified>\(Self.rfc1123(now))</D:getlastmodified>
                  <D:getetag>"meta-\(data.count)"</D:getetag>
                </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
              </D:response>
            </D:multistatus>
            """
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "text/xml; charset=\"utf-8\""], body: Data(xml.utf8))
        case "LOCK":
            let token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
            if locks.count >= Self.maxMetadataEntries { locks.removeAll(keepingCapacity: true) }
            locks[key] = token
            return Self.lockOKResponse(token: token)
        case "UNLOCK":
            locks.removeValue(forKey: key)
            return HTTPResponse(status: 204, reason: "No Content")
        default:
            return HTTPResponse(status: 404, reason: "Not Found")
        }
    }

    /// Bloque les attaques DNS rebinding : n'accepte que `127.0.0.1[:port]` ou `localhost[:port]`.
    static func isAllowedLoopbackHost(_ hostHeader: String) -> Bool {
        let lower = hostHeader.trimmingCharacters(in: .whitespaces).lowercased()
        let hostOnly = lower.split(separator: ":", maxSplits: 1).first.map(String.init) ?? lower
        return hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "[::1]"
    }

    /// Comparaison en temps constant de l'en-tête Authorization Basic.
    private func isAuthorized(headers: [String: String]) -> Bool {
        guard let auth = headers["authorization"] else { return false }
        let provided = Array(auth.utf8)
        let expected = expectedAuthHeader
        guard provided.count == expected.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<expected.count {
            diff |= provided[i] ^ expected[i]
        }
        return diff == 0
    }

    static func isMacOSMetadataName(_ name: String) -> Bool {
        name.hasPrefix("._") || name == ".DS_Store" || name == ".TemporaryItems" || name == ".Trashes" || name == ".Spotlight-V100"
    }

    // MARK: - XML & HTTP helpers (sans allocation DateFormatter)

    static func davFolderResponse(href: String, modified: Date, quotaQuery: Bool) -> String {
        if quotaQuery {
            return """
            <D:response>
              <D:href>\(xmlEscape(href))</D:href>
              <D:propstat>
                <D:prop>
                  <D:quota-available-bytes/>
                  <D:quota-used-bytes/>
                  <D:quota/>
                  <D:quotaused/>
                </D:prop>
                <D:status>HTTP/1.1 404 Not Found</D:status>
              </D:propstat>
            </D:response>
            """
        }
        return """
        <D:response>
          <D:href>\(xmlEscape(href))</D:href>
          <D:propstat>
            <D:prop>
              <D:resourcetype><D:collection/></D:resourcetype>
              <D:creationdate>\(iso8601(modified))</D:creationdate>
              <D:getlastmodified>\(rfc1123(modified))</D:getlastmodified>
            </D:prop>
            <D:status>HTTP/1.1 200 OK</D:status>
          </D:propstat>
        </D:response>
        """
    }

    static func davItemResponse(slug: String, parentPath: [String], item: MTPObjectInfo) -> String {
        let href = encodePath([slug] + parentPath + [item.filename], trailingSlash: item.isFolder)
        let typeTag = item.isFolder ? "<D:collection/>" : ""
        let lenTag = item.isFolder ? "" : "<D:getcontentlength>\(item.size)</D:getcontentlength>"
        return """
        <D:response>
          <D:href>\(xmlEscape(href))</D:href>
          <D:propstat>
            <D:prop>
              <D:displayname>\(xmlEscape(item.filename))</D:displayname>
              <D:resourcetype>\(typeTag)</D:resourcetype>
              \(lenTag)
              <D:creationdate>\(iso8601(item.creationDate))</D:creationdate>
              <D:getlastmodified>\(rfc1123(item.modificationDate))</D:getlastmodified>
              <D:getetag>"\(item.handle)-\(item.size)"</D:getetag>
            </D:prop>
            <D:status>HTTP/1.1 200 OK</D:status>
          </D:propstat>
        </D:response>
        """
    }

    private static let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// Format ISO-8601 UTC sans allocation `DateFormatter` (gmtime_r POSIX).
    static func iso8601(_ date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var tmVal = tm()
        gmtime_r(&t, &tmVal)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            Int(tmVal.tm_year) + 1900,
            Int(tmVal.tm_mon) + 1,
            Int(tmVal.tm_mday),
            Int(tmVal.tm_hour),
            Int(tmVal.tm_min),
            Int(tmVal.tm_sec)
        )
    }

    /// Format HTTP RFC-1123 GMT sans allocation `DateFormatter` (gmtime_r POSIX).
    static func rfc1123(_ date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var tmVal = tm()
        gmtime_r(&t, &tmVal)
        let wday = dayNames[max(0, min(6, Int(tmVal.tm_wday)))]
        let mon = monthNames[max(0, min(11, Int(tmVal.tm_mon)))]
        return String(
            format: "%@, %02d %@ %04d %02d:%02d:%02d GMT",
            wday,
            Int(tmVal.tm_mday),
            mon,
            Int(tmVal.tm_year) + 1900,
            Int(tmVal.tm_hour),
            Int(tmVal.tm_min),
            Int(tmVal.tm_sec)
        )
    }

    static func encodePath(_ components: [String], trailingSlash: Bool = false) -> String {
        let clean = components.filter { !$0.isEmpty }.map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0
        }
        let base = "/" + clean.joined(separator: "/")
        return trailingSlash && !base.hasSuffix("/") ? base + "/" : base
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func parseByteRange(_ header: String, totalSize: UInt64) -> (UInt64, UInt64)? {
        guard totalSize > 0, header.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let start = UInt64(parts[0]) ?? 0
        let end = parts[1].isEmpty ? (totalSize - 1) : min(totalSize - 1, UInt64(parts[1]) ?? (totalSize - 1))
        guard start <= end, start < totalSize else { return nil }
        return (start, end)
    }
}

import Foundation
import Network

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
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "fr.stephan.mmtp.webdav", attributes: .concurrent)
    private let stateLock = NSLock()

    private var shares: [String: WebDAVMountedShare] = [:]
    /// Fichiers métadonnées macOS (._*, .DS_Store, .TemporaryItems) gardés en mémoire pour éviter l'erreur Finder -36.
    private var macMetadataFiles: [String: Data] = [:]
    private var locks: [String: String] = [:]

    private(set) var activePort: UInt16 = 0
    private(set) var isRunning = false
    let authUser = "mmtp"
    let authPass = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    var onActivity: ((ActivityEntry.Kind, String, String, Int) -> Void)?
    var onDebugLog: ((String) -> Void)?

    func start(preferredPort: UInt16?) throws -> UInt16 {
        stop()
        let params = NWParameters.tcp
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
            throw NSError(domain: "mMTP.WebDAV", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to bind 127.0.0.1"])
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
        locks.removeAll()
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
        stateLock.unlock()
    }

    func shareURL(for slug: String) -> URL? {
        guard isRunning, activePort > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(activePort)/\(slug)")
    }

    // MARK: - Connexions HTTP/1.1

    private func handleConnection(_ conn: NWConnection) {
        onDebugLog?("CONN OPEN")
        conn.stateUpdateHandler = { [weak self] st in
            self?.onDebugLog?("CONN STATE \(st)")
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            guard acc.range(of: sep) != nil else {
                if isComplete { conn.cancel() }
                else { self.receiveRequest(on: conn, buffer: acc) }
                return
            }
            self.handleBufferedRequest(on: conn, acc: acc)
        }
    }

    private func handleBufferedRequest(on conn: NWConnection, acc: Data) {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerRange = acc.range(of: sep) else { conn.cancel(); return }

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
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }

            if headers["expect"]?.lowercased() == "100-continue" {
                conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            }

            let shouldKeepAlive = headers["connection"]?.lowercased() != "close"
            let bodyStart = headerRange.upperBound
            let existingBody = Data(acc[bodyStart...])
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true

            if isChunked {
                self.readChunkedBody(conn: conn, initial: existingBody) { body in
                    let resp = self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body)
                    self.sendResponse(resp, keepAlive: false, leftover: Data(), on: conn)
                }
            } else if existingBody.count < contentLength {
                self.readFixedBody(conn: conn, acc: existingBody, targetLength: contentLength) { body, leftover in
                    let resp = self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body)
                    self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: leftover, on: conn)
                }
            } else {
                let body = contentLength > 0 ? Data(existingBody.prefix(contentLength)) : Data()
                let leftover = contentLength < existingBody.count ? Data(existingBody.dropFirst(contentLength)) : Data()
                let resp = self.processRequest(method: method, rawTarget: rawTarget, headers: headers, body: body)
                self.sendResponse(resp, keepAlive: shouldKeepAlive, leftover: leftover, on: conn)
            }
    }

    private func readFixedBody(conn: NWConnection, acc: Data, targetLength: Int, done: @escaping (Data, Data) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var next = acc
            if let data { next.append(data) }
            if next.count >= targetLength || isComplete {
                let body = Data(next.prefix(targetLength))
                let leftover = targetLength < next.count ? Data(next.dropFirst(targetLength)) : Data()
                done(body, leftover)
            } else {
                self.readFixedBody(conn: conn, acc: next, targetLength: targetLength, done: done)
            }
        }
    }

    private func readChunkedBody(conn: NWConnection, initial: Data, done: @escaping (Data) -> Void) {
        if let decoded = Self.decodeChunked(initial) {
            done(decoded)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var next = initial
            if let data { next.append(data) }
            if let decoded = Self.decodeChunked(next) {
                done(decoded)
            } else if isComplete {
                done(next)
            } else {
                self.readChunkedBody(conn: conn, initial: next, done: done)
            }
        }
    }

    static func decodeChunked(_ raw: Data) -> Data? {
        var out = Data()
        var idx = raw.startIndex
        let crlf = Data("\r\n".utf8)
        while true {
            guard let lineEnd = raw.range(of: crlf, in: idx..<raw.endIndex) else { return nil }
            let sizeStr = String(data: raw[idx..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(sizeStr, radix: 16) else { return nil }
            let dataStart = lineEnd.upperBound
            if chunkSize == 0 {
                return out
            }
            let dataEnd = dataStart + chunkSize
            guard dataEnd + 2 <= raw.endIndex else { return nil }
            out.append(raw[dataStart..<dataEnd])
            idx = dataEnd + 2
        }
    }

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
        var payload = Data(head.utf8)
        payload.append(response.body)
        if keepAlive {
            conn.send(content: payload, completion: .contentProcessed { [weak self] err in
                if err != nil {
                    conn.cancel()
                } else {
                    self?.receiveRequest(on: conn, buffer: leftover)
                }
            })
        } else {
            conn.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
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
        let components = decodedPath.split(separator: "/").map(String.init)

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

        // Gestion transparente des fichiers AppleDouble (._*) et .DS_Store en RAM
        if let last = relComponents.last, Self.isMacOSMetadataName(last) {
            return handleMacMetadata(method: method, key: metaKey, href: pathOnly, body: body)
        }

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
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))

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
            return handleMove(share: share, slug: slug, relComponents: relComponents, destinationHeader: dest)

        case "LOCK":
            let token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
            stateLock.lock(); locks[metaKey] = token; stateLock.unlock()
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
                headers: ["Content-Type": "application/xml; charset=utf-8", "Lock-Token": "<\(token)>"],
                body: Data(xml.utf8)
            )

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
            _ = try share.client.createFolder(storageID: share.storageID, parentHandle: parentHandle, name: folderName)
            onActivity?(.write, folderName, "MKCOL", 0)
            return HTTPResponse(status: 201, reason: "Created")
        } catch {
            onActivity?(.error, folderName, error.localizedDescription, 0)
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleDelete(share: WebDAVMountedShare, relComponents: [String]) -> HTTPResponse {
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

    private func handleMove(share: WebDAVMountedShare, slug: String, relComponents: [String], destinationHeader: String) -> HTTPResponse {
        guard let destURL = URL(string: destinationHeader) else { return HTTPResponse(status: 400, reason: "Bad Request") }
        let destParts = destURL.path.split(separator: "/").map(String.init)
        guard destParts.first == slug else { return HTTPResponse(status: 502, reason: "Bad Gateway") }
        let destRel = Array(destParts.dropFirst())
        guard let newName = destRel.last else { return HTTPResponse(status: 400, reason: "Bad Request") }

        do {
            guard let source = try share.client.resolvePath(storageID: share.storageID, pathComponents: relComponents) else {
                return HTTPResponse(status: 404, reason: "Not Found")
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
            try share.client.renameOrMoveObject(
                handle: source.handle,
                storageID: share.storageID,
                oldParent: source.parentHandle,
                newParent: newParentHandle,
                newName: newName
            )
            return HTTPResponse(status: 201, reason: "Created")
        } catch {
            return HTTPResponse(status: 500, reason: "Internal Server Error")
        }
    }

    private func handleMacMetadata(method: String, key: String, href: String, body: Data) -> HTTPResponse {
        stateLock.lock(); defer { stateLock.unlock() }
        switch method {
        case "PUT":
            macMetadataFiles[key] = body
            return HTTPResponse(status: 201, reason: "Created")
        case "GET", "HEAD":
            guard let data = macMetadataFiles[key] else { return HTTPResponse(status: 404, reason: "Not Found") }
            return HTTPResponse(status: 200, reason: "OK", body: method == "HEAD" ? Data() : data)
        case "DELETE":
            macMetadataFiles.removeValue(forKey: key)
            return HTTPResponse(status: 204, reason: "No Content")
        case "PROPFIND":
            guard let data = macMetadataFiles[key] else { return HTTPResponse(status: 404, reason: "Not Found") }
            let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>\(Self.xmlEscape(href))</D:href>
                <D:propstat><D:prop>
                  <D:resourcetype/>
                  <D:getcontentlength>\(data.count)</D:getcontentlength>
                  <D:getlastmodified>\(Self.rfc1123(Date()))</D:getlastmodified>
                </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
              </D:response>
            </D:multistatus>
            """
            return HTTPResponse(status: 207, reason: "Multi-Status", headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
        case "LOCK":
            let token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
            return HTTPResponse(status: 200, reason: "OK", headers: ["Lock-Token": "<\(token)>"])
        case "UNLOCK":
            return HTTPResponse(status: 204, reason: "No Content")
        default:
            return HTTPResponse(status: 404, reason: "Not Found")
        }
    }

    private func isAuthorized(headers: [String: String]) -> Bool {
        guard let auth = headers["authorization"], auth.lowercased().hasPrefix("basic ") else {
            return false
        }
        let b64 = String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        guard let decoded = Data(base64Encoded: b64),
              let pair = String(data: decoded, encoding: .utf8) else {
            return false
        }
        return pair == "\(authUser):\(authPass)"
    }

    static func isMacOSMetadataName(_ name: String) -> Bool {
        name.hasPrefix("._") || name == ".DS_Store" || name == ".TemporaryItems" || name == ".Trashes" || name == ".Spotlight-V100"
    }

    // MARK: - XML & HTTP helpers

    static func davFolderResponse(href: String, modified: Date, quotaQuery: Bool) -> String {
        if quotaQuery {
            // Contourne le bug macOS webdavfs (timeout interne de 90s sur les requêtes PROPFIND quota)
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

    static func iso8601(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(abbreviation: "GMT")
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return df.string(from: date)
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

    static func rfc1123(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(abbreviation: "GMT")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return df.string(from: date)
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

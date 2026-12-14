import Foundation
import IOKit
import IOKit.usb

/// Transport bas niveau USB Bulk IN/OUT via IOKit (sans kext ni libusb externe).
protocol MTPTransport: AnyObject {
    var maxPacketIn: UInt16 { get }
    func open() throws
    func close()
    func reopen() throws
    func writeBulk(_ data: Data, timeoutMs: UInt32) throws
    func writeBulkContainer(header: Data, payload: Data, timeoutMs: UInt32) throws
    func readBulk(maxLength: Int, timeoutMs: UInt32) throws -> Data
    func readBulkInto(_ buffer: UnsafeMutableRawPointer, maxLength: Int, timeoutMs: UInt32) throws -> Int
    func clearStall()
    func mtpClassReset()
    func resetAndDrain()
}

extension MTPTransport {
    var maxPacketIn: UInt16 { 512 }

    func reopen() throws {
        close()
        try open()
    }

    func writeBulkContainer(header: Data, payload: Data, timeoutMs: UInt32) throws {
        var combined = Data(capacity: header.count + payload.count)
        combined.append(header)
        combined.append(payload)
        try writeBulk(combined, timeoutMs: timeoutMs)
    }

    func readBulkInto(_ buffer: UnsafeMutableRawPointer, maxLength: Int, timeoutMs: UInt32) throws -> Int {
        let data = try readBulk(maxLength: maxLength, timeoutMs: timeoutMs)
        let n = min(data.count, maxLength)
        if n > 0 {
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    buffer.copyMemory(from: base, byteCount: n)
                }
            }
        }
        return n
    }

    func mtpClassReset() {}

    func resetAndDrain() {
        clearStall()
    }
}

// MARK: - Helpers UUID IOKit USB

private let kIOUSBDeviceUserClientTypeID_CF = CFUUIDGetConstantUUIDWithBytes(
    nil,
    0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xd4,
    0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61
)!
private let kIOUSBInterfaceUserClientTypeID_CF = CFUUIDGetConstantUUIDWithBytes(
    nil,
    0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xd4,
    0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61
)!
private let kIOCFPlugInInterfaceID_CF = CFUUIDGetConstantUUIDWithBytes(
    nil,
    0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4,
    0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f
)!
private let kIOUSBDeviceInterfaceID320_CF = CFUUIDGetConstantUUIDWithBytes(
    nil,
    0x01, 0xa2, 0xd0, 0xe9, 0x42, 0xf6, 0x4a, 0x87,
    0x8b, 0x8b, 0x77, 0x05, 0x7c, 0x8c, 0xe0, 0xce
)!
private let kIOUSBInterfaceInterfaceID300_CF = CFUUIDGetConstantUUIDWithBytes(
    nil,
    0xbc, 0xea, 0xad, 0xdc, 0x88, 0x4d, 0x4f, 0x27,
    0x83, 0x40, 0x36, 0xd6, 0x9f, 0xab, 0x90, 0xf6
)!

private let kUSBTimeoutReturn: Int32 = Int32(bitPattern: 0xe0004051)

// MARK: - Transport USB IOKit pour un appareil MTP

final class IOKitUSBTransport: MTPTransport {
    let locationID: UInt32
    private var deviceInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface320>?>?
    private var interfaceInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface300>?>?
    private var pipeIn: UInt8 = 0
    private var pipeOut: UInt8 = 0
    private var interfaceNumber: UInt8 = 0
    private(set) var maxPacketIn: UInt16 = 512
    private var maxPacketOut: UInt16 = 512
    private var isOpen = false

    init(locationID: UInt32) {
        self.locationID = locationID
    }

    deinit {
        close()
    }

    func open() throws {
        if isOpen { return }
        let service = try findUSBDeviceService(locationID: locationID)
        defer { IOObjectRelease(service) }

        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(
            service,
            kIOUSBDeviceUserClientTypeID_CF,
            kIOCFPlugInInterfaceID_CF,
            &plugIn,
            &score
        )
        guard kr == KERN_SUCCESS, let plugInInterface = plugIn?.pointee?.pointee else {
            throw MTPError.usbError(kr)
        }
        defer { _ = plugInInterface.Release(plugIn) }

        var devRaw: UnsafeMutableRawPointer?
        let qRes = plugInInterface.QueryInterface(
            plugIn,
            CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID320_CF),
            &devRaw
        )
        guard qRes == S_OK, let devRaw else {
            throw MTPError.usbError(qRes)
        }
        let dev = devRaw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface320>?.self)
        deviceInterface = dev

        guard let devVtable = dev.pointee?.pointee else {
            close()
            throw MTPError.invalidResponse
        }

        // Essayer d'ouvrir le périphérique (ou saisir si occupé)
        var openRes = devVtable.USBDeviceOpenSeize(dev)
        if openRes != KERN_SUCCESS {
            openRes = devVtable.USBDeviceOpen(dev)
        }
        // Même si USBDeviceOpen échoue (interface déjà configurée par macOS), on peut tenter d'ouvrir l'interface MTP
        var req = IOUSBFindInterfaceRequest(
            bInterfaceClass: UInt16(kIOUSBFindInterfaceDontCare),
            bInterfaceSubClass: UInt16(kIOUSBFindInterfaceDontCare),
            bInterfaceProtocol: UInt16(kIOUSBFindInterfaceDontCare),
            bAlternateSetting: UInt16(kIOUSBFindInterfaceDontCare)
        )
        var iter: io_iterator_t = 0
        let iterRes = devVtable.CreateInterfaceIterator(dev, &req, &iter)
        guard iterRes == KERN_SUCCESS else {
            close()
            throw MTPError.usbError(iterRes)
        }
        defer { IOObjectRelease(iter) }

        var foundInterface = false
        while true {
            let usbIf = IOIteratorNext(iter)
            if usbIf == 0 { break }
            defer { IOObjectRelease(usbIf) }

            if try tryClaimMTPInterface(usbIf) {
                foundInterface = true
                break
            }
        }

        guard foundInterface else {
            close()
            throw MTPError.interfaceBusy
        }
        isOpen = true
    }

    private func tryClaimMTPInterface(_ usbIf: io_service_t) throws -> Bool {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(
            usbIf,
            kIOUSBInterfaceUserClientTypeID_CF,
            kIOCFPlugInInterfaceID_CF,
            &plugIn,
            &score
        )
        guard kr == KERN_SUCCESS, let plugInVtable = plugIn?.pointee?.pointee else { return false }
        defer { _ = plugInVtable.Release(plugIn) }

        var intfRaw: UnsafeMutableRawPointer?
        let qRes = plugInVtable.QueryInterface(
            plugIn,
            CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300_CF),
            &intfRaw
        )
        guard qRes == S_OK, let intfRaw else { return false }
        let intf = intfRaw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBInterfaceInterface300>?.self)
        guard let vtable = intf.pointee?.pointee else { return false }

        var cls: UInt8 = 0, sub: UInt8 = 0, proto: UInt8 = 0
        _ = vtable.GetInterfaceClass(intf, &cls)
        _ = vtable.GetInterfaceSubClass(intf, &sub)
        _ = vtable.GetInterfaceProtocol(intf, &proto)

        // Classe Imaging (0x06/0x01/0x01) ou Vendor-Specific Android MTP (0xFF/0xFF/0x00)
        let isImaging = (cls == 0x06 && sub == 0x01 && proto == 0x01)
        let isVendorMTP = (cls == 0xFF && sub == 0xFF && proto == 0x00)
        guard isImaging || isVendorMTP else {
            _ = vtable.Release(intf)
            return false
        }

        var openRes = vtable.USBInterfaceOpenSeize(intf)
        if openRes != KERN_SUCCESS {
            openRes = vtable.USBInterfaceOpen(intf)
        }
        guard openRes == KERN_SUCCESS else {
            _ = vtable.Release(intf)
            throw MTPError.interfaceBusy
        }

        var numEndpoints: UInt8 = 0
        _ = vtable.GetNumEndpoints(intf, &numEndpoints)

        var foundIn: UInt8 = 0
        var foundOut: UInt8 = 0
        var foundMaxIn: UInt16 = 512
        var foundMaxOut: UInt16 = 512

        if numEndpoints > 0 {
            for pipeRef in 1...numEndpoints {
                var dir: UInt8 = 0
                var num: UInt8 = 0
                var ttype: UInt8 = 0
                var maxPkt: UInt16 = 0
                var interval: UInt8 = 0
                if vtable.GetPipeProperties(intf, pipeRef, &dir, &num, &ttype, &maxPkt, &interval) == KERN_SUCCESS {
                    if ttype == UInt8(kUSBBulk) {
                        if dir == UInt8(kUSBIn) && foundIn == 0 {
                            foundIn = pipeRef
                            foundMaxIn = maxPkt > 0 ? maxPkt : 512
                        } else if dir == UInt8(kUSBOut) && foundOut == 0 {
                            foundOut = pipeRef
                            foundMaxOut = maxPkt > 0 ? maxPkt : 512
                        }
                    }
                }
            }
        }

        guard foundIn != 0 && foundOut != 0 else {
            _ = vtable.USBInterfaceClose(intf)
            _ = vtable.Release(intf)
            return false
        }

        var ifNum: UInt8 = 0
        _ = vtable.GetInterfaceNumber(intf, &ifNum)
        self.interfaceInterface = intf
        self.interfaceNumber = ifNum
        self.pipeIn = foundIn
        self.pipeOut = foundOut
        self.maxPacketIn = foundMaxIn
        self.maxPacketOut = foundMaxOut
        return true
    }

    func close() {
        isOpen = false
        if let intf = interfaceInterface, let vtable = intf.pointee?.pointee {
            _ = vtable.USBInterfaceClose(intf)
            _ = vtable.Release(intf)
        }
        interfaceInterface = nil
        if let dev = deviceInterface, let vtable = dev.pointee?.pointee {
            _ = vtable.USBDeviceClose(dev)
            _ = vtable.Release(dev)
        }
        deviceInterface = nil
    }

    func reopen() throws {
        close()
        usleep(200_000) // 200 ms pour laisser le contrôleur USB/Android réinitialiser ses pipes
        try open()
        mtpClassReset()
        usleep(100_000)
        resetAndDrain()
    }

    func writeBulk(_ data: Data, timeoutMs: UInt32 = 30_000) throws {
        guard isOpen, let intf = interfaceInterface, let vtable = intf.pointee?.pointee else {
            throw MTPError.disconnected
        }
        let totalCount = data.count
        let chunkLimit = 262_144 // 256 Ko : 4x moins d'appels IPC IOKit, optimal sur USB 2.0/3.0
        var offset = 0

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while offset < totalCount {
                let len = min(chunkLimit, totalCount - offset)
                let ptr = UnsafeMutableRawPointer(mutating: base.advanced(by: offset))
                let kr = vtable.WritePipeTO(intf, pipeOut, ptr, UInt32(len), timeoutMs, max(timeoutMs, 60_000))
                if kr == kUSBTimeoutReturn { throw MTPError.timeout }
                if kr != KERN_SUCCESS { throw MTPError.usbError(kr) }
                offset += len
            }
        }

        // Envoi d'un seul ZLP à la toute fin du conteneur MTP si la taille totale est un multiple exact du maxPacketSize
        if totalCount > 0 && totalCount % Int(maxPacketOut) == 0 {
            var empty: UInt8 = 0
            _ = vtable.WritePipeTO(intf, pipeOut, &empty, 0, 2000, 2000)
        }
    }

    /// Envoie un conteneur MTP (en-tête 12 octets + charge utile) sans dupliquer les gros fichiers en RAM.
    /// Le premier bloc de 256 Ko combine l'en-tête et le début du payload pour respecter l'alignement USB Bulk (512/1024 octets),
    /// puis le reste est envoyé directement depuis le buffer source par tranches de 256 Ko.
    func writeBulkContainer(header: Data, payload: Data, timeoutMs: UInt32 = 30_000) throws {
        guard isOpen, let intf = interfaceInterface, let vtable = intf.pointee?.pointee else {
            throw MTPError.disconnected
        }
        if payload.isEmpty {
            try writeBulk(header, timeoutMs: timeoutMs)
            return
        }

        let chunkLimit = 262_144 // 256 Ko : multiple exact de 512/1024/16384 o, pipeline USB 2.0 saturé sans surcharger le DMA
        let totalCount = header.count + payload.count
        let firstPayloadCount = min(payload.count, max(0, chunkLimit - header.count))

        var firstChunk = Data(capacity: header.count + firstPayloadCount)
        firstChunk.append(header)
        firstChunk.append(payload.prefix(firstPayloadCount))

        try firstChunk.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let ptr = UnsafeMutableRawPointer(mutating: base)
            let kr = vtable.WritePipeTO(intf, pipeOut, ptr, UInt32(firstChunk.count), timeoutMs, max(timeoutMs, 60_000))
            if kr == kUSBTimeoutReturn { throw MTPError.timeout }
            if kr != KERN_SUCCESS { throw MTPError.usbError(kr) }
        }

        var payloadOffset = firstPayloadCount
        if payloadOffset < payload.count {
            try payload.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                while payloadOffset < payload.count {
                    let len = min(chunkLimit, payload.count - payloadOffset)
                    let ptr = UnsafeMutableRawPointer(mutating: base.advanced(by: payloadOffset))
                    let kr = vtable.WritePipeTO(intf, pipeOut, ptr, UInt32(len), timeoutMs, max(timeoutMs, 60_000))
                    if kr == kUSBTimeoutReturn { throw MTPError.timeout }
                    if kr != KERN_SUCCESS { throw MTPError.usbError(kr) }
                    payloadOffset += len
                }
            }
        }

        if totalCount > 0 && totalCount % Int(maxPacketOut) == 0 {
            var empty: UInt8 = 0
            _ = vtable.WritePipeTO(intf, pipeOut, &empty, 0, 2000, 2000)
        }
    }

    func readBulk(maxLength: Int, timeoutMs: UInt32 = 15_000) throws -> Data {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(1, maxLength), alignment: 64)
        do {
            let received = try readBulkInto(raw, maxLength: maxLength, timeoutMs: timeoutMs)
            return Data(bytesNoCopy: raw, count: received, deallocator: .custom { ptr, _ in ptr.deallocate() })
        } catch {
            raw.deallocate()
            throw error
        }
    }

    /// Lecture USB Bulk IN zéro-initialisation directement dans un tampon fourni par l'appelant.
    func readBulkInto(_ buffer: UnsafeMutableRawPointer, maxLength: Int, timeoutMs: UInt32 = 15_000) throws -> Int {
        guard isOpen, let intf = interfaceInterface, let vtable = intf.pointee?.pointee else {
            throw MTPError.disconnected
        }
        var size = UInt32(maxLength)
        let kr = vtable.ReadPipeTO(intf, pipeIn, buffer, &size, timeoutMs, timeoutMs)
        if kr == kUSBTimeoutReturn { throw MTPError.timeout }
        if kr != KERN_SUCCESS { throw MTPError.usbError(kr) }
        return Int(size)
    }

    func clearStall() {
        guard let intf = interfaceInterface, let vtable = intf.pointee?.pointee else { return }
        _ = vtable.ClearPipeStallBothEnds(intf, pipeIn)
        _ = vtable.ClearPipeStallBothEnds(intf, pipeOut)
    }

    /// Envoie la requête de contrôle USB Still Image / MTP Class-Specific Device Reset (bRequest = 0x66).
    /// Réinitialise la machine d'état MTP côté Android sans déconnecter le périphérique USB.
    func mtpClassReset() {
        guard isOpen, let intf = interfaceInterface, let vtable = intf.pointee?.pointee else { return }
        var req = IOUSBDevRequestTO(
            bmRequestType: 0x21, // Host-to-device | Class | Interface
            bRequest: 0x66,      // PTP/MTP Device Reset
            wValue: 0,
            wIndex: UInt16(interfaceNumber),
            wLength: 0,
            pData: nil,
            wLenDone: 0,
            noDataTimeout: 2_000,
            completionTimeout: 2_000
        )
        _ = vtable.ControlRequestTO(intf, 0, &req)
    }

    /// Réinitialise les pipes Bulk et purge les paquets résiduels en attente dans le FIFO IN de l'appareil.
    func resetAndDrain() {
        clearStall()
        guard isOpen, let intf = interfaceInterface, let vtable = intf.pointee?.pointee else { return }
        var scratch = [UInt8](repeating: 0, count: 65_536)
        for _ in 0..<32 {
            var size = UInt32(scratch.count)
            let kr = scratch.withUnsafeMutableBytes { buf in
                vtable.ReadPipeTO(intf, pipeIn, buf.baseAddress, &size, 80, 80)
            }
            if kr != KERN_SUCCESS || size == 0 { break }
        }
        clearStall()
    }

    private func findUSBDeviceService(locationID: UInt32) throws -> io_service_t {
        guard let matching = IOServiceMatching(kIOUSBDeviceClassName) else {
            throw MTPError.deviceNotFound
        }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else {
            throw MTPError.deviceNotFound
        }
        defer { IOObjectRelease(iter) }
        while true {
            let dev = IOIteratorNext(iter)
            if dev == 0 { break }
            if let loc = IOKitUSBDetector.uint32Property(dev, key: kUSBDevicePropertyLocationID),
               loc == locationID {
                return dev
            }
            IOObjectRelease(dev)
        }
        throw MTPError.deviceNotFound
    }
}

// MARK: - Détecteur USB Hot-Plug IOKit

final class IOKitUSBDetector {
    var onDevicesChanged: (([MTPDeviceDescriptor]) -> Void)?

    private var notifyPort: IONotificationPortRef?
    private var addedIter: io_iterator_t = 0
    private var removedIter: io_iterator_t = 0
    private let queue = DispatchQueue(label: "fr.stephan.mmtp.usb.detector")

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.notifyPort = IONotificationPortCreate(kIOMainPortDefault)
            guard let port = self.notifyPort else { return }
            IONotificationPortSetDispatchQueue(port, self.queue)

            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            let callback: IOServiceMatchingCallback = { refcon, iterator in
                guard let refcon else { return }
                let detector = Unmanaged<IOKitUSBDetector>.fromOpaque(refcon).takeUnretainedValue()
                while true {
                    let obj = IOIteratorNext(iterator)
                    if obj == 0 { break }
                    IOObjectRelease(obj)
                }
                detector.emitScan()
            }

            if let matchAdd = IOServiceMatching(kIOUSBDeviceClassName) {
                IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matchAdd, callback, selfPtr, &self.addedIter)
                while case let obj = IOIteratorNext(self.addedIter), obj != 0 { IOObjectRelease(obj) }
            }
            if let matchRem = IOServiceMatching(kIOUSBDeviceClassName) {
                IOServiceAddMatchingNotification(port, kIOTerminatedNotification, matchRem, callback, selfPtr, &self.removedIter)
                while case let obj = IOIteratorNext(self.removedIter), obj != 0 { IOObjectRelease(obj) }
            }

            self.emitScan()
        }
    }

    func stop() {
        if addedIter != 0 { IOObjectRelease(addedIter); addedIter = 0 }
        if removedIter != 0 { IOObjectRelease(removedIter); removedIter = 0 }
        if let port = notifyPort { IONotificationPortDestroy(port); notifyPort = nil }
    }

    func refreshNow() {
        queue.async { [weak self] in
            self?.emitScan()
        }
    }

    private func emitScan() {
        let list = scanConnectedMTPDevices()
        onDevicesChanged?(list)
    }

    func scanConnectedMTPDevices() -> [MTPDeviceDescriptor] {
        guard let matching = IOServiceMatching(kIOUSBDeviceClassName) else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }

        var results: [MTPDeviceDescriptor] = []
        while true {
            let service = IOIteratorNext(iter)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            guard let vid = Self.uint16Property(service, key: kUSBVendorID),
                  let pid = Self.uint16Property(service, key: kUSBProductID),
                  let loc = Self.uint32Property(service, key: kUSBDevicePropertyLocationID) else {
                continue
            }

            // Ignorer les hubs Apple et périphériques internes Apple (0x05AC)
            if vid == 0x05AC { continue }
            if !hasPotentialMTPInterface(service) { continue }

            let product = Self.stringProperty(service, key: "USB Product Name")
                ?? Self.stringProperty(service, key: "kUSBProductString")
                ?? String(format: "Android MTP (%04X:%04X)", vid, pid)
            let vendor = Self.stringProperty(service, key: "USB Vendor Name")
                ?? Self.stringProperty(service, key: "kUSBVendorString")
                ?? "USB"
            let serial = Self.stringProperty(service, key: "USB Serial Number")
                ?? String(format: "%08X", loc)
            let speed = Self.speedLabel(Self.uint32Property(service, key: "Device Speed") ?? 2)

            results.append(MTPDeviceDescriptor(
                id: String(format: "usb-0x%08x", loc),
                locationID: loc,
                vendorID: vid,
                productID: pid,
                productName: product.trimmingCharacters(in: .whitespacesAndNewlines),
                manufacturer: vendor.trimmingCharacters(in: .whitespacesAndNewlines),
                serialNumber: serial,
                speedLabel: speed
            ))
        }
        return results.sorted { $0.productName.localizedCaseInsensitiveCompare($1.productName) == .orderedAscending }
    }

    private func hasPotentialMTPInterface(_ deviceService: io_service_t) -> Bool {
        var childIter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(deviceService, kIOServicePlane, &childIter) == KERN_SUCCESS else {
            return false
        }
        defer { IOObjectRelease(childIter) }
        while true {
            let child = IOIteratorNext(childIter)
            if child == 0 { break }
            defer { IOObjectRelease(child) }
            let cls = Self.uint32Property(child, key: kUSBInterfaceClass) ?? 0
            let sub = Self.uint32Property(child, key: kUSBInterfaceSubClass) ?? 0
            let proto = Self.uint32Property(child, key: kUSBInterfaceProtocol) ?? 0
            let name = Self.stringProperty(child, key: "kUSBString") ?? Self.stringProperty(child, key: "USB Interface Name") ?? ""
            if cls == 0x06 && sub == 0x01 && proto == 0x01 { return true }
            if cls == 0xFF && sub == 0xFF && proto == 0x00 { return true }
            if name.localizedCaseInsensitiveContains("MTP") { return true }
        }
        return false
    }

    static func stringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cf as? String
    }

    static func uint32Property(_ entry: io_registry_entry_t, key: String) -> UInt32? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        if let n = cf as? NSNumber { return n.uint32Value }
        return nil
    }

    static func uint16Property(_ entry: io_registry_entry_t, key: String) -> UInt16? {
        uint32Property(entry, key: key).map { UInt16(truncatingIfNeeded: $0) }
    }

    private static func speedLabel(_ code: UInt32) -> String {
        switch code {
        case 0: return "USB 1.0"
        case 1: return "USB 1.1"
        case 2: return "USB 2.0"
        case 3: return "USB 3.0"
        case 4, 5: return "USB 3.2"
        default: return "USB"
        }
    }
}

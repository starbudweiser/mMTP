import AppKit
import Foundation
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var theme: AppTheme = .dark
    var presence: AppPresence = .both
    var language: AppLanguage = .system
    var launchAtLogin: Bool = false
    var autoMountGlobal: Bool = true
    var openFinderGlobal: Bool = true
    var ejectOnQuit: Bool = true
    var useFixedPort: Bool = false
    var fixedPort: UInt16 = 49152
}

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published var settings: AppSettings {
        didSet {
            saveSettings()
            applySettings(oldValue: oldValue)
        }
    }
    @Published var devices: [MTPDeviceState] = []
    @Published var selectedDeviceID: String?
    @Published var activities: [ActivityEntry] = []
    @Published var bridgeRunning: Bool = false
    @Published var bridgePort: UInt16 = 0
    @Published var throughputMBps: Double = 0
    @Published var languageRevision: Int = 0
    @Published var showLogsSheet: Bool = false

    var onStatusChanged: (() -> Void)?

    private let detector = IOKitUSBDetector()
    private let webdav = WebDAVServer()
    private var clients: [String: MTPClientProtocol] = [:]
    private var devicePrefs: [String: DeviceBehaviorPrefs] = [:]
    private let hiddenLock = NSLock()
    private nonisolated(unsafe) var showHiddenByDevice: [String: Bool] = [:]
    private let activityLock = NSLock()
    private nonisolated(unsafe) var pendingActivities: [(ActivityEntry.Kind, String, String)] = []
    private nonisolated(unsafe) var pendingBytes: UInt64 = 0
    private nonisolated(unsafe) var activityFlushScheduled = false
    private var lastThroughputTime: CFAbsoluteTime = 0
    private var updateTimer: Timer?
    private var demoMode = false

    var selectedDevice: MTPDeviceState? {
        if let id = selectedDeviceID, let found = devices.first(where: { $0.id == id }) {
            return found
        }
        return devices.first
    }

    var totalMountedCount: Int {
        devices.reduce(0) { $0 + $1.mountedCount }
    }

    var isTransferBusy: Bool {
        webdav.isTransferring || devices.contains { dev in
            dev.volumes.contains { $0.status == .mounting || $0.status == .ejecting }
        }
    }

    private init() {
        let loaded = Self.loadSettings()
        self.settings = loaded
        self.devicePrefs = Self.loadDevicePrefs()
        L.overrideLanguage = loaded.language
    }

    func start(demo: Bool = false) {
        demoMode = demo
        settings.theme.apply()
        startBridge()

        if demo {
            populateDemoData()
            return
        }

        detector.onDevicesChanged = { [weak self] descriptors in
            Task { @MainActor [weak self] in
                self?.reconcileDevices(descriptors)
            }
        }
        detector.start()

        updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                Updater.shared.tick(busy: self.isTransferBusy)
            }
        }
        Updater.shared.tick(busy: isTransferBusy)
    }

    func shutdown() {
        updateTimer?.invalidate()
        detector.stop()
        if settings.ejectOnQuit && !demoMode {
            let mounted = devices.flatMap(\.volumes).compactMap(\.status.mountURL)
            for url in mounted {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
                p.arguments = ["unmount", "force", url.path]
                try? p.run()
                p.waitUntilExit()
            }
        }
        for (_, client) in clients {
            client.closeSession()
        }
        clients.removeAll()
        webdav.stop()
    }

    // MARK: - Pont WebDAV

    func startBridge() {
        webdav.onActivity = { [weak self] kind, name, detail, bytes in
            guard let self else { return }
            let shouldSchedule: Bool = self.activityLock.withLock {
                self.pendingActivities.append((kind, name, detail))
                if self.pendingActivities.count > 40 {
                    self.pendingActivities.removeFirst(self.pendingActivities.count - 40)
                }
                if bytes > 0 {
                    self.pendingBytes &+= UInt64(bytes)
                }
                if self.activityFlushScheduled { return false }
                self.activityFlushScheduled = true
                return true
            }
            if shouldSchedule {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.flushPendingActivity()
                }
            }
        }
        do {
            let preferred: UInt16? = settings.useFixedPort ? settings.fixedPort : nil
            let port = try webdav.start(preferredPort: preferred)
            bridgePort = port
            bridgeRunning = true
            pushActivity(kind: .usb, name: "127.0.0.1:\(port)", detail: L.t("bar.bridge"))
        } catch {
            bridgeRunning = false
            bridgePort = 0
            pushActivity(kind: .error, name: "WebDAV", detail: error.localizedDescription)
        }
        onStatusChanged?()
    }

    func stopBridge() {
        Task {
            await ejectAll()
            webdav.stop()
            bridgeRunning = false
            bridgePort = 0
            onStatusChanged?()
        }
    }

    func restartBridge() {
        Task {
            await ejectAll()
            webdav.stop()
            startBridge()
            refreshUSB()
        }
    }

    // MARK: - Détection & Connexion MTP

    func refreshUSB() {
        if demoMode { return }
        detector.refreshNow()
    }

    func retryDevice(_ deviceID: String) {
        guard let dev = devices.first(where: { $0.id == deviceID }) else { return }
        clients[deviceID]?.closeSession()
        clients.removeValue(forKey: deviceID)
        connectMTP(descriptor: dev.descriptor)
    }

    private func reconcileDevices(_ descriptors: [MTPDeviceDescriptor]) {
        let newIDs = Set(descriptors.map(\.id))

        // Retirer les appareils débranchés et éjecter proprement leurs volumes
        for existing in devices where !newIDs.contains(existing.id) {
            let mountedURLs = existing.volumes.compactMap(\.status.mountURL)
            for vol in existing.volumes {
                webdav.unregisterShare(slug: vol.webdavPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
            clients[existing.id]?.closeSession()
            clients.removeValue(forKey: existing.id)
            pushActivity(kind: .usb, name: existing.descriptor.productName, detail: L.t("log.eject"))
            for url in mountedURLs {
                Task { try? await FinderMounter.eject(mountURL: url, force: true) }
            }
        }

        devices.removeAll { !newIDs.contains($0.id) }

        // Ajouter les nouveaux appareils
        for desc in descriptors where !devices.contains(where: { $0.id == desc.id }) {
            let prefs = devicePrefs[desc.prefsKey] ?? devicePrefs[desc.id] ?? DeviceBehaviorPrefs(
                autoMount: settings.autoMountGlobal,
                openFinderOnMount: settings.openFinderGlobal,
                showHiddenFiles: false
            )
            devices.append(MTPDeviceState(
                descriptor: desc,
                connectionState: .ready,
                volumes: [],
                behavior: prefs
            ))
            if selectedDeviceID == nil { selectedDeviceID = desc.id }
            pushActivity(kind: .usb, name: desc.productName, detail: desc.speedLabel)
            connectMTP(descriptor: desc)
        }

        if let sel = selectedDeviceID, !devices.contains(where: { $0.id == sel }) {
            selectedDeviceID = devices.first?.id
        }
        onStatusChanged?()
    }

    private func connectMTP(descriptor: MTPDeviceDescriptor) {
        let devID = descriptor.id
        Task.detached(priority: .userInitiated) {
            let transport = IOKitUSBTransport(locationID: descriptor.locationID)
            let client = MTPClient(transport: transport)
            do {
                try client.openSession()
                let storages = try client.listStorages()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.clients[devID] = client
                    guard let idx = self.devices.firstIndex(where: { $0.id == devID }) else { return }
                    if storages.isEmpty {
                        self.devices[idx].connectionState = .authRequired
                        self.devices[idx].volumes = []
                    } else {
                        self.devices[idx].connectionState = .ready
                        self.devices[idx].volumes = storages.enumerated().map { offset, st in
                            let slug = storages.count == 1
                                ? descriptor.slug
                                : "\(descriptor.slug)-\(offset + 1)"
                            return MTPVolumeState(
                                id: "\(devID)/\(st.storageID)",
                                deviceID: devID,
                                storage: st,
                                webdavPath: "/\(slug)",
                                status: .available
                            )
                        }
                        if self.devices[idx].behavior.autoMount && self.bridgeRunning {
                            Task { await self.mountAll(for: devID) }
                        }
                    }
                    self.onStatusChanged?()
                }
            } catch let mtpErr as MTPError {
                await MainActor.run { [weak self] in
                    guard let self, let idx = self.devices.firstIndex(where: { $0.id == devID }) else { return }
                    if mtpErr == .interfaceBusy {
                        self.devices[idx].connectionState = .busy(mtpErr.localizedDescription)
                    } else {
                        self.devices[idx].connectionState = .authRequired
                    }
                    self.pushActivity(kind: .error, name: descriptor.productName, detail: mtpErr.localizedDescription)
                    self.onStatusChanged?()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, let idx = self.devices.firstIndex(where: { $0.id == devID }) else { return }
                    self.devices[idx].connectionState = .authRequired
                    self.pushActivity(kind: .error, name: descriptor.productName, detail: error.localizedDescription)
                    self.onStatusChanged?()
                }
            }
        }
    }

    // MARK: - Montage / Éjection Finder

    func mountVolume(deviceID: String, volumeID: String) async {
        guard let dIdx = devices.firstIndex(where: { $0.id == deviceID }),
              let vIdx = devices[dIdx].volumes.firstIndex(where: { $0.id == volumeID }) else { return }
        if devices[dIdx].volumes[vIdx].status.isMounted { return }

        if demoMode {
            let name = String(devices[dIdx].volumes[vIdx].webdavPath.dropFirst())
            devices[dIdx].volumes[vIdx].status = .mounted(URL(fileURLWithPath: "/Volumes/\(name)"))
            pushActivity(kind: .mount, name: "/Volumes/\(name) (NetFS)", detail: L.t("state.mounted"))
            onStatusChanged?()
            return
        }

        if !bridgeRunning { startBridge() }
        guard let client = clients[deviceID] else { return }

        let vol = devices[dIdx].volumes[vIdx]
        let slug = vol.webdavPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let devName = devices[dIdx].descriptor.productName
        let mountLabel = devices[dIdx].volumes.count > 1 ? "\(devName) — \(vol.storage.displayName)" : devName

        devices[dIdx].volumes[vIdx].status = .mounting
        onStatusChanged?()

        hiddenLock.withLock {
            showHiddenByDevice[deviceID] = devices[dIdx].behavior.showHiddenFiles
        }

        let share = WebDAVMountedShare(
            slug: slug,
            storageID: vol.storage.storageID,
            displayName: mountLabel,
            client: client,
            showHiddenFiles: { [weak self] in
                guard let self else { return false }
                self.hiddenLock.lock()
                defer { self.hiddenLock.unlock() }
                return self.showHiddenByDevice[deviceID] ?? false
            },
            storageInfo: { vol.storage }
        )
        webdav.registerShare(share)

        guard let url = webdav.shareURL(for: slug) else {
            devices[dIdx].volumes[vIdx].status = .error("WebDAV")
            return
        }

        do {
            let mountPoint = try await FinderMounter.mount(
                webdavURL: url,
                volumeName: mountLabel,
                user: webdav.authUser,
                password: webdav.authPass
            )
            if let di = devices.firstIndex(where: { $0.id == deviceID }),
               let vi = devices[di].volumes.firstIndex(where: { $0.id == volumeID }) {
                devices[di].volumes[vi].status = .mounted(mountPoint)
                pushActivity(kind: .mount, name: "\(mountPoint.path) (NetFS)", detail: L.t("state.mounted"))
                if devices[di].behavior.openFinderOnMount {
                    FinderMounter.openInFinder(mountPoint)
                }
            }
        } catch {
            webdav.unregisterShare(slug: slug)
            if let di = devices.firstIndex(where: { $0.id == deviceID }),
               let vi = devices[di].volumes.firstIndex(where: { $0.id == volumeID }) {
                devices[di].volumes[vi].status = .error(error.localizedDescription)
                pushActivity(kind: .error, name: mountLabel, detail: error.localizedDescription)
            }
        }
        onStatusChanged?()
    }

    func ejectVolume(deviceID: String, volumeID: String) async {
        guard let dIdx = devices.firstIndex(where: { $0.id == deviceID }),
              let vIdx = devices[dIdx].volumes.firstIndex(where: { $0.id == volumeID }),
              let mountURL = devices[dIdx].volumes[vIdx].status.mountURL else { return }

        if demoMode {
            devices[dIdx].volumes[vIdx].status = .available
            pushActivity(kind: .eject, name: mountURL.path, detail: L.t("log.eject"))
            onStatusChanged?()
            return
        }

        let slug = devices[dIdx].volumes[vIdx].webdavPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        devices[dIdx].volumes[vIdx].status = .ejecting
        onStatusChanged?()

        do {
            try await FinderMounter.eject(mountURL: mountURL)
            webdav.unregisterShare(slug: slug)
            if let di = devices.firstIndex(where: { $0.id == deviceID }),
               let vi = devices[di].volumes.firstIndex(where: { $0.id == volumeID }) {
                devices[di].volumes[vi].status = .available
                pushActivity(kind: .eject, name: mountURL.path, detail: L.t("log.eject"))
            }
        } catch {
            if let di = devices.firstIndex(where: { $0.id == deviceID }),
               let vi = devices[di].volumes.firstIndex(where: { $0.id == volumeID }) {
                devices[di].volumes[vi].status = .error(error.localizedDescription)
                pushActivity(kind: .error, name: mountURL.lastPathComponent, detail: error.localizedDescription)
            }
        }
        onStatusChanged?()
    }

    func mountAll(for deviceID: String? = nil) async {
        let targets = deviceID.map { id in devices.filter { $0.id == id } } ?? devices
        for dev in targets {
            for vol in dev.volumes where !vol.status.isMounted {
                await mountVolume(deviceID: dev.id, volumeID: vol.id)
            }
        }
    }

    func ejectAll(for deviceID: String? = nil) async {
        let targets = deviceID.map { id in devices.filter { $0.id == id } } ?? devices
        for dev in targets {
            for vol in dev.volumes where vol.status.isMounted {
                await ejectVolume(deviceID: dev.id, volumeID: vol.id)
            }
        }
    }

    func openFirstMountedInFinder(for deviceID: String? = nil) {
        let targets = deviceID.map { id in devices.filter { $0.id == id } } ?? devices
        for dev in targets {
            if let url = dev.volumes.compactMap(\.status.mountURL).first {
                FinderMounter.openInFinder(url)
                return
            }
        }
    }

    func updateBehavior(for deviceID: String, _ mutate: (inout DeviceBehaviorPrefs) -> Void) {
        guard let idx = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        mutate(&devices[idx].behavior)
        hiddenLock.withLock {
            showHiddenByDevice[deviceID] = devices[idx].behavior.showHiddenFiles
        }
        devicePrefs[devices[idx].descriptor.prefsKey] = devices[idx].behavior
        saveDevicePrefs()
    }

    private func flushPendingActivity() {
        let (batch, bytes): ([(ActivityEntry.Kind, String, String)], UInt64) = activityLock.withLock {
            let b = pendingActivities
            let n = pendingBytes
            pendingActivities.removeAll(keepingCapacity: true)
            pendingBytes = 0
            activityFlushScheduled = false
            return (b, n)
        }
        guard !batch.isEmpty || bytes > 0 else { return }
        if !batch.isEmpty {
            let entries = batch.reversed().map { ActivityEntry(kind: $0.0, name: $0.1, detail: $0.2) }
            activities.insert(contentsOf: entries, at: 0)
            if activities.count > 40 { activities.removeLast(activities.count - 40) }
        }
        if bytes > 0 {
            let now = CFAbsoluteTimeGetCurrent()
            let dt = lastThroughputTime > 0 ? max(0.12, min(now - lastThroughputTime, 2.0)) : 0.12
            lastThroughputTime = now
            let instant = Double(bytes) / dt / (1024.0 * 1024.0)
            throughputMBps = throughputMBps > 0 ? (throughputMBps * 0.4 + instant * 0.6) : instant
        }
    }

    private func pushActivity(kind: ActivityEntry.Kind, name: String, detail: String) {
        activities.insert(ActivityEntry(kind: kind, name: name, detail: detail), at: 0)
        if activities.count > 40 { activities.removeLast(activities.count - 40) }
    }

    // MARK: - Persistance

    private func applySettings(oldValue: AppSettings) {
        if oldValue.theme != settings.theme {
            settings.theme.apply()
        }
        if oldValue.language != settings.language {
            L.overrideLanguage = settings.language
            languageRevision += 1
        }
        if oldValue.launchAtLogin != settings.launchAtLogin {
            if !Paths.isDev {
                if settings.launchAtLogin {
                    try? SMAppService.mainApp.register()
                } else {
                    try? SMAppService.mainApp.unregister()
                }
            }
        }
        if oldValue.presence != settings.presence {
            onStatusChanged?()
        }
    }

    private static func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: Paths.preferencesURL),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: Paths.preferencesURL, options: .atomic)
        }
    }

    private static func loadDevicePrefs() -> [String: DeviceBehaviorPrefs] {
        guard let data = try? Data(contentsOf: Paths.devicePrefsURL),
              let decoded = try? JSONDecoder().decode([String: DeviceBehaviorPrefs].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveDevicePrefs() {
        if let data = try? JSONEncoder().encode(devicePrefs) {
            try? data.write(to: Paths.devicePrefsURL, options: .atomic)
        }
    }

    // MARK: - Mode démo (captures et vérification visuelle)

    private func populateDemoData() {
        let huion = MTPDeviceDescriptor(
            id: "demo-huion-x50",
            locationID: 0x1420_0000,
            vendorID: 0x256C,
            productID: 0x006D,
            productName: "Huion X50",
            manufacturer: "Huion",
            serialNumber: "HX50-2026-01",
            speedLabel: "USB 3.2 Gen 1"
        )
        let pixel = MTPDeviceDescriptor(
            id: "demo-pixel-9",
            locationID: 0x1430_0000,
            vendorID: 0x18D1,
            productID: 0x4EE1,
            productName: "Pixel 9 Pro",
            manufacturer: "Google",
            serialNumber: "P9P-2026-02",
            speedLabel: "USB 3.2"
        )
        let gb: UInt64 = 1_000_000_000
        let internalStorage = MTPStorageInfo(
            storageID: 0x0001_0001,
            storageType: 3,
            filesystemType: 2,
            accessCapability: 0,
            maxCapacity: 256 * gb,
            freeSpaceInBytes: 144 * gb,
            description: L.t("demo.internal"),
            volumeLabel: "Huion X50"
        )
        let sdStorage = MTPStorageInfo(
            storageID: 0x0002_0001,
            storageType: 4,
            filesystemType: 2,
            accessCapability: 0,
            maxCapacity: 128 * gb,
            freeSpaceInBytes: 66 * gb,
            description: L.t("demo.sd"),
            volumeLabel: "SDCard"
        )
        let pixelStorage = MTPStorageInfo(
            storageID: 0x0001_0001,
            storageType: 3,
            filesystemType: 2,
            accessCapability: 0,
            maxCapacity: 256 * gb,
            freeSpaceInBytes: 180 * gb,
            description: L.t("demo.internal"),
            volumeLabel: "Pixel 9 Pro"
        )

        devices = [
            MTPDeviceState(
                descriptor: huion,
                connectionState: .ready,
                volumes: [
                    MTPVolumeState(id: "demo-huion-x50/1", deviceID: huion.id, storage: internalStorage, webdavPath: "/huion-x50-1", status: .mounted(URL(fileURLWithPath: "/Volumes/huion-x50-1"))),
                    MTPVolumeState(id: "demo-huion-x50/2", deviceID: huion.id, storage: sdStorage, webdavPath: "/huion-x50-2", status: .available)
                ],
                behavior: DeviceBehaviorPrefs(autoMount: true, openFinderOnMount: true, showHiddenFiles: false)
            ),
            MTPDeviceState(
                descriptor: pixel,
                connectionState: .ready,
                volumes: [
                    MTPVolumeState(id: "demo-pixel-9/1", deviceID: pixel.id, storage: pixelStorage, webdavPath: "/pixel-9-pro", status: .available)
                ],
                behavior: DeviceBehaviorPrefs(autoMount: false, openFinderOnMount: true, showHiddenFiles: false)
            )
        ]
        selectedDeviceID = huion.id
        throughputMBps = 48
        activities = [
            ActivityEntry(kind: .read, name: "Croquis_chapitre_4.CLIP", detail: ByteFormatter.format(24_600_000)),
            ActivityEntry(kind: .write, name: "Palette_aquarelle.PNG", detail: ByteFormatter.format(3_200_000)),
            ActivityEntry(kind: .mount, name: "/Volumes/huion-x50-1 (NetFS)", detail: L.t("state.mounted")),
            ActivityEntry(kind: .usb, name: "Huion X50", detail: "MTP 1.1")
        ]
        onStatusChanged?()
    }
}

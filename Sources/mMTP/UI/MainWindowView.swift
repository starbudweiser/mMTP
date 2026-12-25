import AppKit
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var store: AppStore
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 8) {
                sidebar
                    .frame(width: 276)
                mainArea
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(Theme.chat)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 960, minHeight: 600)
        .id(store.languageRevision)
    }

    // MARK: - Barre supérieure compacte (alignée avec les boutons de fenêtre)

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(branded: "mMTP")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.text)
                .padding(.leading, 84)

            Spacer()

            HStack(spacing: 8) {
                Circle()
                    .fill(store.bridgeRunning ? Theme.green : Theme.orange)
                    .frame(width: 8, height: 8)

                if store.bridgeRunning && store.bridgePort > 0 {
                    Text(L.t("bar.bridge"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Text("127.0.0.1:\(String(store.bridgePort))")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                } else {
                    Text(L.t("bar.waiting"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }

                Button(L.t("bar.refresh")) {
                    store.refreshUSB()
                }
                .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 26))

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 26))
                .help(L.t("bar.settings"))
            }
        }
        .padding(.trailing, 14)
        .frame(height: 36)
    }

    // MARK: - Barre latérale

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Appareils USB
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(L.t("side.devices"))
                if store.devices.isEmpty {
                    Text(L.t("side.empty"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Theme.sep, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        )
                } else {
                    VStack(spacing: 4) {
                        ForEach(store.devices) { dev in
                            deviceRow(dev)
                        }
                    }
                }
            }

            // Actions rapides (grille symétrique 2x2)
            if !store.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader(L.t("side.quick"))
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        Button(L.t("side.mount_all")) {
                            Task { await store.mountAll() }
                        }
                        .buttonStyle(QuickGridButtonStyle(prominent: true))

                        Button(L.t("side.eject_all")) {
                            Task { await store.ejectAll() }
                        }
                        .buttonStyle(QuickGridButtonStyle(prominent: false))

                        Button(L.t("side.open_finder")) {
                            store.openFirstMountedInFinder()
                        }
                        .buttonStyle(QuickGridButtonStyle(prominent: false))

                        Button(L.t("side.logs")) {
                            store.showLogsSheet.toggle()
                        }
                        .buttonStyle(QuickGridButtonStyle(prominent: false))
                    }
                }
            }

            Spacer(minLength: 4)

            // Encart pont local centré
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.bridgeRunning ? Theme.green : Theme.orange)
                        .frame(width: 8, height: 8)
                    Text(L.t("side.bridge_title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }

                if store.bridgeRunning && store.bridgePort > 0 {
                    Text(verbatim: "http://127.0.0.1:\(String(store.bridgePort))")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accentText)
                        .lineLimit(1)
                } else {
                    Text(L.t("side.bridge_stopped"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.orange)
                        .lineLimit(1)
                }

                Text(bridgeSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if store.bridgeRunning {
                        Button(L.t("side.restart")) { store.restartBridge() }
                            .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 26))
                        Button(L.t("side.stop")) { store.stopBridge() }
                            .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 26))
                    } else {
                        Button(L.t("side.start")) { store.startBridge() }
                            .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 26))
                    }
                }
                .padding(.top, 3)
            }
            .frame(maxWidth: .infinity)
            .padding(12)
            .matSurface(radius: 11, fill: Theme.solid2)
        }
        .padding(12)
        .matSurface(radius: 12, fill: Theme.solid)
    }

    private var bridgeSubtitle: String {
        if !store.bridgeRunning { return L.t("side.bridge_stopped") }
        let count = store.totalMountedCount
        if count == 0 { return L.t("side.bridge_idle") }
        return count == 1 ? L.t("side.bridge_sub", count) : L.t("side.bridge_sub_many", count)
    }

    private func deviceRow(_ dev: MTPDeviceState) -> some View {
        let isSelected = store.selectedDevice?.id == dev.id
        return Button {
            store.selectedDeviceID = dev.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    Text(dev.descriptor.monogram)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.fill))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(dev.descriptor.productName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .socleRowName(dev.descriptor.productName)
                        Text("\(dev.descriptor.manufacturer) · \(dev.descriptor.speedLabel)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                HStack {
                    Text(dev.volumes.count == 1 ? L.t("side.volumes_one") : L.t("side.volumes_many", dev.volumes.count))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    deviceStatusPill(dev)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Theme.fillSelected : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func deviceStatusPill(_ dev: MTPDeviceState) -> some View {
        if dev.mountedCount > 0 {
            StatusPill(text: L.t("state.mounted"), style: .ok)
        } else if dev.connectionState == .authRequired {
            StatusPill(text: L.t("state.auth_required"), style: .warn)
        } else if case .busy = dev.connectionState {
            StatusPill(text: L.t("state.error"), style: .danger)
        } else {
            StatusPill(text: L.t("state.available"), style: .warn)
        }
    }

    // MARK: - Zone principale

    @ViewBuilder
    private var mainArea: some View {
        if let device = store.selectedDevice {
            deviceDetailView(device)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .matSurface(radius: 12, fill: Theme.win)
        } else {
            emptyStateView
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .matSurface(radius: 12, fill: Theme.win)
        }
    }

    private func deviceDetailView(_ dev: MTPDeviceState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // En-tête appareil
            HStack(spacing: 14) {
                Text(dev.descriptor.monogram)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(dev.descriptor.productName)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if dev.mountedCount > 0 {
                            StatusPill(text: L.t("state.mounted_finder"), style: .ok)
                        } else if dev.connectionState == .authRequired {
                            StatusPill(text: L.t("state.auth_required"), style: .warn)
                        }
                        StatusPill(text: "MTP 1.1", style: .muted)
                    }
                    Text("\(dev.descriptor.manufacturer) · \(dev.descriptor.speedLabel) · ID \(dev.descriptor.hexIDs) · \(L.t("main.no_adb"))")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if dev.mountedCount > 0 {
                        Button(L.t("main.open_finder")) {
                            store.openFirstMountedInFinder(for: dev.id)
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 32))

                        Button(L.t("main.eject")) {
                            Task { await store.ejectAll(for: dev.id) }
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 32))
                    } else if dev.connectionState == .ready && !dev.volumes.isEmpty {
                        Button(L.t("main.mount_finder")) {
                            Task { await store.mountAll(for: dev.id) }
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 32))
                    } else {
                        Button(L.t("main.retry")) {
                            store.retryDevice(dev.id)
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 32))
                    }
                }
            }
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.sep).frame(height: 0.5) }

            // Alerte si autorisation requise ou interface occupée
            if dev.connectionState != .ready {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.t("main.auth_title"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.orange)
                            .lineLimit(1)
                        Text(dev.connectionState == .authRequired ? L.t("main.auth_body") : L.t("err.usb_claim"))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(L.t("main.retry")) { store.retryDevice(dev.id) }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 28))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.orangeBg))
            }

            // Volumes de l'appareil
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(L.t("main.volumes"))
                if dev.volumes.isEmpty {
                    Text(L.t("main.no_storage"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .matSurface(radius: 11, fill: Theme.solid)
                } else {
                    let cols = dev.volumes.count == 1
                        ? [GridItem(.flexible())]
                        : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        ForEach(dev.volumes) { vol in
                            volumeCard(device: dev, volume: vol)
                        }
                    }
                }
            }

            // Bas : Comportement + Activité WebDAV
            HStack(spacing: 10) {
                behaviorCard(dev)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                activityCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)

            // Pied de fenêtre
            HStack {
                Text(L.t("main.footer_counts", store.devices.count, store.totalMountedCount))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(L.t("main.footer_free", ByteFormatter.format(dev.totalFreeBytes), dev.descriptor.productName))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.top, 6)
            .overlay(alignment: .top) { Rectangle().fill(Theme.sep).frame(height: 0.5) }
        }
    }

    private func volumeCard(device: MTPDeviceState, volume: MTPVolumeState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(volume.storage.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .socleRowName(volume.storage.displayName)
                Spacer()
                volumeStatusPill(volume.status)
            }

            if let url = volume.status.mountURL {
                Text(url.path)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.accentText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if case .error(let errMsg) = volume.status {
                Text(errMsg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(errMsg)
            } else {
                Text("127.0.0.1:\(String(store.bridgePort))\(volume.webdavPath)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack {
                Text(L.t("main.space_used", ByteFormatter.format(volume.storage.usedBytes), ByteFormatter.format(volume.storage.maxCapacity)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(L.t("main.space_free", ByteFormatter.format(volume.storage.freeSpaceInBytes)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fill)
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(4, geo.size.width * volume.storage.usedRatio))
                }
            }
            .frame(height: 6)

            HStack(spacing: 8) {
                switch volume.status {
                case .mounted(let url):
                    Button(L.t("main.open_finder")) {
                        FinderMounter.openInFinder(url)
                    }
                    .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 28))
                    .fixedSize(horizontal: true, vertical: false)

                    Button(L.t("main.eject")) {
                        Task { await store.ejectVolume(deviceID: device.id, volumeID: volume.id) }
                    }
                    .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 28))
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 0)

                case .mounting, .ejecting:
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 28)

                case .available, .error:
                    Button(L.t("main.mount_finder")) {
                        Task { await store.mountVolume(deviceID: device.id, volumeID: volume.id) }
                    }
                    .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 28))
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .matSurface(radius: 11, fill: Theme.solid)
    }

    @ViewBuilder
    private func volumeStatusPill(_ status: VolumeMountStatus) -> some View {
        switch status {
        case .mounted: StatusPill(text: L.t("state.mounted"), style: .ok)
        case .mounting: StatusPill(text: L.t("state.mounting"), style: .warn)
        case .ejecting: StatusPill(text: L.t("state.ejecting"), style: .warn)
        case .available: StatusPill(text: L.t("state.not_mounted"), style: .muted)
        case .error: StatusPill(text: L.t("state.error"), style: .danger)
        }
    }

    private func behaviorCard(_ dev: MTPDeviceState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L.t("main.behavior", dev.descriptor.productName))

            optionRow(
                title: L.t("main.auto_mount"),
                subtitle: L.t("main.auto_mount_sub"),
                isOn: Binding(
                    get: { dev.behavior.autoMount },
                    set: { val in store.updateBehavior(for: dev.id) { $0.autoMount = val } }
                )
            )
            Divider().overlay(Theme.sep)
            optionRow(
                title: L.t("main.auto_finder"),
                subtitle: L.t("main.auto_finder_sub"),
                isOn: Binding(
                    get: { dev.behavior.openFinderOnMount },
                    set: { val in store.updateBehavior(for: dev.id) { $0.openFinderOnMount = val } }
                )
            )
            Divider().overlay(Theme.sep)
            optionRow(
                title: L.t("main.show_hidden"),
                subtitle: L.t("main.show_hidden_sub"),
                isOn: Binding(
                    get: { dev.behavior.showHiddenFiles },
                    set: { val in store.updateBehavior(for: dev.id) { $0.showHiddenFiles = val } }
                )
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .matSurface(radius: 11, fill: Theme.solid)
    }

    private func optionRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            MatToggle(isOn: isOn)
        }
        .padding(.vertical, 4)
    }

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let speedSuffix = store.throughputMBps > 0 ? " · " + L.t("main.speed", Int(store.throughputMBps)) : ""
                sectionHeader(L.t("main.activity") + speedSuffix)
                Spacer()
            }

            if store.activities.isEmpty {
                Text(L.t("main.activity_empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(store.activities.prefix(6)) { entry in
                            HStack(spacing: 8) {
                                activityBadge(entry.kind)
                                    .frame(minWidth: 68, alignment: .leading)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(entry.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(entry.name)
                                Spacer(minLength: 4)
                                Text(entry.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .matSurface(radius: 11, fill: Theme.solid)
    }

    @ViewBuilder
    private func activityBadge(_ kind: ActivityEntry.Kind) -> some View {
        switch kind {
        case .read: StatusPill(text: L.t("log.read"), style: .muted)
        case .write: StatusPill(text: L.t("log.write"), style: .ok)
        case .mount: StatusPill(text: L.t("log.mount"), style: .ok)
        case .eject: StatusPill(text: L.t("log.eject"), style: .muted)
        case .usb: StatusPill(text: L.t("log.usb"), style: .muted)
        case .error: StatusPill(text: L.t("log.error"), style: .danger)
        }
    }

    // MARK: - État vide (aucun retour à la ligne inutile)

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()

            Image(nsImage: Theme.appIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))

            Text(branded: L.t("empty.title"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)

            Text(L.t("empty.desc"))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)

            VStack(alignment: .leading, spacing: 9) {
                stepRow(1, L.t("empty.step1"))
                stepRow(2, L.t("empty.step2"))
                stepRow(3, L.t("empty.step3"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 560, alignment: .leading)
            .matSurface(radius: 12, fill: Theme.solid)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stepRow(_ num: Int, _ text: String) -> some View {
        HStack(spacing: 10) {
            Text("\(num)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.text)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.fillSelected))
            Text(branded: text)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.35)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
    }
}

// MARK: - Composants réutilisables Flat Mat

struct StatusPill: View {
    enum Style { case ok, warn, muted, danger }
    let text: String
    let style: Style

    var body: some View {
        let (bg, fg): (Color, Color) = switch style {
        case .ok: (Theme.greenBg, Theme.green)
        case .warn: (Theme.orangeBg, Theme.orange)
        case .muted: (Theme.fill, Theme.textSecondary)
        case .danger: (Theme.redBg, Theme.red)
        }
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: 21)
            .background(Capsule().fill(bg))
    }
}

struct QuickGridButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Theme.onAccent : Theme.text)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(Capsule().fill(prominent ? Theme.accent : (configuration.isPressed ? Theme.fillSelected : Theme.fill)))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct MatToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Theme.switchOn : Theme.fillSelected)
                    .frame(width: 38, height: 22)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
    }
}

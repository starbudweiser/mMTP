import AppKit
import SwiftUI

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general, mount, webdav, updates
        var id: String { rawValue }
    }

    @ObservedObject var store: AppStore
    @ObservedObject var updater = Updater.shared
    @State private var selectedTab: Tab = .general
    @State private var portInput: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // Barre d'onglets 78px
            HStack(spacing: 6) {
                Spacer().frame(width: 72)
                tabButton(.general, icon: "gearshape", title: L.t("set.tab.general"))
                tabButton(.mount, icon: "eject", title: L.t("set.tab.mount"))
                tabButton(.webdav, icon: "arrow.left.arrow.right", title: L.t("set.tab.webdav"))
                tabButton(.updates, icon: "arrow.triangle.2.circlepath", title: L.t("set.tab.updates"))
                Spacer()
            }
            .frame(height: 76)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.sep).frame(height: 0.5) }

            // Contenu de l'onglet actif
            VStack(alignment: .leading, spacing: 18) {
                switch selectedTab {
                case .general: generalTab
                case .mount: mountTab
                case .webdav: webdavTab
                case .updates: updatesTab
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 620)
        .background(Theme.chat)
        .ignoresSafeArea(.container, edges: .top)
        .id(store.languageRevision)
        .onAppear {
            portInput = String(store.settings.fixedPort)
        }
    }

    private func tabButton(_ tab: Tab, icon: String, title: String) -> some View {
        let active = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Theme.text : Theme.textSecondary)
            .frame(width: 88, height: 54)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(active ? Theme.fillSelected : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Onglet Général

    private var generalTab: some View {
        settingsGroup(L.t("set.appearance")) {
            settingsRow(L.t("set.theme")) {
                segmented(
                    options: [
                        (AppTheme.light, L.t("set.theme.light")),
                        (AppTheme.dark, L.t("set.theme.dark")),
                        (AppTheme.auto, L.t("set.theme.auto"))
                    ],
                    selection: $store.settings.theme
                )
            }
            rowDivider
            settingsRow(L.t("set.presence")) {
                segmented(
                    options: [
                        (AppPresence.dock, L.t("set.presence.dock")),
                        (AppPresence.menubar, L.t("set.presence.menubar")),
                        (AppPresence.both, L.t("set.presence.both"))
                    ],
                    selection: $store.settings.presence
                )
            }
            rowDivider
            settingsRow(L.t("set.language")) {
                Picker("", selection: $store.settings.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeLabel).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }
            rowDivider
            settingsRow(L.t("set.launch_login")) {
                MatToggle(isOn: $store.settings.launchAtLogin)
            }
        }
    }

    // MARK: - Onglet Montage

    private var mountTab: some View {
        settingsGroup(L.t("set.mount_group")) {
            settingsRow(L.t("set.auto_mount_global")) {
                MatToggle(isOn: $store.settings.autoMountGlobal)
            }
            rowDivider
            settingsRow(L.t("set.open_finder_global")) {
                MatToggle(isOn: $store.settings.openFinderGlobal)
            }
            rowDivider
            settingsRow(L.t("set.eject_quit")) {
                MatToggle(isOn: $store.settings.ejectOnQuit)
            }
        }
    }

    // MARK: - Onglet WebDAV

    private var webdavTab: some View {
        settingsGroup(L.t("set.webdav_group")) {
            settingsRow(L.t("set.port_mode")) {
                segmented(
                    options: [
                        (false, L.t("set.port_auto")),
                        (true, L.t("set.port_fixed"))
                    ],
                    selection: $store.settings.useFixedPort
                )
            }
            if store.settings.useFixedPort {
                rowDivider
                settingsRow(L.t("set.port_number")) {
                    HStack(spacing: 8) {
                        TextField("49152", text: $portInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .onSubmit { applyPort() }
                        Button(L.t("side.restart")) {
                            applyPort()
                            store.restartBridge()
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 26))
                    }
                }
            }
            rowDivider
            settingsRow(L.t("set.current_url")) {
                Text(verbatim: store.bridgeRunning ? "http://127.0.0.1:\(String(store.bridgePort))" : L.t("side.bridge_stopped"))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(store.bridgeRunning ? Theme.accentText : Theme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private func applyPort() {
        if let p = UInt16(portInput), p >= 1024 {
            store.settings.fixedPort = p
        }
    }

    // MARK: - Onglet Mises à jour

    private var updatesTab: some View {
        settingsGroup(L.t("set.updates_group")) {
            settingsRow(L.t("upd.auto")) {
                MatToggle(isOn: $updater.autoUpdate)
            }
            rowDivider
            settingsRow(L.t("upd.current", updater.currentVersion)) {
                HStack(spacing: 8) {
                    updateStatusView
                    if case .available(let v) = updater.state {
                        Button(L.t("upd.install", v)) {
                            Task { await updater.install(busy: store.isTransferBusy) }
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .primary, height: 28))
                    } else {
                        Button(L.t("upd.check")) {
                            Task { await updater.check() }
                        }
                        .buttonStyle(MatCapsuleButtonStyle(kind: .secondary, height: 28))
                        .disabled(updater.state == .checking || updater.state == .downloading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle: EmptyView()
        case .checking:
            Text(L.t("upd.checking")).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        case .upToDate:
            Text(branded: L.t("upd.uptodate")).font(.system(size: 11.5)).foregroundStyle(Theme.green).lineLimit(1)
        case .available(let v):
            Text(L.t("upd.available", v)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accentText).lineLimit(1)
        case .downloading:
            Text(L.t("upd.downloading")).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        case .failed(let msg):
            Text(msg).font(.system(size: 11.5)).foregroundStyle(Theme.red).lineLimit(1)
        }
    }

    // MARK: - Helpers de mise en page

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.fill))
        }
    }

    private func settingsRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer()
            control()
        }
        .frame(minHeight: 42)
        .padding(.vertical, 4)
    }

    private var rowDivider: some View {
        Rectangle().fill(Theme.sep).frame(height: 0.5)
    }

    private func segmented<T: Hashable>(options: [(T, String)], selection: Binding<T>) -> some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let isSelected = selection.wrappedValue == value
                Button {
                    selection.wrappedValue = value
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(
                            Capsule()
                                .fill(isSelected ? Theme.solid2 : Color.clear)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isSelected ? Theme.sep : Color.clear, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.fill))
    }
}

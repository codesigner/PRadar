import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// Register just one system hot key. No global keyboard monitor or input permission.
final class SidebarShortcut: ObservableObject {
    static let options = ["⌥R", "⌥P", "⌃⌥R", "⌃⌥P", "⇧⌘R", "⇧⌘P"]
    private static let signature: OSType = 0x50524452
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var action: () -> Void = {}
    @Published private(set) var selection = UserDefaults.standard.string(forKey: "sidebarShortcut") ?? "⌥R"
    @Published private(set) var conflict = false

    func start() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == SidebarShortcut.signature, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<SidebarShortcut>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { conflict = true; return }
        set(selection)
    }

    func set(_ value: String) {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        selection = value
        UserDefaults.standard.set(value, forKey: "sidebarShortcut")
        conflict = false
        guard !value.isEmpty else { return }
        guard handler != nil, Self.options.contains(value) else { conflict = true; return }
        let flags = value.contains("⌘") ? cmdKey | shiftKey : (value.contains("⌃") ? controlKey | optionKey : optionKey)
        let code = value.hasSuffix("P") ? kVK_ANSI_P : kVK_ANSI_R
        conflict = RegisterEventHotKey(UInt32(code), UInt32(flags), EventHotKeyID(signature: Self.signature, id: 1),
                                       GetApplicationEventTarget(), 0, &key) != noErr
    }

    func stop() {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
    deinit { stop() }
}

struct PreferencesView: View {
    @ObservedObject var inbox: Inbox
    @ObservedObject var shortcut: SidebarShortcut
    @State private var launchStatus = SMAppService.mainApp.status
    @State private var launchError = false
    @State private var changing = false

    private func changeLogin(_ enabled: Bool) {
        changing = true
        launchError = false
        Task { @MainActor in
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { launchError = true }
            launchStatus = SMAppService.mainApp.status
            changing = false
        }
    }

    @State private var section = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("Settings"), selection: $section) {
                Text(tr("General")).tag(0)
                Text(tr("Sidebar")).tag(1)
                Text(tr("Notifications")).tag(2)
                Text(tr("About")).tag(3)
            }.labelsHidden().pickerStyle(.segmented).padding()
            Form {
                switch section {
                case 1: sidebar
                case 2: notices
                case 3: AboutView(updates: inbox.updates)
                default: general
                }
            }.formStyle(.grouped)
        }.frame(width: 450, height: 615).background(Color(nsColor: .windowBackgroundColor))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                launchStatus = SMAppService.mainApp.status
            }
            .onReceive(inbox.showUpdates) { section = 3 }
            .onAppear { if inbox.updates.available != nil { section = 3 } }
    }
    @ViewBuilder var general: some View {
            Section {
                Toggle(tr("Open at login"), isOn: Binding(
                    get: { launchStatus == .enabled || launchStatus == .requiresApproval }, set: changeLogin))
                    .disabled(changing)
                if launchError || launchStatus == .requiresApproval || launchStatus == .notFound {
                    Text(tr("Install PRadar in Applications and allow it in Login Items.")).foregroundStyle(.secondary)
                    Button(tr("Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
                Picker(tr("Show or hide sidebar"), selection: Binding(get: { shortcut.selection }, set: shortcut.set)) {
                    Text(tr("Off")).tag("")
                    ForEach(SidebarShortcut.options, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                if shortcut.conflict {
                    Text(tr("Shortcut unavailable. Choose another combination.")).foregroundStyle(.orange)
                }
                Picker(tr("Sync interval"), selection: $inbox.prefs.interval) {
                    ForEach([30, 60, 180, 300], id: \.self) { seconds in
                        Text(seconds == 30 ? tr("30 seconds") : String(seconds / 60) + tr("m")).tag(seconds)
                    }
                }
            } header: { Text(tr("General")) }
            accounts
            Section {
                Text(tr("↑ ↓ Select   Space Preview   ↩ Open   D Done   Esc Close")).font(.callout)
            } header: { Text(tr("Keyboard")) }
    }
    @ViewBuilder var sidebar: some View {
            DockControls(inbox: inbox)
            Section {
                Picker(tr("Display"), selection: $inbox.prefs.display) {
                    Text(tr("Follow pointer")).tag("pointer")
                    Text(tr("Main display")).tag("main")
                    ForEach(Array(inbox.displays.enumerated()), id: \.element.radarID) { i, screen in
                        Text(String(i + 1) + " · " + screen.localizedName).tag(screen.radarID)
                    }
                    if !["main","pointer"].contains(inbox.prefs.display) && !inbox.displays.contains(where: { $0.radarID == inbox.prefs.display }) {
                        Text(tr("Disconnected · using main display")).tag(inbox.prefs.display)
                    }
                }
                Toggle(tr("Preview PRs on hover"), isOn: $inbox.prefs.hover)
            }
            Section {
                Toggle(tr("Open on hover"), isOn: $inbox.hoverEnabled)
                Text(tr("Move away for half a second to close a hover preview. Click the handle to keep it open."))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(tr("Two-finger edge swipe"), isOn: Binding(get: { inbox.edgeEnabled }, set: inbox.setEdge))
                if inbox.unavailable { Text(tr("Gesture unavailable")).foregroundStyle(.orange) }
                Toggle(tr("Show author avatars"), isOn: $inbox.showAvatars)
                Button(tr("Open Accessibility Settings"), action: WindowRoom.openAccessibilitySettings)
            } header: { Text(tr("Sidebar")) }
    }
    @ViewBuilder var notices: some View {
            Section {
                Button(inbox.alerts ? tr("Notification settings") : tr("Enable desktop notifications")) {
                    inbox.notifications(request: true)
                }
                Toggle(tr("Mute weekends"), isOn: $inbox.prefs.weekdays)
                Toggle(tr("Work hours only"), isOn: $inbox.prefs.workHours)
                if inbox.prefs.workHours {
                    Picker(tr("From"), selection: $inbox.prefs.start) {
                        ForEach(0..<24, id: \.self) { n in Text(String(format: "%02d:00", n)).tag(n) }
                    }
                    Picker(tr("Until"), selection: $inbox.prefs.end) {
                        ForEach(0..<24, id: \.self) { n in Text(String(format: "%02d:00", n)).tag(n) }
                    }
                }
                PauseMenu(inbox: inbox)
            } header: { Text(tr("Notifications")) }
            Section {
                Text(tr("Muted repositories are hidden from queues, badges and notifications.")).foregroundStyle(.secondary)
                ForEach(inbox.prefs.muted.sorted(), id: \.self) { key in
                    HStack {
                        Text(verbatim: key).lineLimit(2)
                        Spacer()
                        Button(tr("Unmute")) { inbox.prefs.muted.remove(key) }
                    }
                }
            } header: { Text(tr("Muted repositories")) }
    }
    @ViewBuilder var accounts: some View {
            Section {
                Button(tr("Accounts")) { inbox.openAccounts() }
                Toggle(tr("Protect tokens with macOS Keychain"), isOn: Binding(
                    get: { inbox.protection }, set: { inbox.switchProtection($0) })).disabled(inbox.busy)
                if !inbox.protection { Text(tr("Local file · unencrypted")).foregroundStyle(.orange) }
                if let message = inbox.storageMessage { Text(message).foregroundStyle(.orange) }
            } header: { Text(tr("Accounts")) }
    }
}

struct PauseMenu: View {
    @ObservedObject var inbox: Inbox
    var body: some View {
        if inbox.prefs.pause > Date() {
            Button(tr("Resume now") + " · " + inbox.prefs.pause.formatted(date: .omitted, time: .shortened)) {
                inbox.prefs.pause = .distantPast
            }
        } else {
            Menu(tr("Pause notifications")) {
                Button(tr("30 minutes")) { inbox.prefs.pause = Date().addingTimeInterval(1800) }
                Button(tr("1 hour")) { inbox.prefs.pause = Date().addingTimeInterval(3600) }
            }
        }
    }
}

struct CardInfo: Decodable {
    let avatar: String?
    let additions, deletions, changed_files: Int?

    func imageURL(for forge: Forge) -> URL? {
        guard let avatar, let url = URL(string: avatar), url.scheme == "https",
              url.user == nil, url.password == nil else { return nil }
        if forge.platform == .github { return url.host == "avatars.githubusercontent.com" && url.port == nil ? url : nil }
        return forge.accepts(url) ? url : nil
    }
}

struct ChangeSummary: View {
    let info: CardInfo
    var body: some View {
        if info.additions != nil || info.deletions != nil || info.changed_files != nil {
            HStack(spacing: 7) {
                if let n = info.additions { Text("+\(n)").foregroundStyle(.green) }
                if let n = info.deletions { Text("−\(n)").foregroundStyle(.red) }
                if let n = info.changed_files {
                    Label(String(n), systemImage: "doc.on.doc").foregroundStyle(.secondary)
                        .help(tr("Changed files"))
                }
            }.font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct AuthorAvatar: View {
    let url: URL?
    let author: String
    var body: some View {
        AsyncImage(url: url) { result in
            if let image = result.image { image.resizable().scaledToFill() }
            else {
                Text(String(author.prefix(1)).uppercased()).font(.caption2.bold())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.accentColor.opacity(0.14))
            }
        }.frame(width: 19, height: 19).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct ShortTime: View {
    let time: Int
    static func compact(_ seconds: Int) -> String {
        if seconds < 60 { return tr("Now") }
        let units = seconds < 3600 ? (60, "m") : seconds < 86400 ? (3600, "h") : (86400, "d")
        return String(seconds / units.0) + tr(units.1)
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            Text(verbatim: Self.compact(Int(clock.date.timeIntervalSince1970) - time))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }.font(.caption).foregroundStyle(.secondary)
            .help(Date(timeIntervalSince1970: Double(time)).formatted())
    }
}

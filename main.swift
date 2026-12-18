import CryptoKit
import SwiftUI
import Combine
import AppKit
import UserNotifications

func tr(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

// Keep feed values stable across language changes and existing cached records.
func eventName(_ kind: String) -> String {
    switch kind {
    case "个人邀请": return tr("Direct request")
    case "团队邀请": return tr("Team request")
    case "重新评审": return tr("Re-review")
    case "评论提及": return tr("Mention")
    case "全部类型": return tr("All types")
    default: return kind
    }
}

struct Event: Decodable, Identifiable {
    var id: String
    let kind, title, repo, actor, author, target, url, state: String
    let number, time: Int
    let excerpt: String?
    let answered: Bool
    var forge: Forge { URL(string: url)?.host == Forge.github.host ? .github : .gitea }
    var prKey: String { "\(forge.host)/\(repo)#\(number)" }
    var link: URL? {
        guard let u = URL(string: url), forge.accepts(u) else { return nil }
        return u
    }
    // Preserve individual request IDs so existing seen/done history survives grouping.
    enum CodingKeys: String, CodingKey {
        case id, kind, title, repo, actor, author, target, url, state, number, time, excerpt, answered
    }
    struct Invitation {
        let id, kind, actor, target: String
    }
    var invitations: [Invitation] = []
    var requestIDs: Set<String> {
        invitations.isEmpty ? [id] : Set(invitations.map(\.id))
    }
    var kinds: [String] {
        guard !invitations.isEmpty else { return [kind] }
        return ["个人邀请", "团队邀请", "重新评审"].filter { value in
            invitations.contains { $0.kind == value }
        }
    }
    var kindLabel: String { kinds.map(eventName).joined(separator: " · ") }
    var relation: String {
        let sources = invitations.isEmpty ? [Invitation(id: id, kind: kind, actor: actor, target: target)] : invitations
        return sources.map { item in
            let sender = item.actor.isEmpty ? author : item.actor
            return item.target.isEmpty ? sender : sender + " → " + item.target
        }.joined(separator: " · ")
    }

    static func grouped(_ items: [Event]) -> [Event] {
        var result = items.filter { $0.kind == "评论提及" }
        let requests = items.filter { $0.kind != "评论提及" }
        for group in Dictionary(grouping: requests, by: \.prKey).values {
            // A submitted review answers older invitations, never a subsequent request.
            let pending = group.filter { !$0.answered }
            let current = pending.isEmpty ? group : pending
            guard var row = current.max(by: { ($0.time, $0.id) < ($1.time, $1.id) }) else { continue }
            if current.count > 1 {
                row.invitations = current.sorted {
                    ($0.kind != "个人邀请" ? 1 : 0, $0.target, $0.id) <
                    ($1.kind != "个人邀请" ? 1 : 0, $1.target, $1.id)
                }.map { Invitation(id: $0.id, kind: $0.kind, actor: $0.actor, target: $0.target) }
            }
            result.append(row)
        }
        return result.sorted { ($0.time, $0.id) > ($1.time, $1.id) }
    }

    static func style(_ kind: String) -> (String, Color) {
        switch kind {
        case "个人邀请": return ("person.fill", .blue)
        case "团队邀请": return ("person.2.fill", .purple)
        case "重新评审": return ("arrow.triangle.2.circlepath", .orange)
        default: return ("at", .teal)
        }
    }
}

struct RosterPR: Decodable, Identifiable {
    let id, repo, title, author, url: String
    let number, updated: Int
    let personal, reviewed: Bool
    let groups: [String]
    var forge: Forge { URL(string: url)?.host == Forge.github.host ? .github : .gitea }
    var prKey: String { "\(forge.host)/\(repo)#\(number)" }
    var source: String { ((personal ? [tr("Direct")] : []) + groups).joined(separator: " · ") }
}

struct Snapshot: Decodable {
    let account, login, error: String
    let updated: Int
    var failedCount: Int? = nil
    let items: [Event]
    let roster: [RosterPR]
}

struct PendingNotice: Equatable {
    let id, eventID, title, subtitle, body, url: String

    init(account: String, event: Event) {
        eventID = event.id
        let noticeKey = event.kind == "评论提及" ? event.id : "review:" + event.prKey
        let digest = SHA256.hash(data: Data((account + "\0" + noticeKey).utf8))
        id = "pending." + Data(digest).base64EncodedString()
        title = "\(event.kindLabel) · \(event.repo) #\(event.number)"
        subtitle = event.title
        let date = Date(timeIntervalSince1970: Double(event.time))
        let relation = event.relation
        var lines = [relation + " · " + event.forge.name + " · " + date.formatted(date: .abbreviated, time: .shortened)]
        if let excerpt = event.excerpt, !excerpt.isEmpty { lines.append(excerpt) }
        if !event.actor.isEmpty && event.actor != event.author { lines.append(tr("Author") + " " + event.author) }
        if event.state == "closed" { lines.append(tr("Closed")) }
        body = lines.joined(separator: "\n")
        url = event.url
    }

    func request(announce: Bool) -> UNNotificationRequest {
        let message = UNMutableNotificationContent()
        message.title = title
        message.subtitle = subtitle
        message.body = body
        message.threadIdentifier = "review-pending"
        message.userInfo = ["url": url]
        message.interruptionLevel = announce ? .active : .passive
        if announce { message.sound = .default }
        return UNNotificationRequest(identifier: id, content: message, trigger: nil)
    }
}

final class Inbox: ObservableObject {
    @Published var data: Snapshot?
    @Published var names: [Forge:String] = [:]
    @Published var problems: [Forge:String] = [:]
    @Published var codes: [Forge:String] = [:]
    @Published var authorizing: Forge?
    @Published var waitingForCode = false
    @Published var managing = false
    private var setup: GiteaSetup?
    @Published var workers: [Forge:Worker] = [:]
    @Published var done = Set<String>()
    var snapshots: [Forge:Snapshot] = [:]
    let sessions: SessionCache
    init(sessions: SessionCache = SessionCache()) { self.sessions = sessions }

    @Published var preparing = false
    @Published var protection = true
    @Published var storageMessage: String?
    @Published var locked = false

    @Published var cliOptions: [Forge:[CLIAccount]] = [:]
    @Published var suggested = Set<Forge>()
    @Published var scanning = Set<Forge>()
    @Published var cliLinked = Set<Forge>()

    func discoverCLI(_ forge: Forge, automatic: Bool = false) {
        guard !forge.linked, scanning.insert(forge).inserted else { return }
        DispatchQueue.global(qos: .utility).async {
            let accounts = Worker(forge).discover()
            DispatchQueue.main.async {
                self.scanning.remove(forge)
                guard !forge.linked, self.authorizing != forge else { return }
                if automatic && !accounts.isEmpty { self.suggested.insert(forge) }
                if !automatic || !accounts.isEmpty { self.cliOptions[forge] = accounts }
            }
        }
    }

    func connectCLI(_ forge: Forge, _ account: CLIAccount) {
        guard authorizing == nil, !forge.linked, cliOptions[forge]?.contains(account) == true else { return }
        if forge == .gitea { UserDefaults.standard.set(account.host, forKey: "giteaHost") }
        connect(forge, false, cliUser: account.username)
    }

    func prepareCredentials() {
        preparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try self.sessions.prepare() }
            DispatchQueue.main.async {
                self.preparing = false
                switch result {
                case .success:
                    self.protection = self.sessions.protected
                    for f in Forge.allCases where self.sessions.session(f)?["cli_user"] != nil {
                        self.cliLinked.insert(f)
                    }
                    if !UserDefaults.standard.bool(forKey: "cliOffered") {
                        UserDefaults.standard.set(true, forKey: "cliOffered")
                        if !Forge.allCases.contains(where: { $0.linked }) {
                            for f in Forge.allCases { self.discoverCLI(f, automatic: true) }
                        }
                    }
                    self.refresh()
                case .failure(LoginError.denied):
                    self.switchProtection(false)
                    self.managing = true
                    self.present()
                case .failure(let error):
                    self.locked = true
                    self.storageMessage = error as? LoginError == .file
                        ? tr("Cannot access the local token file. Check its permissions.")
                        : tr("Keychain unavailable. Restart to retry or turn off protection and sign in again.")
                    self.managing = true
                    self.present()
                }
            }
        }
    }

    func switchProtection(_ enabled: Bool) {
        guard !busy else { return }
        do {
            if !sessions.ready && !enabled {
                try sessions.startWithoutKeychain()
                storageMessage = tr("Sign in again to save new tokens locally.")
            } else {
                try sessions.setProtection(enabled)
                storageMessage = nil
            }
            protection = sessions.protected
            locked = false
        } catch {
            storageMessage = tr("Could not change token protection. Your previous storage setting is unchanged.")
        }
    }

    func pauseStorage(_ forge: Forge, _ error: Error) {
        forge.keychainPaused = true
        problems[forge] = error as? LoginError == .keychain ? tr("Keychain unavailable. Restart to retry or turn off protection and sign in again.") : tr("Cannot access the local token file. Check its permissions.")
    }

    func shutdown() {
        for forge in Forge.allCases { cancel(forge) }
        if !preparing { sessions.clearAll() }
    }
    var busy: Bool { preparing || !workers.isEmpty }
    var showAccounts: Bool { managing || (data == nil && !busy) || authorizing != nil }
    var error: String { Forge.allCases.compactMap { f in problems[f].map { f.name + " · " + $0 } }.joined(separator: "\n") }
    var present: () -> Void = {}
    @Published var alerts = false
    @Published var mini = UserDefaults.standard.bool(forKey: "miniRail") {
        didSet { UserDefaults.standard.set(mini, forKey: "miniRail") }
    }
    let railSelection = PassthroughSubject<RailAction, Never>()
    @Published var narrow = false
    @Published var slim = false
    @Published var iconsOnly = false
    var accountLayoutChanged: () -> Void = {}
    var minimumWidth: CGFloat { showAccounts ? ResizeHandle.formWidth : ResizeHandle.minimumWidth }
    @Published var atMinimum = false
    @Published var willMinimize = false
    var pinChanged: () -> Void = {}
    @Published var needsWindowAccess = false
    @Published var showingPinGuide = false

    // Only an explicit click should prompt. Restoring a pin and polling stay silent.
    func togglePin() {
        pinned.toggle()
        showingPinGuide = pinned && needsWindowAccess
    }

    func updateWindowAccess(trusted: Bool) {
        let missing = pinned && !trusted
        if needsWindowAccess != missing { needsWindowAccess = missing }
        if !missing && showingPinGuide { showingPinGuide = false }
    }

    @Published var pinned = UserDefaults.standard.bool(forKey: "drawerPinned") {
        didSet {
            UserDefaults.standard.set(pinned, forKey: "drawerPinned")
            if oldValue != pinned { pinChanged() }
        }
    }
    let drawerHidden = PassthroughSubject<Void, Never>()
    @Published var showCurrent = 0
    @Published var edgeEnabled = UserDefaults.standard.object(forKey: "edgeEnabled") as? Bool ?? true
    @Published var unavailable = false
    func setEdge(_ enabled: Bool) {
        edgeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "edgeEnabled")
        if enabled { unavailable = !Trackpad.shared.start() }
        else { Trackpad.shared.stop(); unavailable = false }
    }
    var badge: (Int) -> Void = { _ in }
    var items: [Event] { data?.items ?? [] }
    var roster: [RosterPR] {
        let active = Set(items.filter { !handled($0) }.map(\.prKey))
        return (data?.roster ?? []).filter { !active.contains($0.prKey) }
    }
    // Scope only the displayed queues. Notifications and the badge always use the full inbox.
    @Published var platform: Forge?
    var multiplePlatforms: Bool { Forge.allCases.allSatisfy { snapshots[$0] != nil || $0.linked } }
    var visibleItems: [Event] {
        guard let platform else { return items }
        return items.filter { $0.forge == platform }
    }
    var visibleRoster: [RosterPR] {
        guard let platform else { return roster }
        return roster.filter { $0.forge == platform }
    }
    func countPending(_ source: Forge?) -> Int {
        items.reduce(0) { total, e in
            total + ((source == nil || e.forge == source) && !handled(e) ? 1 : 0)
        }
    }
    var pending: Int { countPending(nil) }
    func handled(_ e: Event) -> Bool { e.answered || e.requestIDs.isSubset(of: done) }
    func toggle(_ e: Event) {
        guard let snapshot = snapshots[e.forge], !e.answered else { return }
        let key = "done." + snapshot.account
        var local = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if e.requestIDs.isSubset(of: local) { local.subtract(e.requestIDs) } else { local.formUnion(e.requestIDs) }
        UserDefaults.standard.set(Array(local), forKey: key)
        combine()
    }
    func openSetup() {
        let host = Forge.gitea.host
        guard authorizing == nil, !host.isEmpty else { return }
        problems[.gitea] = nil
        authorizing = .gitea
        managing = true
        let guide = GiteaSetup(host: host) { [weak self] client in
            guard let self else { return }
            self.setup = nil
            self.authorizing = nil
            guard let client, Forge.gitea.host == host else { self.present(); return }
            self.connect(.gitea, false, clientID: client)
        }
        setup = guide
        guide.show()
    }
    func submitNextCode(_ code: String) {
        guard waitingForCode, authorizing == .gitea, let worker = workers[.gitea] else { return }
        waitingForCode = false
        do { try worker.submitCode(code) } catch {
            cancel(.gitea)
            problems[.gitea] = problem("otp")
        }
    }
    func cancel(_ forge: Forge) {
        if forge == .gitea { waitingForCode = false }
        if forge == .gitea { setup?.close(); setup = nil }
        workers.removeValue(forKey: forge)?.stop()
        if authorizing == forge { authorizing = nil }
        codes[forge] = nil
    }
    func disconnect(_ forge: Forge) {
        cancel(forge)
        do { try sessions.remove(forge) } catch { pauseStorage(forge, error); return }
        forge.keychainPaused = false
        platform = nil
        cliLinked.remove(forge)
        snapshots[forge] = nil
        names[forge] = nil
        problems[forge] = nil
        combine()
        removeNotices(for: forge, keeping: [])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["review-inbox"])
    }
    func connect(_ forge: Forge, _ includePrivate: Bool, personalToken: String? = nil, clientID: String? = nil, credentials: GiteaCredentials? = nil, cliUser: String? = nil) {
        guard authorizing == nil, !forge.host.isEmpty else { return }
        cancel(forge)
        suggested.remove(forge)
        cliOptions[forge] = nil
        authorizing = forge
        managing = true
        start(forge, login: true, includePrivate: includePrivate, personalToken: personalToken, clientID: clientID, credentials: credentials, cliUser: cliUser)
    }
    func refresh(manual: Bool = false) {
        guard !preparing, !locked else { return }
        notifications(request: false)
        syncAccounts(manual: manual)
    }
    func syncAccounts(manual: Bool) {
        for f in Forge.allCases where f.linked && workers[f] == nil {
            if f.keychainPaused && !manual { continue }
            start(f, login: false, includePrivate: false)
        }
    }
    func start(_ f: Forge, login: Bool, includePrivate: Bool, personalToken: String? = nil, clientID: String? = nil, credentials: GiteaCredentials? = nil, cliUser: String? = nil) {
        let session = login ? nil : sessions.session(f)
        guard login || session != nil else { pauseStorage(f, LoginError.file); return }
        let worker = Worker(f)
        worker.cliUser = cliUser
        worker.suppliedClientID = clientID
        worker.credentials = credentials
        worker.personalToken = personalToken
        workers[f] = worker
        problems[f] = nil
        DispatchQueue.global(qos: .utility).async {
            do {
                guard DispatchQueue.main.sync(execute: { self.workers[f]?.id == worker.id }) else { return }
                try worker.run(login: login, includePrivate: includePrivate, session: session) { message in
                    DispatchQueue.main.async {
                        guard self.workers[f]?.id == worker.id else { return }
                        self.receive(message, from: f)
                    }
                }
            } catch {}
            let reason = "network"
            DispatchQueue.main.async {
                guard self.workers[f]?.id == worker.id else { return }
                self.receive(["failure":reason], from:f)
            }
        }
    }
    func receive(_ message: [String:Any], from forge: Forge) {
        if forge == .gitea && authorizing == .gitea && message["next_otp"] as? Bool == true {
            waitingForCode = true
            present()
            return
        }
        if let raw = message["url"] as? String, let url = URL(string: raw),
           forge.accepts(url) {
            codes[forge] = message["code"] as? String
            NSWorkspace.shared.open(url)
            return
        }
        if let session = message["session"] as? [String:Any] {
            do { try sessions.save(session, for: forge) } catch {
                cancel(forge); pauseStorage(forge, error); return
            }
            if forge == .gitea {
                if let id = workers[forge]?.suppliedClientID, session["client_id"] as? String == id {
                    var clients = UserDefaults.standard.dictionary(forKey: "giteaClientIDs") as? [String:String] ?? [:]
                    clients[forge.host] = id
                    UserDefaults.standard.set(clients, forKey: "giteaClientIDs")
                }
            }
            storageMessage = nil
            if session["cli_user"] != nil { cliLinked.insert(forge) }
            else { cliLinked.remove(forge) }
            names[forge] = session["username"] as? String
            codes[forge] = nil
            if authorizing == forge {
                authorizing = nil
                managing = !suggested.isEmpty || !scanning.isEmpty
                present()
            }
            return
        }
        let wasLogin = authorizing == forge
        cancel(forge)
        if let raw = message["snapshot"],
           let bytes = try? JSONSerialization.data(withJSONObject: raw),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: bytes),
           snapshot.account.hasPrefix(forge.host + "-") {
            apply(snapshot)
        } else {
            let failure = message["failure"] as? String ?? "network"
            if wasLogin && forge == .gitea && failure == "discovery" {
                openSetup()
                return
            } else {
                problems[forge] = problem(failure)
            }
        }
        if wasLogin { present() }
    }
    func problem(_ code: String) -> String {
        switch code {
        case "cli": return tr("Check the CLI account and permissions. If the account changed, sign out and reconnect.")
        case "otp": return tr("Gitea requires a valid two-factor code. Enter a fresh six-digit code.")
        case "scope": return tr("This Gitea instance rejected the requested read-only permissions. Try browser sign-in.")
        case "password_endpoint": return tr("Gitea could not find the user or token endpoint (404). Check the server and username.")
        case "password_redirect": return tr("The server redirected password sign-in. Check the hostname or use browser sign-in for SSO.")
        case "credentials": return tr("Check your Gitea username or email, password and two-factor code.")
        case "password_disabled": return tr("Gitea could not create a read-only token. Try browser sign-in or use a token under Advanced.")
        case "token": return tr("Check the Gitea token and its permissions.")
        case "client": return tr("Browser sign-in is unavailable in this build.")
        case "auth": return tr("Authorization expired or declined. Sign in again.")
        case "access": return tr("Check repository and organization access.")
        case "rate": return tr("API rate limit reached. Will retry automatically.")
        case "incomplete": return tr("GitHub search results were incomplete.")
        default: return tr("Sync failed. Check your network connection.")
        }
    }
    func apply(_ value: Snapshot) {
        let f: Forge = value.account.hasPrefix("github.com-") ? .github : .gitea
        names[f] = value.login
        let normalized = value.items.map { original -> Event in
            var item = original
            if f == .github { item.id = value.account + "/" + item.id }
            return item
        }
        snapshots[f] = Snapshot(account: value.account, login: value.login, error: value.error,
                                updated: value.updated, items: Event.grouped(normalized), roster: value.roster)
        if let failed = value.failedCount, failed > 0 {
            problems[f] = String(format: tr("PRs that failed to load: %ld. Retrying automatically."), failed)
        } else {
            problems[f] = value.error.isEmpty ? nil : problem(value.error)
        }
        let defaults = UserDefaults.standard
        let key = "seen." + value.account
        let previous = defaults.stringArray(forKey: key)
        let seen = Set(previous ?? [])
        let handled = Set(defaults.stringArray(forKey: "done." + value.account) ?? [])
        let newest = normalized.filter {
            !$0.answered && !handled.contains($0.id) && !seen.contains($0.id)
        }.max { $0.time < $1.time }
        let announceID = value.updated > 0 && previous != nil ? newest.flatMap { fresh in
            snapshots[f]?.items.first { $0.requestIDs.contains(fresh.id) }?.id
        } : nil
        if announceID != nil { showCurrent += 1 }
        if value.updated > 0 { defaults.set(normalized.map(\.id), forKey: key) }
        combine(announceID: announceID)
    }
    func combine(announceID: String? = nil) {
        let parts = Forge.allCases.compactMap { snapshots[$0] }
        done = Set(parts.flatMap { UserDefaults.standard.stringArray(forKey: "done." + $0.account) ?? [] })
        data = parts.isEmpty ? nil : Snapshot(account: parts.map(\.account).joined(separator: "|"),
            login: parts.map(\.login).joined(separator: " · @"), error: error,
            updated: parts.map(\.updated).max() ?? 0,
            items: parts.flatMap(\.items).sorted { $0.time > $1.time },
            roster: parts.flatMap(\.roster).sorted { $0.updated > $1.updated })
        badge(pending)
        updateNotices(announceID: announceID)
    }
    private var posted = [String: PendingNotice]()

    func pendingNotices(for forge: Forge) -> [PendingNotice] {
        guard let snapshot = snapshots[forge] else { return [] }
        return snapshot.items.filter { !handled($0) }.sorted { $0.time < $1.time }
            .map { PendingNotice(account: snapshot.account, event: $0) }
    }

    private func removeNotices(for forge: Forge, keeping current: Set<String>) {
        let key = "pending-notices." + forge.rawValue
        let previous = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        guard previous != current else { return }
        let removed = Array(previous.subtracting(current))
        if !removed.isEmpty {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: removed)
            center.removeDeliveredNotifications(withIdentifiers: removed)
            for id in removed { posted[id] = nil }
        }
        UserDefaults.standard.set(Array(current), forKey: key)
    }

    private func updateNotices(announceID: String? = nil) {
        guard alerts else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["review-inbox"])
        for forge in Forge.allCases {
            // A second account may still be loading. Only reconcile a known snapshot.
            guard let snapshot = snapshots[forge], snapshot.updated > 0 else { continue }
            let notices = pendingNotices(for: forge)
            removeNotices(for: forge, keeping: Set(notices.map(\.id)))
            for notice in notices where posted[notice.id] != notice {
                posted[notice.id] = notice
                center.add(notice.request(announce: notice.eventID == announceID)) { error in
                    guard error != nil else { return }
                    DispatchQueue.main.async {
                        if self.posted[notice.id] == notice { self.posted[notice.id] = nil }
                    }
                }
            }
        }
    }
    func notifications(request: Bool) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            if request && settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { _,_ in self.notifications(request: false) }
            } else {
                DispatchQueue.main.async {
                    self.alerts = settings.authorizationStatus == .authorized
                    if self.alerts { self.updateNotices() } else { self.posted.removeAll() }
                    if request {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
        }
    }
}

struct RepositoryLine: View {
    let forge: Forge
    let repo: String
    let number: Int
    var body: some View {
        HStack(spacing: 5) {
            ForgeIcon(forge: forge, size: 14)
            Text(verbatim: repo).lineLimit(1).truncationMode(.middle)
            Text(verbatim: "#\(number)").fixedSize().fontWeight(.semibold)
        }.font(.callout).foregroundStyle(.secondary).help("\(repo) #\(number)")
    }
}

struct Card: View {
    @ObservedObject var inbox: Inbox
    let e: Event
    @State private var hovered = false
    var done: Bool { inbox.handled(e) }
    private func badges(compact: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(e.kinds, id: \.self) { kind in
                let style = Event.style(kind)
                HStack(spacing: 4) {
                    Image(systemName: style.0)
                    if !compact { Text(eventName(kind)) }
                }.lineLimit(1).fixedSize().foregroundStyle(style.1)
                    .padding(.horizontal, compact ? 4 : 8).padding(.vertical, 4)
                    .background(style.1.opacity(0.1), in: Capsule())
            }
        }.fixedSize().help(e.kindLabel + " · " + e.relation).accessibilityLabel(e.kindLabel)
    }
    private var badge: some View {
        ViewThatFits(in: .horizontal) {
            if !inbox.iconsOnly && !(inbox.slim && e.kinds.count > 1) { badges(compact: false) }
            badges(compact: true)
        }
    }
    private var timestamp: some View {
        let date = Date(timeIntervalSince1970: Double(e.time))
        return HStack(spacing: 5) {
            if inbox.slim {
                Image(systemName: done ? "checkmark.circle" : "clock")
                    .accessibilityLabel(done ? tr("Done") : tr("Waiting"))
            } else {
                Text(done ? tr("Done") : tr("Waiting")).foregroundStyle(.secondary)
            }
            if done { Text(date, format: .dateTime.year().month(.twoDigits).day()) }
            else { Text(date, style: .relative).monospacedDigit() }
        }.font(inbox.slim ? .caption : .system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.9).help(tr("Event time") + " " + date.formatted())
    }
    private var repository: some View {
        RepositoryLine(forge: e.forge, repo: e.repo, number: e.number)
    }
    @ViewBuilder private var closed: some View {
        if e.state == "closed" {
            if inbox.iconsOnly { Image(systemName: "xmark.circle").help(tr("Closed")).accessibilityLabel(tr("Closed")) }
            else { Text(tr("Closed")).foregroundStyle(.secondary).fixedSize() }
        }
    }
    @ViewBuilder var metadata: some View {
        if inbox.narrow {
            HStack(spacing: inbox.slim ? 2 : 6) { badge; Spacer(minLength: 0); timestamp }
            HStack(spacing: 6) { repository; Spacer(minLength: 0); closed }
        } else {
            HStack(spacing: 8) {
                badge
                repository
                Spacer(minLength: 0)
                closed
                timestamp.fixedSize()
            }
        }
    }
    @ViewBuilder private var action: some View {
        if inbox.iconsOnly {
            if e.answered {
                let name = e.kind == "评论提及" ? tr("Handled by approval") : tr("Review submitted")
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help(name).accessibilityLabel(name)
            } else {
                let name = done ? tr("Reopen") : tr("Mark done")
                Button { inbox.toggle(e) } label: {
                    Image(systemName: done ? "arrow.uturn.backward.circle" : "checkmark.circle").font(.title3)
                        .frame(width: 23, height: 23).contentShape(Rectangle())
                }.buttonStyle(.plain).help(name).accessibilityLabel(name)
            }
        } else if e.answered {
            Label(e.kind == "评论提及" ? tr("Handled by approval") : tr("Review submitted"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).fixedSize()
        } else {
            Button(done ? tr("Reopen") : tr("Mark done")) { inbox.toggle(e) }.controlSize(.small).fixedSize()
        }
    }
    var footer: some View {
        let author = inbox.slim ? "@" + e.author : tr("Author") + " " + e.author
        let relation = e.relation
        let byline = author + (relation.isEmpty ? "" : "  ·  " + relation)
        return Group {
            if inbox.iconsOnly {
                HStack(spacing: 3) {
                    Text(verbatim: author).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    action
                }.help(byline)
            } else {
                fullFooter(author: author, relation: relation, byline: byline)
            }
        }.font(.callout)
    }
    private func fullFooter(author: String, relation: String, byline: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(verbatim: byline).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 6)
                action
            }
            VStack(alignment: .leading, spacing: 3) {
                let row = inbox.slim && e.answered ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout())
                row {
                    Text(verbatim: author).lineLimit(1).foregroundStyle(.secondary).help(author)
                    if !inbox.slim || !e.answered { Spacer(minLength: 4) }
                    action
                }
                if !relation.isEmpty {
                    Text(verbatim: relation).lineLimit(e.invitations.isEmpty ? 1 : 2).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(relation)
                }
            }
        }.font(.callout)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: inbox.narrow ? 6 : 8) {
            metadata.font(.system(size: 12, weight: .medium))
            Button {
                if let link = e.link { NSWorkspace.shared.open(link) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(e.title).font(.system(size: inbox.iconsOnly ? 13 : inbox.narrow ? 14 : 15, weight: .semibold)).lineLimit(inbox.iconsOnly ? 4 : nil)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if !inbox.iconsOnly { Image(systemName: "arrow.up.right").font(.caption).fixedSize() }
                }.foregroundColor(hovered ? .accentColor : .primary)
            }.buttonStyle(.plain).onHover { hovered = $0 }.help(inbox.iconsOnly ? [e.title, e.excerpt].compactMap { $0 }.joined(separator: "\n") : tr("Open in browser"))
            if !inbox.iconsOnly, let excerpt = e.excerpt { Text(excerpt).lineLimit(3).foregroundStyle(.secondary) }
            footer
        }.padding(inbox.slim ? 8 : inbox.narrow ? 11 : 14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.07)))
    }
}

struct RosterCard: View {
    let pr: RosterPR
    let narrow: Bool
    let slim: Bool
    var body: some View {
        let date = Date(timeIntervalSince1970: Double(pr.updated))
        let author = tr("Author") + " " + pr.author
        VStack(alignment: .leading, spacing: narrow ? 7 : 9) {
            HStack(spacing: 6) {
                RepositoryLine(forge: pr.forge, repo: pr.repo, number: pr.number)
                Spacer(minLength: 0)
                if !narrow {
                    if !slim { Text(tr("Updated")).fixedSize() }
                    Text(date, style: .date).fixedSize().help(date.formatted())
                }
            }.font(.callout).foregroundStyle(.secondary)
            Button {
                if let url = URL(string: pr.url), pr.forge.accepts(url) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(pr.title).font(.system(size: narrow ? 14 : 15, weight: .semibold))
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "arrow.up.right").font(.caption).fixedSize()
                }
            }.buttonStyle(.plain).help(tr("Open PR in browser"))
            HStack(spacing: 6) {
                Label(pr.source, systemImage: pr.groups.isEmpty ? "person.fill" : "person.2.fill")
                    .foregroundStyle(pr.groups.isEmpty ? Color.blue : Color.purple)
                    .lineLimit(1).help(pr.source)
                if !narrow { Text(author).lineLimit(1).foregroundStyle(.secondary).help(author) }
                Spacer(minLength: 0)
                if pr.reviewed {
                    if slim { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help(tr("Reviewed")).accessibilityLabel(tr("Reviewed")) }
                    else { Label(tr("Reviewed"), systemImage: "checkmark.circle").foregroundStyle(.green).fixedSize() }
                }
            }.font(.callout)
            if narrow {
                HStack(spacing: 5) {
                    Text(slim ? "@" + pr.author : author).lineLimit(1).help(author)
                    Spacer(minLength: 0)
                    if !slim { Text(tr("Updated")).fixedSize() }
                    Text(date, format: .dateTime.year().month(.twoDigits).day()).fixedSize().help(date.formatted())
                }.font(.callout).foregroundStyle(.secondary)
            }
        }.padding(slim ? 8 : narrow ? 11 : 14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.07)))
    }
}

enum BrandIcon {
    static let app = Bundle.main.url(forResource: "PRadar", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:)) ?? NSApp.applicationIconImage!
    static let menu: NSImage = {
        guard let url = Bundle.main.url(forResource: "GitEyeTemplate", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return app }
        image.isTemplate = true
        image.accessibilityDescription = tr("PRadar")
        return image
    }()
    static var logo: some View {
        Image(nsImage: app).resizable().frame(width: 28, height: 28)
    }
}

enum RailAction: CaseIterable {
    case events, reviews, accounts, expand
    @ViewBuilder var icon: some View {
        switch self {
        case .events: BrandIcon.logo
        case .reviews: Image(systemName: "checklist")
        case .accounts: Image(systemName: "person.crop.circle")
        case .expand: Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
    }
    var label: String {
        switch self {
        case .events: return tr("Pending")
        case .reviews: return tr("Review list")
        case .accounts: return tr("Accounts")
        case .expand: return tr("Restore sidebar")
        }
    }
}

struct MiniRail: View {
    static let size = CGSize(width: 46, height: 176)
    @ObservedObject var inbox: Inbox
    let select: (RailAction) -> Void
    @State private var hover: RailAction?
    var body: some View {
        VStack(spacing: 3) {
            ForEach(RailAction.allCases, id: \.self) { action in
                if action == .expand { Divider().frame(width: 26).padding(.vertical, 2) }
                Button { select(action) } label: {
                    action.icon
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(hover == action ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                        .overlay(alignment: .topTrailing) {
                            if action == .events && inbox.pending > 0 {
                                Text(inbox.pending > 99 ? "99+" : String(inbox.pending))
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .monospacedDigit().foregroundColor(.white)
                                    .padding(.horizontal, 3).frame(minWidth: 15, minHeight: 15)
                                    .background(.red, in: Capsule())
                                    .offset(x: 2, y: -2)
                            }
                        }
                }.buttonStyle(.plain).accessibilityLabel(action.label).help(action.label)
                    .onHover { inside in hover = inside ? action : nil }
            }
        }.frame(width: Self.size.width, height: Self.size.height)
    }
}

final class HoverArea: NSView {
    var hover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        area = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
}

struct Panel: View {
    @ObservedObject var inbox: Inbox
    let dismiss: () -> Void
    @State private var showingRoster = false
    #if DRAWER_TEST
    @State private var tab = ProcessInfo.processInfo.environment["CARD_PREVIEW"] == "done" ? 1 : 0
    #else
    @State private var tab = 0
    #endif
    @State private var kind = "全部类型"
    var filtered: [Event] {
        inbox.visibleItems.filter { e in
            (kind == "全部类型" || e.kinds.contains(kind)) && (tab == 2 || inbox.handled(e) == (tab == 1))
        }
    }
    func platformButton(_ source: Forge?) -> some View {
        let selected = inbox.platform == source
        return Button {
            inbox.platform = source
        } label: {
            HStack(spacing: inbox.slim ? 3 : 5) {
                if let source { ForgeIcon(forge: source, size: 15) }
                if !inbox.iconsOnly || source == nil {
                    Text(source?.name ?? tr("All")).fontWeight(selected ? .semibold : .regular)
                }
                Text(String(inbox.countPending(source))).monospacedDigit()
                    .foregroundColor(selected ? .accentColor : .secondary)
            }
            .font(inbox.slim ? .callout : .body).lineLimit(1).minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity, minHeight: 29)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(source?.name ?? tr("All")).accessibilityLabel(source?.name ?? tr("All")).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func iconTab(_ title: String, _ symbol: String, _ count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                Text(String(count)).monospacedDigit()
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 25)
                .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title).accessibilityValue(String(count))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    var tabs: some View {
        let pending = inbox.countPending(inbox.platform)
        return Picker("", selection: $tab) {
            Text(tr("Pending") + " \(pending)").tag(0)
            Text(tr("Done") + " \(inbox.visibleItems.count - pending)").tag(1)
            Text(tr("All") + " \(inbox.visibleItems.count)").tag(2)
        }.labelsHidden().pickerStyle(.segmented).controlSize(inbox.slim ? .small : .regular)
    }
    var typeFilter: some View {
        Picker("", selection: $kind) {
            ForEach(["全部类型","个人邀请","团队邀请","重新评审","评论提及"], id: \.self) { Text(eventName($0)).tag($0) }
        }.labelsHidden().frame(width: 142)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: inbox.slim ? 6 : inbox.narrow ? 9 : 12) {
                BrandIcon.logo.accessibilityHidden(true)
                if !inbox.iconsOnly { Text(tr("PRadar")).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1) }
                if !inbox.iconsOnly, let login = inbox.platform.flatMap({ inbox.names[$0] }) ?? inbox.data?.login {
                    ViewThatFits(in: .horizontal) {
                        Text("@" + login).fixedSize().foregroundStyle(.secondary)
                        Color.clear.frame(width: 0, height: 1)
                    }
                }
                Spacer()
                Button { inbox.managing.toggle() } label: {
                    Image(systemName: inbox.showAccounts && inbox.data != nil ? "tray.full" : "person.crop.circle")
                }.help(tr("Accounts"))
                Button { inbox.notifications(request: true) } label: {
                    Image(systemName: inbox.alerts ? "bell.fill" : "bell.slash")
                }.help(inbox.alerts ? tr("Notification settings") : tr("Enable desktop notifications"))
                Button(action: inbox.togglePin) {
                    Image(systemName: inbox.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(inbox.pinned ? Color.accentColor : Color.primary)
                }.help(inbox.pinned ? tr("Unpin sidebar") : tr("Pin sidebar"))
                    .accessibilityLabel(inbox.pinned ? tr("Unpin sidebar") : tr("Pin sidebar"))
                if !inbox.pinned {
                    Button(action: dismiss) { Image(systemName: "chevron.left.2") }.help(tr("Hide sidebar (Esc)"))
                }
                Button { inbox.refresh(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(inbox.busy).help(tr("Refresh"))
            }.buttonStyle(.borderless).padding(.bottom, inbox.narrow ? 10 : 15)
            if inbox.atMinimum {
                Label(inbox.willMinimize ? tr("Release for compact mode") : tr("Drag farther left for compact mode"), systemImage: "sidebar.left")
                    .font(.callout.bold()).foregroundStyle(Color.accentColor).padding(.bottom, 10)
            }
            if inbox.pinned && inbox.needsWindowAccess {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Allow Accessibility access to move windows beside PRadar."))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button(action: WindowRoom.openAccessibilitySettings) {
                        Text(tr("Open Accessibility Settings")).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }.controlSize(.small).buttonStyle(.link)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 10)
            }
            if inbox.showAccounts {
                AccountView(inbox: inbox).disabled(inbox.preparing)
                if inbox.data != nil && inbox.authorizing == nil {
                    Button(tr("Back to inbox")) { inbox.managing = false }.padding(.bottom, 8)
                }
            } else {
            if inbox.multiplePlatforms {
                HStack(spacing: 3) {
                    platformButton(nil)
                    platformButton(.github)
                    platformButton(.gitea)
                }.padding(3).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    .padding(.bottom, 9)
            }
            if inbox.iconsOnly {
                HStack(spacing: 3) {
                    iconTab(tr("Events"), "bolt.fill", inbox.countPending(inbox.platform), selected: !showingRoster) { showingRoster = false }
                    iconTab(tr("Review list"), "list.bullet", inbox.visibleRoster.count, selected: showingRoster) { showingRoster = true }
                }.padding(.bottom, 6)
            } else {
                Picker(tr("Queue"), selection: $showingRoster) {
                    Text(tr("Events") + " \(inbox.countPending(inbox.platform))").tag(false)
                    Text(tr("Review list") + " \(inbox.visibleRoster.count)").tag(true)
                }.labelsHidden().pickerStyle(.segmented).controlSize(inbox.slim ? .regular : .large).padding(.bottom, 10)
            }
            if showingRoster {
                if !inbox.iconsOnly { Text(tr("Open PRs where you or your team are reviewers and no events are pending."))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10) }
            } else {
                HStack(spacing: inbox.iconsOnly ? 3 : 8) {
                    if inbox.iconsOnly {
                        let total = inbox.visibleItems.count
                        let pending = inbox.countPending(inbox.platform)
                        iconTab(tr("Pending"), "clock", pending, selected: tab == 0) { tab = 0 }
                        iconTab(tr("Done"), "checkmark", total - pending, selected: tab == 1) { tab = 1 }
                        iconTab(tr("All"), "tray", total, selected: tab == 2) { tab = 2 }
                    } else { tabs }
                    if inbox.narrow {
                        Menu {
                            Picker(tr("All types"), selection: $kind) {
                                ForEach(["全部类型","个人邀请","团队邀请","重新评审","评论提及"], id: \.self) {
                                    Text(eventName($0)).tag($0)
                                }
                            }.pickerStyle(.inline)
                        } label: {
                            Image(systemName: kind == "全部类型" ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                                .font(.system(size: 17)).foregroundStyle(kind == "全部类型" ? Color.secondary : Color.accentColor)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help(eventName(kind)).accessibilityLabel(eventName(kind))
                    } else { typeFilter }
                }.padding(.bottom, 9)
            }
            if !inbox.error.isEmpty {
                Label(inbox.error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(.bottom, 8)
            }
            HStack {
                Toggle(isOn: Binding(get: { inbox.edgeEnabled }, set: inbox.setEdge)) {
                    if inbox.iconsOnly { Image(systemName: "hand.draw").accessibilityLabel(tr("Two-finger edge swipe")) }
                    else { Text(inbox.narrow ? tr("Two-finger edge swipe") : tr("Swipe right from the left edge with two fingers")) }
                }
                    .toggleStyle(.switch).controlSize(.small)
                Spacer()
                if inbox.unavailable { Text(tr("Gesture unavailable")).foregroundStyle(.orange) }
                else if !inbox.slim && inbox.edgeEnabled && (!inbox.pinned || inbox.mini) { Text(tr("Swipe left to hide")).fixedSize() }
            }.font(.caption).foregroundStyle(.secondary).padding(.bottom, 9)
                .help(tr("Gestures are processed on this Mac. Only swipes from the left edge open the panel."))
            Divider()
            if showingRoster ? inbox.visibleRoster.isEmpty : filtered.isEmpty {
                VStack(spacing: 12) {
                    if inbox.busy { ProgressView() }
                    else { Image(systemName: inbox.error.isEmpty ? "checkmark.circle" : "wifi.exclamationmark").font(.largeTitle) }
                    Text(inbox.busy ? tr("Syncing…") : !inbox.error.isEmpty ? tr("Waiting to retry") : showingRoster ? tr("No other PRs to review") : tab == 0 && kind == "全部类型" ? tr("You're all caught up") : tr("No matching events"))
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if showingRoster {
                            ForEach(inbox.visibleRoster, id: \.prKey) { RosterCard(pr: $0, narrow: inbox.narrow, slim: inbox.slim) }
                        } else {
                            ForEach(filtered) { Card(inbox: inbox, e: $0) }
                        }
                    }.padding(.vertical, 12).padding(.horizontal, 2)
                }.id(showingRoster).id(inbox.platform)
            }
            }
            Divider()
            HStack {
                if inbox.busy { ProgressView().controlSize(.small); Text(tr("Syncing…")) }
                else if let d = inbox.data, d.updated > 0 {
                    let date = Date(timeIntervalSince1970: Double(d.updated))
                    if inbox.iconsOnly { Text(date, style: .time).help(tr("Last sync") + " " + date.formatted()) }
                    else { Text(tr("Last sync") + " " + date.formatted(date: .omitted, time: .standard)) }
                }
                Spacer()
                if !inbox.slim { Text(tr("Every 60s")) } else if !inbox.busy && (inbox.data?.updated ?? 0) == 0 { Text(tr("Every 60s")) }
                Divider().frame(height: 12)
                Button(tr("Quit")) { NSApp.terminate(nil) }.buttonStyle(.borderless)
            }.font(.callout).lineLimit(1).foregroundStyle(.secondary).padding(.top, 10)
        }.padding(.horizontal, inbox.slim ? 8 : inbox.narrow ? 12 : 16).padding(.vertical, 12).frame(minWidth: ResizeHandle.minimumWidth, minHeight: 360)
        .alert(tr("Make room for PRadar?"), isPresented: $inbox.showingPinGuide) {
            Button(tr("Open Accessibility Settings"), action: WindowRoom.openAccessibilitySettings)
            Button(tr("Not Now"), role: .cancel) {}
        } message: {
            Text(tr("Enable PRadar in Accessibility so it can move and resize other windows when pinned. If PRadar is missing, click + and select it in Applications. Without access, the sidebar stays on top."))
        }
        .onReceive(inbox.railSelection) { action in
            inbox.managing = action == .accounts
            if !inbox.managing {
                showingRoster = action == .reviews
                inbox.platform = nil
                tab = 0
                kind = "全部类型"
            }
        }
        .onChange(of: inbox.showAccounts) { _ in inbox.accountLayoutChanged() }
        .onChange(of: inbox.showCurrent) { _ in
            if !NSApp.windows.contains(where: { $0 is DrawerPanel && $0.isVisible }) {
                inbox.platform = nil
                showingRoster = false
                tab = 0
                kind = "全部类型"
            }
        }
    }
}

final class ResizeHandle: NSView {
    static let defaultWidth: CGFloat = 245
    var resize: (CGFloat) -> Void = { _ in }
    static let minimumWidth: CGFloat = 160
    static let formWidth: CGFloat = 240
    static let collapseDistance: CGFloat = 32
    var endResize: (CGFloat, CGFloat) -> Void = { _, _ in }
    private var initialWidth: CGFloat = 0
    private var offset: CGFloat?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            offset = nil
            resize(Self.defaultWidth)
        } else {
            initialWidth = window.frame.width
            offset = initialWidth - event.locationInWindow.x
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if let offset { resize(event.locationInWindow.x + offset) }
    }
    override func mouseUp(with event: NSEvent) {
        if let offset { endResize(event.locationInWindow.x + offset, initialWidth) }
        offset = nil
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: bounds.midY - 23,
                                        width: 3, height: 46), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

final class DrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 48,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let editor = firstResponder as? NSTextView, !editor.hasMarkedText(),
           let field = editor.delegate as? NSTextField,
           let form = field.delegate as? LoginFields.Coordinator,
           form.move(from: field, by: event.modifierFlags.contains(.shift) ? -1 : 1) { return }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let editor = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "v": editor.paste(nil)
            case "a": editor.selectAll(nil)
            case "x": editor.cut(nil)
            case "c": editor.copy(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override var canBecomeMain: Bool { false }
    var dismiss: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { dismiss() }
}

final class EdgeGrip: NSView {
    var open: () -> Void = {}
    private var start: CGFloat = 0
    private var pulled = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation.x
        pulled = false
    }
    override func mouseDragged(with event: NSEvent) {
        if !pulled && NSEvent.mouseLocation.x - start > 8 {
            pulled = true
            open()
        }
    }
    override func mouseUp(with event: NSEvent) { if !pulled { open() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.48).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        NSColor.white.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4.5, dy: 14), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let inbox = Inbox()
    let window = DrawerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
    let grip = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    let rail = NSPanel(contentRect: NSRect(origin: .zero, size: MiniRail.size),
                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let surface = NSVisualEffectView()
    let resizeHandle = ResizeHandle()
    private let room = WindowRoom()
    private var layoutTimer: Timer?
    private var dragMonitor: Any?
    private var dragged = false

    private var hoverWork: DispatchWorkItem?
    var reservedFrame: CGRect { inbox.mini ? rail.frame : window.frame }

    private func trackHover(_ inside: Bool, rail sourceIsRail: Bool) {
        guard inbox.mini else { return }
        hoverWork?.cancel()
        if inside && (!sourceIsRail || expanded) { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.inbox.mini else { return }
            self.evaluateHover(at: NSEvent.mouseLocation)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.12 : 0.30), execute: work)
    }

    func evaluateHover(at point: NSPoint) {
        guard inbox.mini, !inbox.showingPinGuide else { return }
        if rail.frame.contains(point) {
            if !expanded { show(focus: false) }
        } else if expanded && !window.frame.contains(point) && inbox.authorizing == nil {
            guard NSEvent.pressedMouseButtons == 0 else { trackHover(false, rail: false); return }
            if window.isKeyWindow && window.firstResponder is NSTextView { return }
            hide()
        }
    }

    private func placeRail(on screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = MiniRail.size
        let rect = CGRect(x: visible.minX + SidebarSpace.gap, y: visible.maxY - size.height - 8,
                          width: size.width, height: size.height)
        grip.orderOut(nil)
        rail.setFrame(rect, display: true)
        rail.orderFrontRegardless()
    }

    func enterMini(on screen: NSScreen) {
        motion += 1
        hoverWork?.cancel()
        inbox.mini = true
        inbox.drawerHidden.send()
        expanded = false
        window.orderOut(nil)
        placeRail(on: screen)
        updateWindowSpace()
    }

    func selectRail(_ action: RailAction) {
        hoverWork?.cancel()
        if action == .expand {
            let screen = rail.screen
            inbox.mini = false
            rail.orderOut(nil)
            show(on: screen)
            updateWindowSpace()
        } else {
            if inbox.authorizing == nil { inbox.railSelection.send(action) }
            show()
        }
    }

    private func updateWindowSpace() {
        guard inbox.pinned else { return }
        let trusted = AXIsProcessTrusted()
        inbox.updateWindowAccess(trusted: trusted)
        guard trusted, expanded || inbox.mini, let screen = (inbox.mini ? rail : window).screen,
              let primary = NSScreen.screens.first else { return }
        room.update(SidebarSpace(screen: screen.frame, visible: screen.visibleFrame,
                                 sidebar: reservedFrame, primaryTop: primary.frame.maxY))
    }

    private func configurePin() {
        layoutTimer?.invalidate()
        layoutTimer = nil
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
        guard inbox.pinned else {
            inbox.updateWindowAccess(trusted: false)
            room.stop()
            return
        }
        if !inbox.mini, let screen = window.screen, window.frame.width > widthLimit(screen) { show(focus: false) }
        updateWindowSpace()
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, !self.inbox.needsWindowAccess else { return }
            switch event.type {
            case .leftMouseDown:
                self.dragged = false
                if let top = NSScreen.screens.first?.frame.maxY {
                    let point = NSEvent.mouseLocation
                    self.room.beginDrag(at: CGPoint(x: point.x, y: top - point.y))
                }
            case .leftMouseDragged: self.dragged = true
            case .leftMouseUp: self.room.endDrag(moved: self.dragged)
            default: break
            }
        }
        layoutTimer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            self?.updateWindowSpace()
        }
        layoutTimer?.tolerance = 0.1
    }
    var preferredWidth: CGFloat {
        (UserDefaults.standard.object(forKey: "drawerWidth") as? Double) ?? ResizeHandle.defaultWidth
    }
    func layoutContent() {
        let iconsOnly = surface.bounds.width < ResizeHandle.formWidth
        if inbox.iconsOnly != iconsOnly { inbox.iconsOnly = iconsOnly }
        let slim = surface.bounds.width < 320
        if inbox.slim != slim { inbox.slim = slim }
        let narrow = surface.bounds.width < 460
        if inbox.narrow != narrow { inbox.narrow = narrow }
        surface.subviews.first?.frame = surface.bounds
        resizeHandle.frame = NSRect(x: surface.bounds.width - 12, y: 16, width: 12,
                                    height: max(0, surface.bounds.height - 32))
    }
    private func widthLimit(_ screen: NSScreen) -> CGFloat {
        let available = screen.visibleFrame.width - 2 * SidebarSpace.gap
        if inbox.mini { return available - MiniRail.size.width - SidebarSpace.gap }
        return inbox.pinned ? min(available, max(inbox.minimumWidth, available - 220)) : available
    }
    func resizeDrawer(_ width: CGFloat) {
        guard expanded, let screen = window.screen else { return }
        let atMinimum = !inbox.mini && width <= inbox.minimumWidth
        if inbox.atMinimum != atMinimum { inbox.atMinimum = atMinimum }
        let pending = !inbox.mini && width < inbox.minimumWidth - ResizeHandle.collapseDistance
        if inbox.willMinimize != pending { inbox.willMinimize = pending }
        let newWidth = min(max(inbox.minimumWidth, width.rounded()), widthLimit(screen))
        guard newWidth != window.frame.width else { return }
        var rect = window.frame
        rect.size.width = newWidth
        window.setFrame(rect, display: false)
        surface.frame = NSRect(origin: .zero, size: rect.size)
        layoutContent()
        UserDefaults.standard.set(Double(newWidth), forKey: "drawerWidth")
    }
    var status: NSStatusItem!
    var expanded = false
    var motion = 0
    var monitors: [Any] = []
    let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        inbox.notifications(request: false)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = BrandIcon.menu
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.toolTip = tr("Show or hide PRadar")
        inbox.badge = { [weak self] count in self?.status.button?.title = " \(count)" }
        for panel in [window, grip, rail] {
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.animationBehavior = .none
        }
        let handle = EdgeGrip(frame: NSRect(x: 0, y: 0, width: 12, height: 64))
        handle.toolTip = tr("Click or drag right to open PRadar")
        handle.open = { [weak self] in self?.show() }
        grip.contentView = handle
        grip.becomesKeyOnlyIfNeeded = true
        window.title = "PRadar"
        window.dismiss = { [weak self] in self?.hide() }
        let railArea = HoverArea(frame: CGRect(origin: .zero, size: MiniRail.size))
        railArea.hover = { [weak self] in self?.trackHover($0, rail: true) }
        rail.contentView = railArea
        rail.becomesKeyOnlyIfNeeded = true
        let material = NSVisualEffectView(frame: railArea.bounds)
        material.material = .hudWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 16
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        material.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        railArea.addSubview(material)
        let icons = NSHostingView(rootView: MiniRail(inbox: inbox, select: { [weak self] in self?.selectRail($0) }))
        icons.frame = material.bounds
        material.addSubview(icons)
        let clip = HoverArea()
        clip.hover = { [weak self] in self?.trackHover($0, rail: false) }
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        window.contentView = clip
        surface.material = .hudWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 20
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        clip.addSubview(surface)
        inbox.accountLayoutChanged = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.expanded, self.preferredWidth < ResizeHandle.formWidth else { return }
                self.show(focus: false, on: self.window.screen)
            }
        }
        let host = NSHostingView(rootView: Panel(inbox: inbox, dismiss: { [weak self] in self?.hide() }))
        host.autoresizingMask = [.width, .height]
        surface.addSubview(host)
        host.frame = surface.bounds
        resizeHandle.resize = { [weak self] width in self?.resizeDrawer(width) }
        resizeHandle.endResize = { [weak self] width, initial in
            guard let self else { return }
            self.inbox.atMinimum = false
            self.inbox.willMinimize = false
            if !self.inbox.mini, width < self.inbox.minimumWidth - ResizeHandle.collapseDistance, let screen = self.window.screen {
                UserDefaults.standard.set(Double(initial), forKey: "drawerWidth")
                self.enterMini(on: screen)
            }
        }
        resizeHandle.toolTip = tr("Drag to resize. Double-click to reset.")
        surface.addSubview(resizeHandle)
        #if !DRAWER_TEST
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
            if self?.inbox.authorizing == nil { self?.hide() }
        } as Any)
        #endif
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, event.keyCode == 53, !self.inbox.showingPinGuide, self.expanded, !self.inbox.pinned || self.inbox.mini {
                self.hide()
                return nil
            }
            return event
        } as Any)
        Trackpad.shared.onGesture = { [weak self] action in self?.handle(action) }
        placeGrip()
        #if DRAWER_TEST
        runDrawerTest()
        #else
        inbox.present = { [weak self] in self?.show() }
        if inbox.mini, let screen = NSScreen.main {
            placeRail(on: screen)
        } else if !Forge.allCases.contains(where: { $0.linked }) {
            inbox.managing = true
            show()
        } else if inbox.pinned {
            show(focus: false)
        }
        inbox.pinChanged = { [weak self] in self?.configurePin() }
        if inbox.pinned { configurePin() }
        inbox.setEdge(inbox.edgeEnabled)
        if CommandLine.arguments.contains("--check-edge") {
            print("edge active", inbox.edgeEnabled && !inbox.unavailable)
            fflush(stdout)
        }
        inbox.prepareCredentials()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.inbox.refresh() }
        #endif
    }
    func handle(_ action: Swipe.Action) {
        guard inbox.edgeEnabled else { return }
        switch action {
        case .open: if !expanded { show() }
        case .close: hide()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        layoutTimer?.invalidate()
        room.stop(wait: true)
        inbox.shutdown()
        Trackpad.shared.stop()
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if inbox.mini, let screen = rail.screen ?? NSScreen.main { placeRail(on: screen) }
        if expanded { show(focus: false) } else if !inbox.mini { placeGrip() }
    }
    func placeGrip() {
        guard !inbox.mini else { return }
        guard let frame = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        grip.setFrame(NSRect(x: frame.minX, y: frame.midY - 32, width: 12, height: 64), display: true)
        grip.orderFrontRegardless()
    }
    @objc func toggle() { if expanded && (!inbox.pinned || inbox.mini) { hide() } else { show() } }
    func show(focus: Bool = true, on selected: NSScreen? = nil) {
        let current = selected ?? (inbox.mini ? rail.screen : (expanded && inbox.pinned ? window.screen : nil))
        guard let screen = current ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let frame = screen.visibleFrame.insetBy(dx: SidebarSpace.gap, dy: 8)
        let width = min(max(inbox.minimumWidth, preferredWidth), widthLimit(screen))
        let rect = NSRect(x: inbox.mini ? rail.frame.maxX + SidebarSpace.gap : frame.minX, y: frame.minY, width: width, height: frame.height)
        grip.orderOut(nil)
        window.setFrame(rect, display: true)
        surface.frame = NSRect(x: expanded ? 0 : -width, y: 0, width: width, height: rect.height)
        layoutContent()
        expanded = true
        if focus { window.makeKeyAndOrderFront(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
        animate(to: 0)
    }
    func hide() {
        guard expanded, !inbox.showingPinGuide, !inbox.pinned || inbox.mini else { return }
        inbox.drawerHidden.send()
        expanded = false
        animate(to: -window.frame.width)
    }
    func animate(to x: CGFloat) {
        motion += 1
        let generation = motion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            surface.animator().setFrameOrigin(NSPoint(x: x, y: 0))
        } completionHandler: { [weak self] in
            guard let self, self.motion == generation, !self.expanded else { return }
            self.window.orderOut(nil)
            self.placeGrip()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func applicationDidBecomeActive(_ notification: Notification) { inbox.notifications(request: false) }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion(notification.request.content.interruptionLevel == .passive ? [.list] : [.list, .banner, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            if let raw = response.notification.request.content.userInfo["url"] as? String,
               let url = self.inbox.items.first(where: { $0.url == raw })?.link { NSWorkspace.shared.open(url) }
            else { self.show() }
            completion()
        }
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.run()

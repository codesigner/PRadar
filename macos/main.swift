import CryptoKit
import SwiftUI
import Combine
import AppKit
import UserNotifications
import OSLog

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
    var card: CardInfo? = nil
    var origin: Forge? = nil
    var forge: Forge { origin ?? (URL(string: url)?.host == Forge.github.host ? .github : .gitea) }
    var prKey: String { "\(forge.isAccount ? forge.rawValue : forge.host)/\(repo)#\(number)" }
    var link: URL? {
        guard let u = URL(string: url), forge.accepts(u) else { return nil }
        return u
    }
    // Preserve individual request IDs so existing seen/done history survives grouping.
    enum CodingKeys: String, CodingKey {
        case id, kind, title, repo, actor, author, target, url, state, number, time, excerpt, answered, card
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
    var card: CardInfo? = nil
    var origin: Forge? = nil
    var forge: Forge { origin ?? (URL(string: url)?.host == Forge.github.host ? .github : .gitea) }
    var prKey: String { "\(forge.isAccount ? forge.rawValue : forge.host)/\(repo)#\(number)" }
    var source: String { ((personal ? [tr("Direct")] : []) + groups).joined(separator: " · ") }
}

struct Snapshot: Decodable {
    let account, login, error: String
    let updated: Int
    var failedCount: Int? = nil
    var detailError: String? = nil
    let items: [Event]
    let roster: [RosterPR]
}

struct PendingNotice: Equatable {
    let id, eventID, title, subtitle, body, url: String

    let members: [String]
    init(account: String, event: Event, recipient: String? = nil) {
        members = event.requestIDs.sorted()
        eventID = event.id
        let noticeKey = event.kind == "评论提及" ? event.id : "review:" + event.prKey
        let digest = SHA256.hash(data: Data((account + "\0" + noticeKey).utf8))
        id = "pending." + Data(digest).base64EncodedString()
        title = "\(event.kindLabel) · \(event.repo) #\(event.number)"
        subtitle = event.title
        let date = Date(timeIntervalSince1970: Double(event.time))
        let relation = event.relation
        var lines = [relation + " · " + event.forge.name + " · " + date.formatted(date: .abbreviated, time: .shortened)]
        if let recipient { lines.append(recipient) }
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
        message.categoryIdentifier = "review"
        message.userInfo = ["url": url, "event": eventID, "requests": members]
        message.interruptionLevel = announce ? .active : .passive
        if announce { message.sound = .default }
        return UNNotificationRequest(identifier: id, content: message, trigger: nil)
    }
}

struct SyncProgress: Equatable {
    let label: String
    let done: Int
    let total: Int
    var text: String { total > 0 ? label + "  \(done)/\(total)" : label }
    var fraction: Double? { total > 0 ? Double(done) / Double(total) : nil }
    var percent: String { total > 0 ? "\(Int(Double(done) * 100 / Double(total)))%" : "" }

    init(_ stage: String, done: Int = 0, total: Int = 0) {
        switch stage {
        case "teams": label = tr("Loading teams")
        case "requested": label = tr("Finding review requests")
        case "reviewed": label = tr("Finding reviewed PRs")
        case "mentions": label = tr("Finding mentions")
        case "details": label = tr("Checking PRs")
        case "retrying": label = tr("Retrying") + "  \(done)/\(total)"
        case "saving": label = tr("Saving results")
        case "account": label = tr("Checking account")
        default: label = tr("Syncing…")
        }
        self.total = stage == "details" ? max(0, total) : 0
        self.done = min(max(0, done), self.total)
    }
}

final class Inbox: ObservableObject {
    private static let syncLog = Logger(subsystem: "app.pradar.mac", category: "sync")
    @Published var data: Snapshot?
    @Published var connected: [Forge] = [] {
        didSet { UserDefaults.standard.set(!connected.isEmpty, forKey: "hasAccounts") }
    }
    var sources: [Forge] { Set(connected + snapshots.keys).sorted { $0.rawValue < $1.rawValue } }
    func label(_ f: Forge) -> String {
        f.isAccount ? "@" + (names[f] ?? "") + " · " + f.host : f.name
    }
    @Published var names: [Forge:String] = [:]
    @Published var problems: [Forge:String] = [:]
    @Published var codes: [Forge:String] = [:]
    @Published var authorizing: Forge?
    @Published var waitingForCode = false
    @Published var managing = false
    private var setup: GiteaSetup?
    @Published var workers: [Forge:Worker] = [:]
    // A worker keeps its ID when sign-in resolves a platform to an account.
    @Published private var stages: [(id: UUID, progress: SyncProgress)] = []
    var syncProgress: SyncProgress { stages.last?.progress ?? SyncProgress("") }
    private func report(_ progress: SyncProgress?, for worker: Worker) {
        var next = stages.filter { $0.id != worker.id }
        if let progress { next.append((worker.id, progress)) }
        stages = next
    }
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
        guard scanning.insert(forge).inserted else { return }
        DispatchQueue.global(qos: .utility).async {
            let accounts = Worker(forge).discover()
            DispatchQueue.main.async {
                self.scanning.remove(forge)
                guard self.authorizing != forge else { return }
                if automatic && !accounts.isEmpty { self.suggested.insert(forge) }
                if !automatic || !accounts.isEmpty { self.cliOptions[forge] = accounts }
            }
        }
    }

    func connectCLI(_ forge: Forge, _ account: CLIAccount) {
        guard authorizing == nil, cliOptions[forge]?.contains(account) == true else { return }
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
                    self.connected = self.sessions.accounts
                    if self.connected.isEmpty && !self.managing { self.managing = true; self.present() }
                    for f in self.connected {
                        f.keychainPaused = false
                        self.names[f] = self.sessions.session(f)?["username"] as? String
                        if self.sessions.session(f)?["cli_user"] != nil { self.cliLinked.insert(f) }
                    }
                    if !UserDefaults.standard.bool(forKey: "cliOffered") {
                        UserDefaults.standard.set(true, forKey: "cliOffered")
                        if self.connected.isEmpty {
                            for f in Forge.allCases { self.discoverCLI(f, automatic: true) }
                        }
                    }
                    self.refresh()
                    for f in Array(self.deferredActions.keys) where self.workers[f] == nil { self.finishActions(f) }
                case .failure(LoginError.denied):
                    self.deferredActions.removeAll()
                    self.switchProtection(false)
                    self.managing = true
                    self.present()
                case .failure(let error):
                    self.deferredActions.removeAll()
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
        for forge in Array(workers.keys) { cancel(forge) }
        if !preparing { sessions.clearAll() }
    }
    var busy: Bool { preparing || !workers.isEmpty }
    var showAccounts: Bool { managing || (data == nil && !busy && connected.isEmpty) || authorizing != nil }
    var canReturnToInbox: Bool {
        authorizing == nil && (data != nil || !connected.isEmpty || (!workers.isEmpty && !names.isEmpty))
    }
    func returnToInbox() {
        managing = false
        railSelection.send(.events)
    }
    var error: String { problems.keys.compactMap { f in problems[f].map { label(f) + " · " + $0 } }.joined(separator: "\n") }
    var present: () -> Void = {}
    @Published var alerts = false
    @Published var hoverEnabled = UserDefaults.standard.object(forKey: "gripHover") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hoverEnabled, forKey: "gripHover") }
    }
    @Published var showAvatars = UserDefaults.standard.object(forKey: "avatars") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showAvatars, forKey: "avatars") }
    }
    var openSettings: () -> Void = {}
    var openAccounts: () -> Void = {}
    @Published var shortcutUnavailable = false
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
    var canPin: Bool { !side.horizontal }

    func togglePin() {
        guard canPin else { return }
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
            if !pinned { updateWindowAccess(trusted: false) }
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
    @Published var platform: Forge? { didSet { repository = nil } }
    @Published var repository: String?
    @Published var prefs = RadarOptions.load() {
        didSet {
            prefs.save()
            if oldValue.display != prefs.display { displayChanged() }
            if oldValue.interval != prefs.interval { intervalChanged() }
            if oldValue.muted != prefs.muted || oldValue.until != prefs.until {
                badge(pending)
                updateNotices()
            }
        }
    }
    @Published var side: DockSide = .left {
        didSet {
            if !canPin && pinned { pinned = false }
        }
    }
    @Published var docking = DockPreferences.load() { didSet { docking.save() } }
    var chooseSide: (DockSide?) -> Void = { _ in }
    var grabPoint: CGPoint?
    var dockDrag: (CGPoint, Bool) -> Void = { _,_ in }
    var minimumSize: CGFloat { side.horizontal ? 300 : minimumWidth }
    var displayChanged: () -> Void = {}
    var intervalChanged: () -> Void = {}
    @Published var displays = NSScreen.screens
    var details = [String:(Date, Details)]()
    @Published var previewID: String?
    let keys = PassthroughSubject<UInt16, Never>()
    let showUpdates = PassthroughSubject<Void, Never>()
    let updates = ReleaseCheck()
    @Published var nextSync = Date()
    func matches(_ f: Forge) -> Bool { platform == nil || platform == f || platform == f.platform }
    var repositories: [String] {
        Set(items.filter { matches($0.forge) }.map(\.repo) + roster.filter { matches($0.forge) }.map(\.repo)).sorted()
    }
    func snoozed(_ e: Event) -> Bool {
        !handled(e) && e.requestIDs.subtracting(done).allSatisfy { prefs.until[$0] != nil }
    }
    func active(_ e: Event) -> Bool { !handled(e) && !snoozed(e) && !prefs.isMuted(e.forge, e.repo) }
    func deferEvent(_ e: Event, to date: Date?) {
        var updated = prefs
        for id in e.requestIDs { updated.until[id] = date }
        prefs = updated
    }
    func tick(_ now: Date = Date()) {
        let due = items.filter { e in
            snoozed(e) && e.requestIDs.contains { (prefs.until[$0] ?? .distantFuture) <= now }
        }
        if prefs.until.values.contains(where: { $0 <= now }) {
            var updated = prefs
            updated.until = updated.until.filter { $0.value > now }
            // Rebuild notifications once, with at most one audible reminder.
            waking = due.first(where: { !prefs.isMuted($0.forge, $0.repo) })?.id
            prefs = updated
            waking = nil
        }
        if wasQuiet != prefs.quiet(now) {
            wasQuiet = prefs.quiet(now)
            objectWillChange.send()
            updateNotices()
        }
    }
    private var waking: String?
    private var wasQuiet = false
    var multiplePlatforms: Bool { sources.count > 1 }
    var visibleItems: [Event] {
        prefs.sorted(items.filter { matches($0.forge) && (repository == nil || $0.repo == repository) && !prefs.isMuted($0.forge, $0.repo) })
    }
    var visibleRoster: [RosterPR] {
        roster.filter { matches($0.forge) && (repository == nil || $0.repo == repository) && !prefs.isMuted($0.forge, $0.repo) }
    }
    func countPending(_ source: Forge?) -> Int {
        items.reduce(0) { total, e in
            total + ((source == nil || e.forge == source || e.forge.platform == source) && active(e) ? 1 : 0)
        }
    }
    var pending: Int { countPending(nil) }
    func handled(_ e: Event) -> Bool { e.answered || e.requestIDs.isSubset(of: done) }
    @Published private(set) var readIDs = Set<String>()
    func unread(_ e: Event) -> Bool {
        !handled(e) && e.requestIDs.contains { !readIDs.contains($0) && !done.contains($0) }
    }
    func markRead(_ events: [Event], read: Bool = true) {
        guard !events.isEmpty else { return }
        for (forge, entries) in Dictionary(grouping: events, by: \.forge) {
            guard let snapshot = snapshots[forge] else { continue }
            let key = "read." + snapshot.account
            var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
            let changed = Set(entries.flatMap(\.requestIDs))
            if read { ids.formUnion(changed) } else { ids.subtract(changed) }
            UserDefaults.standard.set(Array(ids), forKey: key)
        }
        reloadReadIDs()
    }
    private func reloadReadIDs() {
        readIDs = Set(snapshots.values.flatMap { UserDefaults.standard.stringArray(forKey: "read." + $0.account) ?? [] })
    }
    func open(_ event: Event) {
        if let url = event.link, NSWorkspace.shared.open(url) { markRead([event]) }
    }
    var gripState: GripState {
        if !error.isEmpty || locked { return .error }
        let pending = items.filter(active)
        if pending.isEmpty { return .idle }
        let fresh = pending.filter(unread)
        if fresh.contains(where: { $0.kind == "评论提及" }) { return .mention }
        if fresh.contains(where: { $0.kinds.contains("个人邀请") || $0.kinds.contains("重新评审") }) { return .direct }
        return .pending
    }
    func toggle(_ e: Event) {
        guard let snapshot = snapshots[e.forge], !e.answered else { return }
        markRead([e])
        let key = "done." + snapshot.account
        var local = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if e.requestIDs.isSubset(of: local) { local.subtract(e.requestIDs) } else { local.formUnion(e.requestIDs) }
        UserDefaults.standard.set(Array(local), forKey: key)
        combine()
        if e.requestIDs.contains(where: { prefs.until[$0] != nil }) { deferEvent(e, to: nil) }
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
        if let worker = workers.removeValue(forKey: forge) {
            report(nil, for: worker)
            worker.stop()
        }
        if authorizing == forge { authorizing = nil }
        codes[forge] = nil
    }
    func disconnect(_ forge: Forge) {
        cancel(forge)
        deferredActions[forge] = nil
        do { try sessions.remove(forge) } catch { pauseStorage(forge, error); return }
        forge.keychainPaused = false
        platform = nil
        details.removeAll()
        previewID = nil
        connected = sessions.accounts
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
        if manual { nextSync = Date().addingTimeInterval(Double(prefs.interval)) }
        notifications(request: false)
        syncAccounts(manual: manual)
    }
    func syncAccounts(manual: Bool) {
        for f in connected where workers[f] == nil {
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
        report(SyncProgress("account"), for: worker)
        problems[f] = nil
        DispatchQueue.global(qos: .utility).async {
            do {
                guard DispatchQueue.main.sync(execute: { self.workers[f]?.id == worker.id }) else { return }
                try worker.run(login: login, includePrivate: includePrivate, session: session) { message in
                    DispatchQueue.main.async {
                        guard let f = self.workers.first(where: { $0.value === worker })?.key else { return }
                        self.receive(message, from: f)
                    }
                }
            } catch {}
            let reason = "worker"
            DispatchQueue.main.async {
                guard let f = self.workers.first(where: { $0.value === worker })?.key else { return }
                self.receive(["failure":reason], from:f)
            }
        }
    }
    func receive(_ message: [String:Any], from forge: Forge) {
        // Intermediate frames must never complete or cancel a live sync.
        if let code = message["diagnostic"] as? String {
            if let op = message["operation"] as? String, let pr = message["pr"] as? Int, pr > 0,
               ["timeline", "comments", "reviews", "detail"].contains(op) {
                let attempt = message["attempt"] as? Int ?? 1
                let page = message["page"] as? Int ?? 1
                let reason = ["timeout", "cli_timeout", "access", "auth", "rate", "not_found",
                              "server_error", "connection", "dns", "tls", "cli_auth", "invalid_response"]
                    .contains(code) ? code : "request"
                Self.syncLog.warning("pr=\(pr, privacy: .public) op=\(op, privacy: .public) page=\(page, privacy: .public) attempt=\(attempt, privacy: .public) code=\(reason, privacy: .public)")
            }
            return
        }
        if let stage = message["progress"] as? String {
            if let worker = workers[forge] {
                report(SyncProgress(stage, done: message["done"] as? Int ?? 0,
                                    total: message["total"] as? Int ?? 0), for: worker)
            }
            return
        }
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
            let account = Forge.account(session) ?? forge
            if account != forge {
                cancel(account)
                workers[account] = workers.removeValue(forKey: forge)
            }
            connected = sessions.accounts
            if session["cli_user"] != nil { cliLinked.insert(account) }
            else { cliLinked.remove(account) }
            names[account] = session["username"] as? String
            codes[forge] = nil
            if authorizing == forge {
                authorizing = nil
                returnToInbox()
                present()
            }
            return
        }
        let wasLogin = authorizing == forge
        cancel(forge)
        if let raw = message["snapshot"],
           let bytes = try? JSONSerialization.data(withJSONObject: raw),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: bytes),
           snapshot.account == forge.rawValue {
            apply(snapshot, from: forge)
        } else {
            let failure = message["failure"] as? String ?? "network"
            if wasLogin && forge == .gitea && failure == "discovery" {
                openSetup()
                return
            } else {
                problems[forge] = problem(failure)
            }
        }
        finishActions(forge)
        if wasLogin { present() }
    }
    func problem(_ code: String) -> String {
        switch code {
        case "cli_missing": return tr("CLI not found. Install gh or gt and restart PRadar.")
        case "cli_timeout": return tr("The CLI timed out. Retry when the connection is stable.")
        case "cli_identity": return tr("The active CLI account changed. Switch back or reconnect.")
        case "cli_auth": return tr("CLI authentication failed. Sign in again using gh or gt.")
        case "timeout": return tr("Server response timed out. Retry later.")
        case "tls": return tr("TLS connection failed. Check the server certificate.")
        case "dns": return tr("Cannot resolve server name. Check DNS or VPN.")
        case "connection": return tr("Connection failed. Check your network or VPN.")
        case "server", "server_error": return tr("Server error (5xx). Retry later.")
        case "not_found": return tr("Resource unavailable (404). Check the address and access.")
        case "cache": return tr("Cannot read or save the local cache. Check disk space and file access.")
        case "worker": return tr("Sync process failed. Check the bundled Python files.")
        case "cli_launch": return tr("Could not start the CLI. Check its installation.")
        case "cli_failed": return tr("CLI request failed. Try again later.")
        case "invalid_response": return tr("Unexpected server response.")
        case "request": return tr("API request failed. Try again later.")
        case "unexpected": return tr("Sync failed. Try again later.")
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
    func apply(_ value: Snapshot, from source: Forge? = nil) {
        let f: Forge = source ?? (value.account.hasPrefix("github.com-") ? .github : .gitea)
        if f.isAccount { removeNotices(for: f.platform, keeping: []) }
        if f.isAccount && f.platform == .gitea {
            let defaults = UserDefaults.standard
            let prefix = value.account + "/"
            for kind in ["read.", "seen.", "done."] {
                let key = kind + value.account
                if let old = defaults.stringArray(forKey: key), old.contains(where: { !$0.hasPrefix(prefix) }) {
                    defaults.set(old.map { $0.hasPrefix(prefix) ? $0 : prefix + $0 }, forKey: key)
                }
            }
        }
        names[f] = value.login
        let normalized = value.items.map { original -> Event in
            var item = original
            item.origin = f
            if f.isAccount || f == .github { item.id = value.account + "/" + item.id }
            return item
        }
        snapshots[f] = Snapshot(account: value.account, login: value.login, error: value.error,
                                updated: value.updated, items: Event.grouped(normalized), roster: value.roster.map { original in
                                    var pr = original
                                    pr.origin = f
                                    return pr
                                })
        if let failed = value.failedCount, failed > 0 {
            let summary = String(format: tr("PRs that failed to load: %ld. Retrying automatically."), failed)
            problems[f] = summary + (value.detailError.map { " " + problem($0) } ?? "")
        } else {
            problems[f] = value.error.isEmpty ? nil : problem(value.error)
        }
        let defaults = UserDefaults.standard
        let key = "seen." + value.account
        let previous = defaults.stringArray(forKey: key)
        let seen = Set(previous ?? [])
        let handled = Set(defaults.stringArray(forKey: "done." + value.account) ?? [])
        let newest = normalized.filter {
            !prefs.isMuted(f, $0.repo) && !$0.answered && !handled.contains($0.id) && !seen.contains($0.id)
        }.max { $0.time < $1.time }
        let announceID = value.updated > 0 && previous != nil ? newest.flatMap { fresh in
            snapshots[f]?.items.first { $0.requestIDs.contains(fresh.id) }?.id
        } : nil
        if announceID != nil && !prefs.quiet(Date()) { showCurrent += 1 }
        if value.updated > 0 { defaults.set(normalized.map(\.id), forKey: key) }
        combine(announceID: announceID)
        finishActions(f)
    }
    func combine(announceID: String? = nil) {
        details = details.filter { $0.value.0 > Date() }
        reloadReadIDs()
        let parts = sources.compactMap { snapshots[$0] }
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
    private var deferredActions = [Forge:[(String,Set<String>,String)]]()

    // A notification can launch the app before its account has loaded. Never
    // match by URL alone as another identity may be reviewing the same PR.
    func respond(_ action: String, id: String, members: Set<String>) {
        guard let separator = id.firstIndex(of: "/") else { present(); return }
        let account = Forge(rawValue: String(id[..<separator]))
        if snapshots[account] == nil && (preparing || workers[account] != nil) {
            deferredActions[account, default: []].append((id, members, action))
            return
        }
        guard let item = snapshots[account]?.items.first(where: { $0.id == id && $0.requestIDs == members }) else {
            present()
            return
        }
        switch action {
        case "later": if active(item) { deferEvent(item, to: Date().addingTimeInterval(3600)) }
        case "done": if active(item) { toggle(item) }
        case "open", UNNotificationDefaultActionIdentifier: open(item)
        default: break
        }
    }
    private func finishActions(_ account: Forge) {
        for (id, members, action) in deferredActions.removeValue(forKey: account) ?? [] {
            respond(action, id: id, members: members)
        }
    }

    func pendingNotices(for forge: Forge) -> [PendingNotice] {
        guard let snapshot = snapshots[forge] else { return [] }
        return snapshot.items.filter(active).sorted { $0.time < $1.time }
            .map { PendingNotice(account: snapshot.account, event: $0, recipient: forge.isAccount ? label(forge) : nil) }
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
        for forge in sources {
            // A second account may still be loading. Only reconcile a known snapshot.
            guard let snapshot = snapshots[forge], snapshot.updated > 0 else { continue }
            let notices = pendingNotices(for: forge)
            removeNotices(for: forge, keeping: Set(notices.map(\.id)))
            if prefs.quiet(Date()) {
                for notice in notices { posted[notice.id] = notice }
                continue
            }
            for notice in notices where posted[notice.id] != notice {
                posted[notice.id] = notice
                center.add(notice.request(announce: notice.eventID == (announceID ?? waking))) { error in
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
    @State private var cardHovered = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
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
    private var timestamp: some View { ShortTime(time: e.time) }
    @ViewBuilder private var indicator: some View {
        if inbox.unread(e) {
            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                .accessibilityLabel(tr("Unread")).help(tr("Unread"))
        }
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
            HStack(spacing: inbox.slim ? 2 : 6) { indicator; badge; Spacer(minLength: 0); timestamp }
            HStack(spacing: 6) { repository; Spacer(minLength: 0); closed }
        } else {
            HStack(spacing: 8) {
                indicator
                badge
                repository
                Spacer(minLength: 0)
                closed
                timestamp.fixedSize()
            }
        }
    }
    private var footer: some View {
        HStack(spacing: 5) {
            if inbox.showAvatars && !inbox.iconsOnly {
                AuthorAvatar(url: e.card?.imageURL(for: e.forge), author: e.author)
            }
            Text(verbatim: "@" + e.author).lineLimit(1).truncationMode(.middle)
                .help(tr("Author") + " " + e.author)
            Spacer(minLength: 0)
            if !done { SnoozeMenu(inbox: inbox, event: e) }
            if e.answered {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .help(e.kind == "评论提及" ? tr("Handled by approval") : tr("Review submitted"))
            } else {
                let name = done ? tr("Reopen") : tr("Mark done")
                Button { inbox.toggle(e) } label: {
                    Image(systemName: done ? "arrow.uturn.backward.circle" : "checkmark.circle")
                        .font(.title3).frame(width: 23, height: 23).contentShape(Rectangle())
                }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                    .foregroundStyle(cardHovered ? Color.accentColor : Color.secondary)
                    .opacity(cardHovered || done || differentiate ? 1 : 0.65)
            }
        }.font(.callout).foregroundStyle(.secondary)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: inbox.narrow ? 6 : 8) {
            metadata.font(.system(size: 12, weight: .medium))
            Button {
                inbox.open(e)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(e.title).font(.system(size: inbox.iconsOnly ? 13 : inbox.narrow ? 14 : 15, weight: .semibold)).lineLimit(inbox.iconsOnly ? 4 : nil)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if !inbox.iconsOnly { Image(systemName: "arrow.up.right").font(.caption).fixedSize() }
                }.foregroundColor(hovered ? .accentColor : .primary)
            }.buttonStyle(.plain).onHover { hovered = $0 }.help(inbox.iconsOnly ? [e.title, e.excerpt].compactMap { $0 }.joined(separator: "\n") : tr("Open in browser"))
            if !inbox.iconsOnly {
                if let excerpt = e.excerpt {
                    Text(verbatim: excerpt).lineLimit(3).font(.callout).foregroundStyle(.secondary)
                        .padding(.leading, 8).overlay(alignment: .leading) {
                            Capsule().fill(Color.teal.opacity(0.6)).frame(width: 2)
                        }
                }
                if e.actor != e.author || e.kind == "团队邀请" || !e.invitations.isEmpty {
                    Text(verbatim: e.relation).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).help(e.relation)
                }
                if let info = e.card { ChangeSummary(info: info) }
            }
            if inbox.multiplePlatforms {
                Text(verbatim: inbox.label(e.forge)).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
            }
            if inbox.snoozed(e), let when = e.requestIDs.compactMap({ inbox.prefs.until[$0] }).min() {
                Label(when.formatted(), systemImage: "clock").font(.caption).foregroundStyle(.orange)
            }
            footer
        }.padding(inbox.slim ? 8 : inbox.narrow ? 11 : 14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.07)))
        .onHover { cardHovered = $0 }
        .contextMenu {
            Button(tr("Open in browser")) { inbox.open(e) }
            Button(tr("Preview")) { inbox.previewID = e.id }
            Button(tr("Mute repository")) { inbox.prefs.muted.insert(RadarOptions.key(e.forge, e.repo)) }
            if !done {
                Button(inbox.unread(e) ? tr("Mark as read") : tr("Mark as unread")) {
                    inbox.markRead([e], read: inbox.unread(e))
                }
            }
            if !e.answered { Button(done ? tr("Reopen") : tr("Mark done")) { inbox.toggle(e) } }
        }
    }
}

struct RosterCard: View {
    let pr: RosterPR
    let showAvatars: Bool
    let narrow: Bool
    let slim: Bool
    var body: some View {
        let author = tr("Author") + " " + pr.author
        VStack(alignment: .leading, spacing: narrow ? 7 : 9) {
            HStack(spacing: 6) {
                RepositoryLine(forge: pr.forge, repo: pr.repo, number: pr.number)
                Spacer(minLength: 0)
                if !narrow {
                    if !slim { Text(tr("Updated")).fixedSize() }
                    ShortTime(time: pr.updated)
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
                if !narrow {
                    if showAvatars { AuthorAvatar(url: pr.card?.imageURL(for: pr.forge), author: pr.author) }
                    Text(author).lineLimit(1).foregroundStyle(.secondary).help(author)
                }
                Spacer(minLength: 0)
                if pr.reviewed {
                    if slim { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help(tr("Reviewed")).accessibilityLabel(tr("Reviewed")) }
                    else { Label(tr("Reviewed"), systemImage: "checkmark.circle").foregroundStyle(.green).fixedSize() }
                }
            }.font(.callout)
            if let info = pr.card { ChangeSummary(info: info) }
            if narrow {
                HStack(spacing: 5) {
                    if showAvatars { AuthorAvatar(url: pr.card?.imageURL(for: pr.forge), author: pr.author) }
                    Text(slim ? "@" + pr.author : author).lineLimit(1).help(author)
                    Spacer(minLength: 0)
                    if !slim { Text(tr("Updated")).fixedSize() }
                    ShortTime(time: pr.updated)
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
        let horizontal = inbox.side.horizontal
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 3)) : AnyLayout(VStackLayout(spacing: 3))
        layout {
            ForEach(RailAction.allCases, id: \.self) { action in
                if action == .expand {
                    if horizontal { Divider().frame(height: 26).padding(.horizontal, 2) }
                    else { Divider().frame(width: 26).padding(.vertical, 2) }
                }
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
        }.frame(width: horizontal ? Self.size.height : Self.size.width, height: horizontal ? Self.size.width : Self.size.height)
    }
}

class HoverArea: NSView {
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

struct SyncStatus: View {
    let progress: SyncProgress
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: BrandIcon.app).resizable().frame(width: 60, height: 60)
            Text(progress.text).multilineTextAlignment(.center).monospacedDigit()
            ProgressView(value: progress.fraction).progressViewStyle(.linear)
                .accessibilityLabel(Text(progress.text))
            if progress.total > 0 { Text(progress.percent).font(.callout).monospacedDigit() }
        }.padding(.horizontal, 8).frame(maxWidth: 320)
    }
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
    @State private var selected: String?
    private var rows: [ReviewRow] {
        showingRoster ? inbox.visibleRoster.map(ReviewRow.init) : filtered.map(ReviewRow.init)
    }
    private func key(_ code: UInt16, _ proxy: ScrollViewProxy) {
        let list = rows
        guard !list.isEmpty else { return }
        let current = list.firstIndex { $0.id == (inbox.previewID ?? selected) }
        let index = current ?? 0
        let row = list[index]
        if code == 125 || code == 126 {
            let next = current == nil ? 0 : min(list.count - 1, max(0, index + (code == 125 ? 1 : -1)))
            inbox.previewID = nil
            selected = list[next].id
            proxy.scrollTo(list[next].id)
        } else if code == 49 {
            selected = row.id
            inbox.previewID = inbox.previewID == row.id ? nil : row.id
        } else if current != nil {
            inbox.previewID = nil
            if code == 36 || code == 76 { row.open(inbox) }
            if code == 2, let event = row.event, !inbox.handled(event) {
                inbox.toggle(event)
                selected = rows.isEmpty ? nil : rows[min(index, rows.count - 1)].id
            }
        }
    }
    var filtered: [Event] {
        inbox.visibleItems.filter { e in
            (kind == "全部类型" || e.kinds.contains(kind)) && (tab == 2 || (tab == 3 ? inbox.snoozed(e) : tab == 0 ? inbox.active(e) : inbox.handled(e)))
        }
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
    private var more: some View {
        Menu {
            Button(tr("Accounts")) { inbox.openAccounts() }
            Button(tr("Settings") + "…") { inbox.openSettings() }.keyboardShortcut(",")
            Divider()
            PauseMenu(inbox: inbox)
            Button(tr("Mark all as read")) { inbox.markRead(inbox.items) }
                .disabled(!inbox.items.contains(where: inbox.unread))
            Button(inbox.alerts ? tr("Notification settings") : tr("Enable desktop notifications")) {
                inbox.notifications(request: true)
            }
            Divider()
            Button(tr("Quit")) { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 16))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("More")).accessibilityLabel(tr("More"))
    }
    private var filteredQueue: Bool {
        inbox.repository != nil || inbox.platform != nil || (!showingRoster && kind != "全部类型")
    }
    private var filterMenu: some View {
        Menu {
            if inbox.multiplePlatforms {
                Picker(tr("Platform"), selection: $inbox.platform) {
                    Text(tr("All")).tag(nil as Forge?)
                    if inbox.sources.count > 2 && Set(inbox.sources.map(\.platform)).count > 1 {
                        ForEach(Forge.allCases) { source in
                            Text(source.name + " · " + String(inbox.countPending(source))).tag(Optional(source))
                        }
                    }
                    ForEach(inbox.sources) { source in
                        Text(inbox.label(source) + " · " + String(inbox.countPending(source))).tag(Optional(source))
                    }
                }.pickerStyle(.inline)
                Divider()
            }
            Menu(tr("Repository")) {
                Picker(tr("Repository"), selection: $inbox.repository) {
                    Text(tr("All")).tag(nil as String?)
                    ForEach(inbox.repositories, id: \.self) { repo in Text(verbatim: repo).tag(Optional(repo)) }
                }.pickerStyle(.inline)
            }
            if !showingRoster {
                Menu(tr("Sort")) {
                    Picker(tr("Sort"), selection: $inbox.prefs.order) {
                        Text(tr("Newest first")).tag(0)
                        Text(tr("Smart priority")).tag(1)
                        Text(tr("Oldest first")).tag(2)
                        Text(tr("Repository")).tag(3)
                    }.pickerStyle(.inline)
                }
                Picker(tr("Events"), selection: $tab) {
                    Text(tr("Pending")).tag(0)
                    Text(tr("Done")).tag(1)
                    Text(tr("Snoozed") + " · " + String(inbox.visibleItems.filter(inbox.snoozed).count)).tag(3)
                    Text(tr("All")).tag(2)
                }.pickerStyle(.inline)
                Divider()
                Picker(tr("All types"), selection: $kind) {
                    ForEach(["全部类型","个人邀请","团队邀请","重新评审","评论提及"], id: \.self) {
                        Text(eventName($0)).tag($0)
                    }
                }.pickerStyle(.inline)
            }
            Button(tr("Reset filters")) { tab = 0; kind = "全部类型"; inbox.platform = nil }
        } label: {
            Image(systemName: filteredQueue || tab != 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 16))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("Filters")).accessibilityLabel(tr("Filters"))
    }
    private var queues: some View {
        let title = tab == 0 ? tr("Pending") : tab == 1 ? tr("Done") : tab == 3 ? tr("Snoozed") : tr("All")
        let count = filtered.count
        return VStack(spacing: 5) {
            HStack(spacing: 5) {
                if inbox.iconsOnly {
                    iconTab(title, tab == 0 ? "clock" : tab == 1 ? "checkmark" : "tray", count, selected: !showingRoster) { showingRoster = false }
                    iconTab(tr("Review list"), "list.bullet", inbox.visibleRoster.count, selected: showingRoster) { showingRoster = true }
                } else {
                    Picker(tr("Queue"), selection: $showingRoster) {
                        Text(title + " \(count)").tag(false)
                        Text(tr("Review list") + " \(inbox.visibleRoster.count)").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                filterMenu
            }
            if filteredQueue || (!showingRoster && tab != 0) {
                Button {
                    inbox.platform = nil; kind = "全部类型"; tab = 0
                } label: {
                    HStack {
                        Text([inbox.repository, inbox.platform.map(inbox.label), showingRoster || kind == "全部类型" ? nil : eventName(kind),
                              !showingRoster && tab != 0 ? title : nil].compactMap { $0 }.joined(separator: " · "))
                            .lineLimit(1)
                        Image(systemName: "xmark.circle.fill")
                    }.font(.caption)
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor).help(tr("Reset filters"))
            }
        }.padding(.bottom, 9)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: inbox.slim ? 6 : inbox.narrow ? 9 : 12) {
                if inbox.showAccounts && inbox.canReturnToInbox {
                    Button(action: inbox.returnToInbox) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                            Text(tr("Back to inbox"))
                        }.font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                            .padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.borderedProminent).layoutPriority(1)
                } else {
                    BrandIcon.logo.accessibilityHidden(true).overlay { DragHeader(inbox: inbox) }
                    if !inbox.iconsOnly { Text(tr("PRadar")).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1).overlay { DragHeader(inbox: inbox) } }
                }
                DragHeader(inbox: inbox).frame(minWidth: 6, maxWidth: .infinity).frame(height: 28)
                if inbox.shortcutUnavailable {
                    Button(action: inbox.openSettings) { Image(systemName: "keyboard.badge.ellipsis").foregroundStyle(.orange) }
                        .help(tr("Shortcut unavailable. Choose another combination."))
                }
                if inbox.canPin {
                    Button(action: inbox.togglePin) {
                        Image(systemName: inbox.pinned ? "pin.fill" : "pin")
                            .foregroundStyle(inbox.pinned ? Color.accentColor : Color.primary)
                    }.help(inbox.pinned ? tr("Unpin sidebar") : tr("Pin sidebar"))
                        .accessibilityLabel(inbox.pinned ? tr("Unpin sidebar") : tr("Pin sidebar"))
                }
                if !inbox.pinned {
                    Button(action: dismiss) { Image(systemName: "chevron." + inbox.side.direction + ".2") }.help(tr("Hide sidebar (Esc)"))
                }
                more
            }.buttonStyle(.borderless).padding(.bottom, inbox.narrow ? 10 : 15)
            if inbox.atMinimum {
                Label(inbox.willMinimize ? tr("Release for compact mode") : tr("Drag farther to collapse"), systemImage: "arrow." + inbox.side.direction)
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
                AccountView(inbox: inbox).frame(maxWidth: inbox.side.horizontal ? 540 : .infinity).disabled(inbox.preparing)
            } else {
            queues
            if !inbox.error.isEmpty {
                VStack(alignment: .leading) {
                    Label(inbox.error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(3).help(inbox.error)
                    HStack {
                        Button(tr("Retry")) { inbox.refresh(manual: true) }.disabled(inbox.busy)
                        Text(inbox.nextSync, style: .timer).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.bottom, 8)
            }
            Divider()
            if showingRoster ? inbox.visibleRoster.isEmpty : filtered.isEmpty {
                VStack(spacing: 12) {
                    if inbox.busy {
                        SyncStatus(progress: inbox.syncProgress)
                    } else {
                        if inbox.error.isEmpty { Image(nsImage: BrandIcon.app).resizable().frame(width: 60, height: 60) }
                        else { Image(systemName: "wifi.exclamationmark").font(.largeTitle) }
                        Text(!inbox.error.isEmpty ? tr("Waiting to retry") : showingRoster ? tr("No other PRs to review") : tab == 0 && !filteredQueue ? tr("You're all caught up") : tr("No matching events"))
                    }
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(rows, id: \.id) { row in
                                Group {
                                    if let event = row.event {
                                        Card(inbox: inbox, e: event)
                                    } else if let pr = row.roster {
                                        RosterCard(pr: pr, showAvatars: inbox.showAvatars && !inbox.iconsOnly, narrow: inbox.narrow, slim: inbox.slim)
                                            .contextMenu {
                                                Button(tr("Preview")) { inbox.previewID = row.id }
                                                Button(tr("Mute repository")) { inbox.prefs.muted.insert(RadarOptions.key(row.forge, row.repo)) }
                                            }
                                    }
                                }.modifier(ReviewInteraction(inbox: inbox, row: row, selected: selected == row.id)).id(row.id)
                            }
                        }.padding(.vertical, 12).padding(.horizontal, 2)
                    }.id(showingRoster).id(inbox.platform)
                    .onReceive(inbox.keys) { key($0, proxy) }
                }
            }
            }
            if inbox.busy && !rows.isEmpty {
                ProgressView(value: inbox.syncProgress.fraction).progressViewStyle(.linear)
                    .accessibilityLabel(Text(inbox.syncProgress.text))
            } else { Divider() }
            HStack {
                if inbox.busy {
                    Text(inbox.syncProgress.text).monospacedDigit().truncationMode(.middle)
                        .help(inbox.syncProgress.text)
                }
                else if let d = inbox.data, d.updated > 0 {
                    let date = Date(timeIntervalSince1970: Double(d.updated))
                    if inbox.iconsOnly { Text(date, style: .time).help(tr("Last sync") + " " + date.formatted()) }
                    else { Text(tr("Last sync") + " " + date.formatted(date: .omitted, time: .standard)) }
                }
                Spacer()
                Button { inbox.refresh(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(inbox.busy).help(tr("Refresh"))
                Button(action: inbox.openSettings) { UpdateIcon(updates: inbox.updates) }
                    .buttonStyle(.borderless).help(tr("Settings"))
            }.font(.callout).lineLimit(1).foregroundStyle(.secondary).padding(.top, 10)
        }.padding(.horizontal, inbox.slim ? 8 : inbox.narrow ? 12 : 16).padding(.vertical, 12).frame(minWidth: ResizeHandle.minimumWidth, minHeight: inbox.side.horizontal ? 300 : 360)
        .alert(tr("Make room for PRadar?"), isPresented: $inbox.showingPinGuide) {
            Button(tr("Open Accessibility Settings"), action: WindowRoom.openAccessibilitySettings)
            Button(tr("Not Now"), role: .cancel) {}
        } message: {
            Text(tr("Enable PRadar in Accessibility so it can move and resize other windows when pinned. If PRadar is missing, click + and select it in Applications. Without access, the sidebar stays on top."))
        }
        .onReceive(inbox.drawerHidden) { selected = nil; inbox.previewID = nil }
        .onChange(of: showingRoster) { _ in selected = nil; inbox.previewID = nil }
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
    static func defaultHeight(_ screen: NSScreen?) -> CGFloat {
        ((screen?.visibleFrame.height ?? 850) * 0.85).rounded()
    }
    var resize: (CGFloat) -> Void = { _ in }
    var resetHeight: (() -> Void)?
    static let minimumWidth: CGFloat = 160
    static let formWidth: CGFloat = 240
    static let collapseDistance: CGFloat = 32
    var endResize: (CGFloat, CGFloat) -> Void = { _, _ in }
    var side: DockSide = .left { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    private func position(_ event: NSEvent) -> CGFloat {
        side.inward(window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow)
    }
    private var initialWidth: CGFloat = 0
    private var offset: CGFloat?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: side.horizontal ? .resizeUpDown : .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            offset = nil
            if side.horizontal, let resetHeight { resetHeight() }
            else { resize(Self.defaultWidth) }
        } else {
            initialWidth = side.length(window.frame.size)
            offset = initialWidth - position(event)
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if let offset { resize(position(event) + offset) }
    }
    override func mouseUp(with event: NSEvent) {
        if let offset { endResize(position(event) + offset, initialWidth) }
        offset = nil
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.55).setFill()
        let w: CGFloat = side.horizontal ? 46 : 3
        let h: CGFloat = side.horizontal ? 3 : 46
        NSBezierPath(roundedRect: NSRect(x: bounds.midX-w/2, y: bounds.midY-h/2,
                                        width: w, height: h), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

final class DrawerPanel: NSPanel {
    // AppKit draws native button rings outside SwiftUI's view layer.
    // Keep keyboard traversal and the field editor's focus feedback intact.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let view = responder as? NSView, view is NSButton || view is NSSegmentedControl {
            view.focusRingType = .none
        }
        return super.makeFirstResponder(responder)
    }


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

enum GripState {
    case idle, pending, direct, mention, error
    var tint: NSColor {
        switch self {
        case .idle: return .gray
        case .pending: return .systemBlue
        case .direct: return .systemPurple
        case .mention: return .systemOrange
        case .error: return .systemRed
        }
    }
}

final class EdgeGrip: HoverArea {
    var state: GripState = .idle { didSet { if oldValue != state { needsDisplay = true } } }
    var nearby = false { didSet { needsDisplay = true } }
    func pulse() {
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        let flash = CABasicAnimation(keyPath: "opacity")
        flash.fromValue = 1; flash.toValue = 0.35; flash.autoreverses = true; flash.duration = 0.32
        layer?.add(flash, forKey: "new-event")
    }
    // When the grip reappears under a stationary pointer, wait for a fresh entry.
    var waitForExit = false
    var open: () -> Void = {}
    var side: DockSide = .left { didSet { needsDisplay = true } }
    private var start: CGFloat = 0
    private var pulled = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        start = side.inward(NSEvent.mouseLocation)
        pulled = false
    }
    override func mouseDragged(with event: NSEvent) {
        if !pulled && side.inward(NSEvent.mouseLocation) - start > 8 {
            pulled = true
            open()
        }
    }
    override func mouseUp(with event: NSEvent) { if !pulled { open() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(nearby ? 0.75 : state == .idle ? 0.26 : 0.55).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        (state == .idle ? NSColor.white : state.tint).setFill()
        let inset: CGFloat = nearby ? 3 : 4
        NSBezierPath(roundedRect: bounds.insetBy(dx: side.horizontal ? 14 : inset, dy: side.horizontal ? inset : 14), xRadius: 3, yRadius: 3).fill()
        if state == .error || state == .mention || state == .direct {
            NSBezierPath(ovalIn: NSRect(x: side.horizontal ? 52 : 3, y: side.horizontal ? 3 : 52, width: 6, height: 6)).fill()
        }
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
    private let leftHandle = ResizeHandle(), rightHandle = ResizeHandle()
    private let room = WindowRoom()
    private var layoutTimer: Timer?
    private var dragMonitor: Any?
    private var dragged = false
    var mouseButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    let shortcut = SidebarShortcut()
    private var subscriptions = Set<AnyCancellable>()
    private var preferences: NSWindow?
    private var menus = 0
    private var hoverTimer: Timer?
    private var outsideSince: TimeInterval?
    var previewing: Bool { hoverTimer != nil }
    func stopPreview() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        outsideSince = nil
    }
    func startPreview() {
        guard !expanded, grip.isVisible, !inbox.mini, inbox.hoverEnabled else { return }
        show(focus: false, on: grip.screen)
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.checkPreview(at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
        }
    }
    func checkPreview(at point: NSPoint, now: TimeInterval) {
        guard previewing else { return }
        guard expanded && !inbox.pinned && !inbox.mini && inbox.hoverEnabled else { stopPreview(); return }
        let area = window.frame.insetBy(dx: -SidebarSpace.gap, dy: -4)
        if area.contains(point) || inbox.previewID != nil || menus > 0 || inbox.showingPinGuide || inbox.authorizing != nil ||
            mouseButtonDown() || (window.isKeyWindow && window.firstResponder is NSTextView) {
            outsideSince = nil
        } else if let since = outsideSince {
            if now - since >= 0.5 { hide() }
        } else { outsideSince = now }
    }
    func showPreferences() {
        if previewing { hide() }
        if preferences == nil {
            let controller = NSHostingController(rootView: PreferencesView(inbox: inbox, shortcut: shortcut))
            let panel = NSWindow(contentViewController: controller)
            panel.title = "PRadar · " + tr("Settings")
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.isReleasedWhenClosed = false
            panel.center()
            preferences = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        preferences?.makeKeyAndOrderFront(nil)
        if inbox.updates.available != nil { inbox.showUpdates.send() }
    }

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
        guard inbox.mini, !draggingDock, !inbox.showingPinGuide, inbox.previewID == nil, menus == 0 else { return }
        if rail.frame.contains(point) {
            if !expanded { show(focus: false) }
        } else if expanded && !window.frame.contains(point) && inbox.authorizing == nil {
            guard !mouseButtonDown() else { trackHover(false, rail: false); return }
            if window.isKeyWindow && window.firstResponder is NSTextView { return }
            hide()
        }
    }

    private func placeRail(on screen: NSScreen) {
        selectSide(on: screen)
        let rect = inbox.side.rail(in: screen.visibleFrame, center: drawerFrame(on: screen, side: inbox.side).midX)
        grip.orderOut(nil)
        rail.setFrame(rect, display: true)
        rail.orderFrontRegardless()
    }

    func enterMini(on screen: NSScreen) {
        motion += 1
        hoverWork?.cancel()
        inbox.mini = true
        pinnedDisplay = screen.radarID
        stopPreview()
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
            if !inbox.pinned { pinnedDisplay = nil }
            rail.orderOut(nil)
            show(on: screen)
            updateWindowSpace()
        } else {
            if inbox.authorizing == nil { inbox.railSelection.send(action) }
            show()
        }
    }

    private func updateWindowSpace() {
        guard inbox.canPin, inbox.pinned, !draggingDock else { return }
        let trusted = AXIsProcessTrusted()
        inbox.updateWindowAccess(trusted: trusted)
        guard trusted, expanded || inbox.mini, let screen = (inbox.mini ? rail : window).screen,
              let primary = NSScreen.screens.first else { return }
        room.update(SidebarSpace(screen: screen.frame, visible: screen.visibleFrame,
                                 sidebar: reservedFrame, primaryTop: primary.frame.maxY, side: inbox.side))
    }

    private func configurePin() {
        if !inbox.pinned && !inbox.mini { pinnedDisplay = nil }
        else if pinnedDisplay == nil { pinnedDisplay = (inbox.mini ? rail.screen : window.screen)?.radarID }
        layoutTimer?.invalidate()
        layoutTimer = nil
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
        guard inbox.pinned else {
            room.stop()
            return
        }
        if !inbox.mini, let screen = window.screen, inbox.side.length(window.frame.size) > widthLimit(screen) { show(focus: false) }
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
    private var pinnedDisplay: String? = UserDefaults.standard.string(forKey: "pinnedDisplay") {
        didSet { UserDefaults.standard.set(pinnedDisplay, forKey: "pinnedDisplay") }
    }
    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let target = inbox.prefs.display
        if target == "pointer" {
            if (inbox.pinned || inbox.mini), let pinnedDisplay {
                return screens.first { $0.radarID == pinnedDisplay } ?? screens.first
            }
            return screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screens.first
        }
        return screens.first { $0.radarID == target } ?? screens.first
    }
    private lazy var landing: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerRadius = 16
        panel.contentView?.layer?.borderWidth = 2
        panel.contentView?.layer?.borderColor = NSColor.controlAccentColor.cgColor
        panel.contentView?.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.19).cgColor
        return panel
    }()
    private var draggingDock = false
    private var cancelledDrop = false
    private var dragOrigin: CGPoint?
    private func restoreDrag() {
        if let dragOrigin { window.setFrameOrigin(dragOrigin) }
        dragOrigin = nil
    }
    func dragDock(_ point: CGPoint, end: Bool) {
        if cancelledDrop {
            if end { cancelledDrop = false }
            return
        }
        let screen = NSScreen.screens.first { $0.frame.contains(point) }
        var side = screen.flatMap { DockSide.nearest(point, in: $0.visibleFrame) }
        // The header of a bottom-docked panel is far from the bottom of the screen.
        // Horizontal movement there is still a drag along that edge.
        if inbox.side.horizontal, let grab = inbox.grabPoint, screen == window.screen,
           abs(point.y - (window.frame.minY + grab.y)) < 48,
           side == nil || side?.horizontal == true { side = inbox.side }
        var position: CGFloat?
        if let screen, let side, side.horizontal {
            let w = panelWidth(screen)
            let grabX = min(w, inbox.grabPoint?.x ?? w/2)
            position = relativeX(point.x - grabX, width: w, on: screen)
        }
        if end {
            landing.orderOut(nil)
            draggingDock = false
            if let screen, let side, inbox.docking.draggable {
                dragOrigin = nil
                if let position { inbox.docking.place(side, screen.radarID, at: position) }
                dock(side, on: screen)
            }
            else { restoreDrag(); if inbox.mini { trackHover(false, rail: false) } }
            return
        }
        guard inbox.docking.draggable else { return }
        draggingDock = true
        inbox.previewID = nil
        let rect: CGRect
        if let screen, let side {
            rect = drawerFrame(on: screen, side: side, position: position)
            if side.horizontal && side == inbox.side && screen == window.screen && !inbox.mini {
                if dragOrigin == nil { dragOrigin = window.frame.origin }
                landing.orderOut(nil)
                window.setFrameOrigin(rect.origin)
                return
            }
        } else {
            rect = CGRect(x: point.x-52, y: point.y-21, width: 104, height: 42)
        }
        restoreDrag()
        landing.setFrame(rect, display: true)
        landing.orderFrontRegardless()
    }
    func dock(_ side: DockSide?, on destination: NSScreen? = nil) {
        guard let screen = destination ?? (inbox.mini ? rail.screen : expanded ? window.screen : grip.screen) ?? targetScreen() else { return }
        stopPreview()
        hoverWork?.cancel()
        inbox.previewID = nil
        if inbox.pinned || inbox.mini { pinnedDisplay = screen.radarID }
        if let side {
            inbox.docking.set(side, for: screen.radarID)
        } else {
            inbox.docking.offsets = nil
            inbox.docking.sides = [:]
            inbox.docking.fallback = .left
        }
        if destination != nil && inbox.prefs.display != "pointer" && targetScreen() != screen {
            inbox.prefs.display = screen.radarID
        }
        if inbox.mini { placeRail(on: screen) }
        if expanded { show(focus: false, on: screen) }
        else if !inbox.mini { placeGrip(on: screen) }
        updateWindowSpace()
    }
    private func selectSide(on screen: NSScreen) {
        let side = inbox.docking.side(screen.radarID)
        if inbox.side != side { inbox.side = side }
    }
    private func widthKey(_ screen: NSScreen?, side: DockSide? = nil) -> String {
        ((side ?? inbox.side).horizontal ? "drawerHeight." : "drawerWidth.") + (screen?.radarID ?? "primary")
    }
    private func width(on screen: NSScreen?, side: DockSide? = nil) -> CGFloat {
        let defaults = UserDefaults.standard
        let edge = side ?? inbox.side
        if let value = defaults.object(forKey: widthKey(screen, side: edge)) as? Double { return value }
        if edge.horizontal { return ResizeHandle.defaultHeight(screen) }
        return defaults.object(forKey: "drawerWidth") as? Double ?? ResizeHandle.defaultWidth
    }
    var preferredWidth: CGFloat { width(on: window.screen ?? targetScreen()) }
    func layoutContent() {
        let iconsOnly = surface.bounds.width < ResizeHandle.formWidth
        if inbox.iconsOnly != iconsOnly { inbox.iconsOnly = iconsOnly }
        let slim = surface.bounds.width < 320
        if inbox.slim != slim { inbox.slim = slim }
        let narrow = surface.bounds.width < 460
        if inbox.narrow != narrow { inbox.narrow = narrow }
        surface.subviews.first?.frame = surface.bounds
        resizeHandle.side = inbox.side
        resizeHandle.frame = inbox.side.handle(in: surface.bounds.size)
        for handle in [leftHandle, rightHandle] {
            handle.isHidden = !inbox.side.horizontal
            handle.frame = handle.side.handle(in: surface.bounds.size)
        }
    }
    private func widthLimit(_ screen: NSScreen, side: DockSide? = nil) -> CGFloat {
        let edge = side ?? inbox.side
        let available = edge.length(screen.visibleFrame.size) - 2 * SidebarSpace.gap
        let minimum = edge.horizontal ? 300 : inbox.minimumWidth
        if edge.horizontal {
            let free = available - (inbox.mini ? MiniRail.size.width + SidebarSpace.gap : 0)
            return min(free, max(minimum, free - 60))
        }
        if inbox.mini { return available - MiniRail.size.width - SidebarSpace.gap }
        return inbox.pinned ? min(available, max(minimum, available - 220)) : available
    }
    private func panelWidth(_ screen: NSScreen) -> CGFloat {
        min(max(inbox.minimumWidth, width(on: screen, side: .left)), screen.visibleFrame.width-16)
    }
    private func relativeX(_ x: CGFloat, width: CGFloat, on screen: NSScreen) -> CGFloat {
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 0)
        return min(1, max(0, (x - available.minX) / max(1, available.width - width)))
    }
    private func drawerFrame(on screen: NSScreen, side: DockSide, requested: CGFloat? = nil, position: CGFloat? = nil) -> CGRect {
        let desired = requested ?? width(on: screen, side: side)
        let size = min(max(side.horizontal ? 300 : inbox.minimumWidth, desired), widthLimit(screen, side: side))
        return side.drawer(in: screen.visibleFrame, size: size, mini: inbox.mini, width: panelWidth(screen),
                           position: position ?? inbox.docking.position(side, screen.radarID))
    }
    func resizePanel(_ width: CGFloat, fromLeft: Bool) {
        guard expanded, inbox.side.horizontal, let screen = window.screen else { return }
        let old = window.frame
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 0)
        let limit = fromLeft ? old.maxX - bounds.minX : bounds.maxX - old.minX
        let w = min(limit, max(inbox.minimumWidth, width.rounded()))
        guard w != old.width else { return }
        let x = fromLeft ? old.maxX - w : old.minX
        inbox.docking.place(inbox.side, screen.radarID, at: relativeX(x, width: w, on: screen))
        UserDefaults.standard.set(Double(w), forKey: widthKey(screen, side: .left))
        window.setFrame(CGRect(x: x, y: old.minY, width: w, height: old.height), display: false)
        surface.frame = NSRect(origin: .zero, size: window.frame.size)
        layoutContent()
        if inbox.mini { placeRail(on: screen) }
    }
    func resizeDrawer(_ width: CGFloat) {
        guard expanded, let screen = window.screen else { return }
        let atMinimum = !inbox.mini && width <= inbox.minimumSize
        if inbox.atMinimum != atMinimum { inbox.atMinimum = atMinimum }
        let pending = !inbox.mini && width < inbox.minimumSize - ResizeHandle.collapseDistance
        if inbox.willMinimize != pending { inbox.willMinimize = pending }
        let rect = drawerFrame(on: screen, side: inbox.side, requested: width.rounded())
        guard rect != window.frame else { return }
        window.setFrame(rect, display: false)
        surface.frame = NSRect(origin: .zero, size: rect.size)
        layoutContent()
        UserDefaults.standard.set(Double(inbox.side.length(rect.size)), forKey: widthKey(screen))
    }
    var status: NSStatusItem!
    var expanded = false
    var motion = 0
    var monitors: [Any] = []
    let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        let actions = [
            UNNotificationAction(identifier: "open", title: tr("Open PR"), options: .foreground),
            UNNotificationAction(identifier: "later", title: tr("In 1 hour"), options: .authenticationRequired),
            UNNotificationAction(identifier: "done", title: tr("Mark done"), options: .authenticationRequired)
        ]
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "review", actions: actions, intentIdentifiers: [])
        ])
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
        handle.toolTip = tr("Hover to open PRadar")
        handle.hover = { [weak self, weak handle] inside in
            guard let self, let handle else { return }
            handle.nearby = inside
            self.hoverWork?.cancel()
            if !inside { handle.waitForExit = false; return }
            guard !handle.waitForExit, self.grip.isVisible, !self.expanded,
                  !self.inbox.mini, !self.mouseButtonDown() else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.mouseButtonDown() else { return }
                self.startPreview()
            }
            self.hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        }
        handle.open = { [weak self] in self?.show() }
        grip.contentView = handle
        inbox.objectWillChange.debounce(for: .milliseconds(25), scheduler: DispatchQueue.main).sink { [weak self, weak handle] in
            guard let self, let handle else { return }
            handle.state = self.inbox.gripState
            let hint = self.inbox.hoverEnabled ? tr("Hover to open PRadar") : tr("Click to open PRadar")
            if handle.toolTip != hint { handle.toolTip = hint }
        }.store(in: &subscriptions)
        inbox.$showCurrent.dropFirst().sink { [weak handle] _ in handle?.pulse() }.store(in: &subscriptions)
        inbox.chooseSide = { [weak self] side in self?.dock(side) }
        inbox.dockDrag = { [weak self] point, end in self?.dragDock(point, end: end) }
        inbox.openSettings = { [weak self] in self?.showPreferences() }
        inbox.openAccounts = { [weak self] in
            self?.preferences?.close()
            self?.inbox.managing = true
            self?.show()
        }
        for (name, change) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                guard let self else { return }
                self.menus = max(0, self.menus + change)
                self.outsideSince = nil
            }.store(in: &subscriptions)
        }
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
        material.autoresizingMask = [.width, .height]
        railArea.addSubview(material)
        let icons = NSHostingView(rootView: MiniRail(inbox: inbox, select: { [weak self] in self?.selectRail($0) }))
        icons.autoresizingMask = [.width, .height]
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
                guard let self, self.expanded, self.width(on: self.window.screen, side: .left) < ResizeHandle.formWidth else { return }
                self.show(focus: false, on: self.window.screen)
            }
        }
        let host = NSHostingView(rootView: Panel(inbox: inbox, dismiss: { [weak self] in self?.hide() }))
        host.autoresizingMask = [.width, .height]
        surface.addSubview(host)
        host.frame = surface.bounds
        resizeHandle.resize = { [weak self] width in self?.resizeDrawer(width) }
        resizeHandle.resetHeight = { [weak self] in
            guard let self, let screen = self.window.screen else { return }
            UserDefaults.standard.removeObject(forKey: self.widthKey(screen))
            self.show(focus: false, on: screen)
        }
        resizeHandle.endResize = { [weak self] width, initial in
            guard let self else { return }
            self.inbox.atMinimum = false
            self.inbox.willMinimize = false
            if !self.inbox.mini, width < self.inbox.minimumSize - ResizeHandle.collapseDistance, let screen = self.window.screen {
                UserDefaults.standard.set(Double(initial), forKey: self.widthKey(screen))
                self.enterMini(on: screen)
            }
        }
        resizeHandle.toolTip = tr("Drag to resize. Double-click to reset.")
        surface.addSubview(resizeHandle)
        for (handle, side) in [(leftHandle, DockSide.right), (rightHandle, DockSide.left)] {
            handle.side = side
            handle.toolTip = resizeHandle.toolTip
            handle.resize = { [weak self] width in self?.resizePanel(width, fromLeft: side == .right) }
            surface.addSubview(handle)
        }
        #if !DRAWER_TEST
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
            if self?.inbox.authorizing == nil { self?.hide() }
        } as Any)
        #endif
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, self.draggingDock && event.keyCode == 53 {
                self.landing.orderOut(nil)
                self.restoreDrag()
                self.cancelledDrop = true
                self.draggingDock = false
                return nil
            }
            if event.window === self?.window, event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "," {
                self?.showPreferences(); return nil
            }
            if let self, self.expanded, !self.inbox.showAccounts, self.menus == 0,
               !self.inbox.showingPinGuide, !(event.window?.firstResponder is NSTextView),
               event.window === self.window || (self.inbox.previewID != nil && event.window !== self.preferences),
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                if event.keyCode == 53 && self.inbox.previewID != nil { self.inbox.previewID = nil; return nil }
                if [125,126,36,76,49,2].contains(event.keyCode) {
                    if !event.isARepeat || event.keyCode >= 125 { self.inbox.keys.send(event.keyCode) }
                    return nil
                }
            }
            if let self, event.window === self.window, event.keyCode == 53, !self.inbox.showingPinGuide, self.expanded, !self.inbox.pinned || self.inbox.mini {
                self.hide()
                return nil
            }
            return event
        } as Any)
        Trackpad.shared.onGesture = { [weak self] action in self?.handle(action) }
        #if !DRAWER_TEST
        // Restoring an older top/bottom placement may also clear a saved pin.
        inbox.pinChanged = { [weak self] in self?.configurePin() }
        #endif
        placeGrip()
        #if DRAWER_TEST
        runDrawerTest()
        #else
        shortcut.action = { [weak self] in self?.toggle() }
        shortcut.$conflict.sink { [weak self] in self?.inbox.shortcutUnavailable = $0 }.store(in: &subscriptions)
        shortcut.start()
        inbox.present = { [weak self] in self?.show() }
        if inbox.mini, let screen = targetScreen() {
            placeRail(on: screen)
        } else if !UserDefaults.standard.bool(forKey: "hasAccounts") && !Forge.allCases.contains(where: { $0.linked }) {
            inbox.managing = true
            show()
        } else if inbox.pinned {
            show(focus: false)
        }
        if inbox.pinned { configurePin() }
        inbox.setEdge(inbox.edgeEnabled)
        if CommandLine.arguments.contains("--check-edge") {
            print("edge active", inbox.edgeEnabled && !inbox.unavailable)
            fflush(stdout)
        }
        inbox.prepareCredentials()
        inbox.displayChanged = { [weak self] in
            guard let self else { return }
            self.pinnedDisplay = nil
            self.reposition()
            if self.inbox.pinned { self.pinnedDisplay = (self.inbox.mini ? self.rail : self.window).screen?.radarID }
        }
        inbox.intervalChanged = { [weak self] in self?.inbox.nextSync = Date() }
        inbox.nextSync = Date().addingTimeInterval(Double(inbox.prefs.interval))
        inbox.updates.check()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.inbox.tick()
                self?.inbox.nextSync = Date()
            }.store(in: &subscriptions)
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.inbox.tick()
            if self.inbox.nextSync <= Date() {
                self.inbox.nextSync = Date().addingTimeInterval(Double(self.inbox.prefs.interval))
                self.inbox.refresh()
                self.inbox.updates.check()
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, !self.expanded, self.grip.isVisible, !self.inbox.mini,
                  self.inbox.prefs.display == "pointer", self.grip.screen != self.targetScreen() else { return }
            self.placeGrip()
        }
        #endif
    }
    func handle(_ action: Swipe.Action) {
        guard inbox.edgeEnabled else { return }
        switch action {
        case .open: if !expanded || previewing { show() }
        case .close: hide()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        shortcut.stop()
        stopPreview()
        layoutTimer?.invalidate()
        room.stop(wait: true)
        inbox.shutdown()
        Trackpad.shared.stop()
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if draggingDock { landing.orderOut(nil); dragOrigin = nil; draggingDock = false; cancelledDrop = true }
        inbox.displays = NSScreen.screens
        reposition()
    }
    private func reposition() {
        guard let screen = targetScreen() else { return }
        if inbox.pinned && (inbox.mini ? rail.screen : window.screen) != screen { room.stop() }
        if inbox.mini { placeRail(on: screen) }
        if expanded { show(focus: false, on: screen) } else if !inbox.mini { placeGrip() }
        updateWindowSpace()
    }
    func placeGrip(on selected: NSScreen? = nil) {
        guard !inbox.mini, let screen = selected ?? targetScreen() else { return }
        selectSide(on: screen)
        (grip.contentView as? EdgeGrip)?.side = inbox.side
        grip.setFrame(inbox.side.grip(in: screen.visibleFrame, center: drawerFrame(on: screen, side: inbox.side).midX), display: true)
        if !grip.isVisible {
            (grip.contentView as? EdgeGrip)?.waitForExit = grip.frame.contains(NSEvent.mouseLocation)
        }
        grip.orderFrontRegardless()
    }
    @objc func toggle() { if expanded && (!inbox.pinned || inbox.mini) { hide() } else { show() } }
    func show(focus: Bool = true, on selected: NSScreen? = nil) {
        if focus { stopPreview() }
        let current = selected ?? (inbox.mini ? rail.screen : (expanded && inbox.pinned ? window.screen : nil))
        guard let screen = current ?? targetScreen() else { return }
        selectSide(on: screen)
        let rect = drawerFrame(on: screen, side: inbox.side)
        grip.orderOut(nil)
        window.setFrame(rect, display: true)
        let origin = expanded ? CGPoint.zero : inbox.side.hidden(inbox.side.length(rect.size))
        surface.frame = NSRect(origin: origin, size: rect.size)
        layoutContent()
        expanded = true
        if focus { window.makeKeyAndOrderFront(nil) }
        else if !window.isVisible { window.orderFrontRegardless() }
        animate(to: .zero)
    }
    func hide() {
        guard expanded, !draggingDock, !inbox.showingPinGuide, !inbox.pinned || inbox.mini else { return }
        stopPreview()
        inbox.drawerHidden.send()
        expanded = false
        animate(to: inbox.side.hidden(inbox.side.length(window.frame.size)))
    }
    func animate(to origin: CGPoint) {
        motion += 1
        let generation = motion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            surface.animator().setFrameOrigin(origin)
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
            let info = response.notification.request.content.userInfo
            if let id = info["event"] as? String, let members = info["requests"] as? [String] {
                self.inbox.respond(response.actionIdentifier, id: id, members: Set(members))
            } else { self.show() }
            completion()
        }
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.run()

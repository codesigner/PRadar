import SwiftUI

extension NSScreen {
    var radarID: String {
        guard let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct RadarOptions: Codable {
    var interval = 60
    var display = "pointer"
    var order = 0
    var hover = true
    var until = [String:Date]()
    var muted = Set<String>()
    var weekdays = false
    var workHours = false
    var start = 9
    var end = 18
    var pause = Date.distantPast

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "radarOptions"),
              let result = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return result
    }
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "radarOptions")
    }
    static func key(_ f: Forge, _ repo: String) -> String { f.rawValue + "/" + repo }
    func isMuted(_ f: Forge, _ repo: String) -> Bool { muted.contains(Self.key(f, repo)) }
    func quiet(_ date: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.component(.weekday, from: date)
        if date < pause || (weekdays && (day == 1 || day == 7)) { return true }
        guard workHours else { return false }
        let hour = calendar.component(.hour, from: date)
        return start < end ? hour < start || hour >= end : hour < start && hour >= end
    }
    func sorted(_ entries: [Event], now: Int = Int(Date().timeIntervalSince1970)) -> [Event] {
        func score(_ event: Event) -> Int {
            let priority = ["评论提及","重新评审","个人邀请","团队邀请"].firstIndex { event.kinds.contains($0) } ?? 4
            return priority * 2 - max(0, now - event.time) / 86400
        }
        return entries.sorted { a, b in
            switch order {
            case 1 where score(a) != score(b): return score(a) < score(b)
            case 2: return (a.time, a.id) < (b.time, b.id)
            case 3 where a.repo != b.repo: return a.repo < b.repo
            default: return (a.time, a.id) > (b.time, b.id)
            }
        }
    }
}

final class ReleaseCheck: ObservableObject {
    struct Release: Codable {
        let tag_name: String
        let body: String?
        let draft, prerelease: Bool
        struct Asset: Codable { let name: String }
        let assets: [Asset]
        var version: String { String(tag_name.dropFirst()) }
        var filename: String { "PRadar-\(version)-arm64.dmg" }
        var link: URL? {
            guard tag_name == "v" + version, ReleaseCheck.parts(version) != nil else { return nil }
            let path = assets.contains { $0.name == filename } ? "download/\(tag_name)/\(filename)" : "tag/" + tag_name
            return URL(string: ReleaseCheck.project + "/releases/" + path)
        }
    }
    static let project = "https://github.com/codesigner/PRadar"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    static func parts(_ value: String) -> [Int]? {
        let parts = value.components(separatedBy: ".")
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }), numbers.map(String.init) == parts else { return nil }
        return numbers
    }
    static func newer(_ candidate: String, than current: String) -> Bool {
        guard let old = parts(current), let new = parts(candidate) else { return false }
        return old.lexicographicallyPrecedes(new)
    }

    @Published var automatic = UserDefaults.standard.object(forKey: "autoCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "autoCheck") }
    }
    @Published var available: Release? {
        didSet {
            let data = available.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: "lastRelease")
        }
    }
    init() {
        if let data = UserDefaults.standard.data(forKey: "lastRelease"),
           let release = try? JSONDecoder().decode(Release.self, from: data),
           release.link != nil, !release.prerelease, !release.draft,
           Self.newer(release.version, than: Self.version) {
            available = release
        }
    }
    @Published var checking = false
    @Published var status = ""
    func skip() {
        UserDefaults.standard.set(available?.tag_name, forKey: "skipRelease")
        available = nil
    }
    func later() {
        UserDefaults.standard.set(Date().addingTimeInterval(86400), forKey: "nextCheck")
        available = nil
    }
    func check(manual: Bool = false) {
        let defaults = UserDefaults.standard
        guard !checking, manual || (automatic && (defaults.object(forKey: "nextCheck") as? Date ?? .distantPast) <= Date()) else { return }
        checking = true
        status = ""
        let endpoint = URL(string: "https://api.github.com/repos/codesigner/PRadar/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("PRadar/" + Self.version, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            DispatchQueue.main.async {
                let defaults = UserDefaults.standard
                self.checking = false
                defaults.set(Date().addingTimeInterval(86400), forKey: "nextCheck")
                guard let data, data.count < 2_000_000, (response as? HTTPURLResponse)?.statusCode == 200,
                      response?.url == endpoint, let release = try? JSONDecoder().decode(Release.self, from: data),
                      !release.prerelease, !release.draft, release.link != nil else {
                    self.status = tr("Could not check for updates")
                    return
                }
                guard Self.newer(release.version, than: Self.version) else {
                    self.available = nil
                    self.status = tr("Up to date")
                    return
                }
                if manual || defaults.string(forKey: "skipRelease") != release.tag_name {
                    self.available = release
                }
            }
        }.resume()
    }
}

struct AboutView: View {
    @ObservedObject var updates: ReleaseCheck
    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: BrandIcon.app).resizable().frame(width: 62, height: 62)
                VStack(alignment: .leading) {
                    Text("PRadar " + ReleaseCheck.version + " (" + ReleaseCheck.build + ")").font(.headline)
                    Text("Never miss a review.").foregroundStyle(.secondary)
                }
            }
            Toggle(tr("Check daily for updates"), isOn: $updates.automatic)
            HStack {
                Button(tr("Check now")) { updates.check(manual: true) }.disabled(updates.checking)
                if updates.checking { ProgressView().controlSize(.small) }
                Text(updates.status).foregroundStyle(.secondary)
            }
            if let release = updates.available, let link = release.link {
                Text(release.tag_name).bold()
                Text(verbatim: String((release.body ?? "").prefix(850))).textSelection(.enabled)
                HStack {
                    Link(tr("Get update"), destination: link)
                    Button(tr("Skip version")) { updates.skip() }
                    Button(tr("Tomorrow")) { updates.later() }
                }
            }
            HStack {
                Link("GitHub", destination: URL(string: ReleaseCheck.project)!)
                Link(tr("Send feedback"), destination: URL(string: ReleaseCheck.project + "/issues/new/choose")!)
            }
        } header: { Text(tr("About")) }
    }
}

struct Details: Decodable {
    let summary: String
    let approvals, changes: Int?
    let ci: String?
    var status: String {
        switch ci {
        case "success": return tr("Passed")
        case "failure": return tr("Failed")
        case "pending": return tr("Pending")
        default: return tr("Unavailable")
        }
    }
}

struct ReviewRow {
    let id, key, repo, title, author, url: String
    let forge: Forge
    let number, time: Int
    let card: CardInfo?
    let roster: RosterPR?
    let event: Event?
    init(_ e: Event) {
        id = e.id; key = e.prKey; repo = e.repo; title = e.title; author = e.author
        url = e.url; forge = e.forge; number = e.number; time = e.time; card = e.card; event = e; roster = nil
    }
    init(_ pr: RosterPR) {
        id = pr.prKey; key = pr.prKey; repo = pr.repo; title = pr.title; author = pr.author
        url = pr.url; forge = pr.forge; number = pr.number; time = pr.updated; card = pr.card; event = nil; roster = pr
    }
    func open(_ inbox: Inbox) {
        if let event { inbox.open(event) }
        else if let link = URL(string: url), forge.accepts(link) { NSWorkspace.shared.open(link) }
    }
}

struct ReviewPreview: View {
    @ObservedObject var inbox: Inbox
    let row: ReviewRow
    @State private var details: Details?
    @State private var loading = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                RepositoryLine(forge: row.forge, repo: row.repo, number: row.number)
                Spacer()
                Button { inbox.previewID = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
            }
            Text(verbatim: row.title).font(.headline).lineLimit(3)
            Text(verbatim: "@" + row.author + " · " + Date(timeIntervalSince1970: Double(row.time)).formatted())
                .foregroundStyle(.secondary)
            if let info = row.card { ChangeSummary(info: info) }
            Divider()
            if loading { ProgressView().controlSize(.small) }
            else if let details {
                HStack {
                    Text("CI · " + details.status).foregroundColor(details.ci == "failure" ? .red : .secondary)
                    Spacer()
                    if let n = details.approvals { Label(String(n), systemImage: "checkmark.circle").help(tr("Approvals")) }
                    if let n = details.changes { Label(String(n), systemImage: "exclamationmark.bubble").help(tr("Changes requested")) }
                }
                ScrollView {
                    Text(verbatim: details.summary.isEmpty ? tr("No description") : details.summary)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 130)
            } else { Text(tr("Preview unavailable")).foregroundStyle(.secondary) }
            HStack {
                Text(verbatim: inbox.label(row.forge)).font(.caption).lineLimit(1)
                Spacer()
                Button(tr("Open PR")) { row.open(inbox) }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width: 360)
        .task(id: row.key) {
            if let cached = inbox.details[row.key], cached.0 > Date() {
                details = cached.1
            } else if let session = inbox.sessions.session(row.forge) {
                let value = await Task.detached(priority: .utility) {
                    Worker(row.forge).preview(row.repo, number: row.number, session: session)
                }.value
                guard !Task.isCancelled else { return }
                details = value
                if let value { inbox.details[row.key] = (Date().addingTimeInterval(120), value) }
            }
            loading = false
        }
    }
}

struct ReviewInteraction: ViewModifier {
    @ObservedObject var inbox: Inbox
    let row: ReviewRow
    let selected: Bool
    @State private var hovering = false
    @State private var inside = false
    @State private var hoverOpened = false
    @State private var work: DispatchWorkItem?
    func schedule() {
        work?.cancel()
        let open = hovering
        let task = DispatchWorkItem {
            if open && hovering && inbox.previewID == nil && inbox.prefs.hover && NSEvent.pressedMouseButtons == 0 {
                hoverOpened = true
                inbox.previewID = row.id
            } else if !inside && !hovering && hoverOpened && inbox.previewID == row.id {
                inbox.previewID = nil
            }
        }
        work = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (open ? 0.75 : 0.35), execute: task)
    }
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.accentColor : .clear))
            .onHover { hovering = $0; schedule() }
            .onDisappear { work?.cancel(); if inbox.previewID == row.id { inbox.previewID = nil } }
            .popover(isPresented: Binding(get: { inbox.previewID == row.id }, set: {
                if !$0 && inbox.previewID == row.id { inbox.previewID = nil }
            }), arrowEdge: inbox.side.preview) {
                ReviewPreview(inbox: inbox, row: row)
                    .onHover { inside = $0; schedule() }
                    .onDisappear { hoverOpened = false; inside = false }
            }
    }
}

struct SnoozeMenu: View {
    @ObservedObject var inbox: Inbox
    let event: Event
    @State private var custom = false
    @State private var date = Date().addingTimeInterval(3600)
    var body: some View {
        Menu {
            if inbox.snoozed(event) {
                Button(tr("Resume now")) { inbox.deferEvent(event, to: nil) }
            }
            Button(tr("In 15 minutes")) { inbox.deferEvent(event, to: Date().addingTimeInterval(900)) }
            Button(tr("In 1 hour")) { inbox.deferEvent(event, to: Date().addingTimeInterval(3600)) }
            if let afternoon = Calendar.current.date(bySettingHour: 15, minute: 0, second: 0, of: Date()), afternoon > Date() {
                Button(tr("Today at 3 PM")) { inbox.deferEvent(event, to: afternoon) }
            }
            if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()),
               let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
                Button(tr("Tomorrow at 9 AM")) { inbox.deferEvent(event, to: morning) }
            }
            Button(tr("Choose time…")) { date = Date().addingTimeInterval(3600); custom = true }
        } label: { Image(systemName: inbox.snoozed(event) ? "clock.fill" : "clock") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("Remind me"))
        .popover(isPresented: $custom) {
            VStack {
                DatePicker(tr("Remind me"), selection: $date, in: Date()...)
                Button(tr("Remind me")) { custom = false; inbox.deferEvent(event, to: date) }
            }.padding()
        }
    }
}

struct UpdateIcon: View {
    @ObservedObject var updates: ReleaseCheck
    var body: some View {
        Image(systemName: "gearshape").overlay(alignment: .topTrailing) {
            if updates.available != nil { Circle().fill(.orange).frame(width: 7, height: 7) }
        }
    }
}

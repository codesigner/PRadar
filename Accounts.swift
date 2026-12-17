import SwiftUI
import Security

enum Forge: String, CaseIterable, Identifiable {
    case gitea, github
    var id: String { rawValue }
    var name: String { self == .github ? "GitHub" : "Gitea" }

    static func server(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("https://") { value.removeFirst(8) }
        if value.hasSuffix("/") { value.removeLast() }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty, parts[0].count <= 253,
              !["github.com","api.github.com"].contains(String(parts[0])) else { return nil }
        for label in parts[0].split(separator: ".", omittingEmptySubsequences: false) {
            guard label.range(of: "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil else { return nil }
        }
        if parts.count == 1 { return value }
        guard let port = UInt16(parts[1]), port > 0, String(port) == parts[1] else { return nil }
        return port == 443 ? String(parts[0]) : value
    }
    static var preset: String {
        server(Bundle.main.object(forInfoDictionaryKey: "GiteaHost") as? String ?? "") ?? ""
    }
    var host: String {
        if self == .github { return "github.com" }
        return Self.server(UserDefaults.standard.string(forKey: "giteaHost") ?? "") ?? Self.preset
    }
    func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              let domain = url.host, !host.isEmpty else { return false }
        let suffix = url.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        return domain.lowercased() + suffix == host
    }
    var clientID: String {
        if self == .gitea {
            guard !host.isEmpty else { return "" }
            if let local = UserDefaults.standard.dictionary(forKey: "giteaClientIDs")?[host] as? String { return local }
            guard host == Self.preset else { return "" }
        }
        return (Bundle.main.object(forInfoDictionaryKey: name + "ClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var linked: Bool {
        get { UserDefaults.standard.bool(forKey: "linked." + host) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "linked." + host) }
    }
    // Only the pause flag survives a restart. Credentials stay in Keychain.
    var keychainPaused: Bool {
        get { UserDefaults.standard.bool(forKey: "keychainPaused." + host) }
        nonmutating set {
            let key = "keychainPaused." + host
            if newValue { UserDefaults.standard.set(true, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "PRadar",
         kSecAttrAccount as String: host]
    }
    func load() throws -> [String: Any] {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let bytes = result as? Data,
              let session = try? JSONSerialization.jsonObject(with: bytes) as? [String:Any] else { throw LoginError.keychain }
        return session
    }
    func save(_ session: [String:Any]) throws {
        guard session["host"] as? String == host, !host.isEmpty else { throw LoginError.invalid }
        let fields: [String:Any] = [kSecAttrLabel as String: "PRadar", kSecValueData as String: try JSONSerialization.data(withJSONObject: session)]
        var result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw LoginError.keychain }
        linked = true
    }
    func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw LoginError.keychain }
        linked = false
    }
}

enum LoginError: Error { case keychain, invalid }

// Access this cache on the main queue. The returned loader runs on a worker
// queue, so a Keychain prompt cannot block the other platform's reads.
final class SessionCache {
    typealias Session = [String:Any]
    private var entries: [String:Session] = [:]
    private let read: (Forge) throws -> Session
    private let write: (Forge, Session) throws -> Void

    init(read: @escaping (Forge) throws -> Session = { try $0.load() },
         write: @escaping (Forge, Session) throws -> Void = { try $0.save($1) }) {
        self.read = read
        self.write = write
    }

    func loader(for forge: Forge) -> () throws -> Session {
        let host = forge.host
        let cached = entries[host]
        return { [read] in
            guard forge.host == host else { throw LoginError.keychain }
            if let cached { return cached }
            let session = try read(forge)
            guard session["host"] as? String == host else { throw LoginError.keychain }
            return session
        }
    }

    func accept(_ session: Session, for forge: Forge, persist: Bool) throws {
        guard session["host"] as? String == forge.host else { throw LoginError.keychain }
        if persist { try write(forge, session) }
        entries[forge.host] = session
        if forge.keychainPaused { forge.keychainPaused = false }
    }

    func clear(_ forge: Forge) { entries[forge.host] = nil }
    func clearAll() { entries.removeAll() }
}

final class Worker {
    let process = Process()
    let forge: Forge
    let id = UUID()
    var personalToken: String?
    init(_ forge: Forge) { self.forge = forge }
    func stop() { if process.isRunning { process.terminate() } }

    func run(login: Bool, includePrivate: Bool, session: SessionCache.Session?, result: @escaping ([String:Any]) -> Void) throws {
        var config: [String:Any] = ["host": forge.host, "client_id": forge.clientID,
                                    "login": login, "private": includePrivate]
        if let personalToken { config["personal_token"] = personalToken; self.personalToken = nil }
        if !login {
            guard let session, session["host"] as? String == forge.host else { throw LoginError.keychain }
            config["session"] = session
        }
        let input = Pipe(), output = Pipe()
        guard let resources = Bundle.main.resourceURL else { throw LoginError.invalid }
        let python = resources.appendingPathComponent("Runtime/bin/python3.13")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              let script = Bundle.main.path(forResource: "feed", ofType: "py") else { throw LoginError.invalid }
        process.executableURL = python
        // Ignore Python environment variables and user-installed packages.
        process.arguments = ["-E", "-S", "-B", script]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { stop() }
        let sender = input.fileHandleForWriting
        try sender.write(contentsOf: JSONSerialization.data(withJSONObject: config))
        config.removeAll()
        try sender.close()
        var buffer = Data()
        while true {
            let part = output.fileHandleForReading.availableData
            if part.isEmpty { break }
            buffer.append(part)
            while let newline = buffer.firstIndex(of: 10) {
                let message = try JSONSerialization.jsonObject(with: buffer[..<newline]) as? [String:Any]
                buffer.removeSubrange(...newline)
                if let message { result(message) }
            }
        }
        process.waitUntilExit()
    }
}

struct ForgeIcon: View {
    let forge: Forge
    var size: CGFloat = 16
    static let icons = Dictionary(uniqueKeysWithValues: Forge.allCases.compactMap { forge -> (Forge, NSImage)? in
        guard let url = Bundle.main.url(forResource: forge.name.lowercased(), withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        return (forge, image)
    })
    var body: some View {
        if let icon = Self.icons[forge] {
            Image(nsImage: icon).renderingMode(.template).resizable()
                .frame(width: size, height: size)
                .foregroundColor(forge == .gitea ? Color(nsColor: .systemGreen) : .primary)
                .help(forge.name).accessibilityLabel(forge.name)
        } else { Text(forge.name) }
    }
}

struct AccountView: View {
    @ObservedObject var inbox: Inbox
    @State private var editingServer = Forge.gitea.host.isEmpty
    @State private var serverInput = Forge.gitea.host
    @State private var includePrivate = false

    @State private var token = ""
    @State private var advanced = false
    private func selectServer(browser: Bool) {
        guard let server = Forge.server(serverInput), inbox.authorizing == nil else { return }
        UserDefaults.standard.set(server, forKey: "giteaHost")
        serverInput = server
        token = ""
        inbox.problems[.gitea] = nil
        advanced = !browser
        editingServer = false
        if browser { inbox.connect(.gitea, false) }
    }
    private var serverForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Gitea server (HTTPS)"))
            TextField("git.example.org", text: $serverInput).textFieldStyle(.roundedBorder)
                .onSubmit { selectServer(browser: true) }
            HStack {
                Button(tr("Sign in with Gitea")) { selectServer(browser: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(Forge.server(serverInput) == nil || inbox.authorizing != nil)
                Button(tr("Advanced")) { selectServer(browser: false) }
                    .disabled(Forge.server(serverInput) == nil || inbox.authorizing != nil)
                if !Forge.gitea.host.isEmpty {
                    Button(tr("Cancel")) { editingServer = false }
                }
            }
        }
    }
    private var tokenForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Use a token with read access to users, organizations, repositories and issues."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let settings = URL(string: "https://\(Forge.gitea.host)/user/settings/applications") {
                Link(tr("Open Gitea token settings"), destination: settings)
            }
            SecureField(tr("Personal access token"), text: $token)
                .textFieldStyle(.roundedBorder).onSubmit { submitToken() }
            Button(tr("Sign in with token"), action: submitToken)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inbox.authorizing != nil)
        }.onDisappear { token = "" }
    }
    private func submitToken() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, inbox.authorizing == nil else { return }
        token = ""
        inbox.connect(.gitea, false, personalToken: value)
    }
    private var giteaLogin: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(tr("Sign in with Gitea")) {
                token = ""
                inbox.connect(.gitea, false)
            }.buttonStyle(.borderedProminent).disabled(inbox.authorizing != nil)
            DisclosureGroup(tr("Advanced"), isExpanded: $advanced) {
                tokenForm.padding(.top, 6)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("Connect your accounts")).font(.title2.bold())
                Text(tr("Connect either service or both.")).foregroundStyle(.secondary)
                ForEach(Forge.allCases) { forge in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ForgeIcon(forge: forge, size: 20)
                            Text(forge.name).font(.headline)
                            Spacer()
                            Text(forge.host).foregroundStyle(.secondary).lineLimit(1).help(forge.host)
                            if forge == .gitea && !forge.linked && !editingServer && inbox.workers[forge] == nil {
                                Button(tr("Change server")) {
                                    serverInput = forge.host
                                    token = ""
                                    editingServer = true
                                }.controlSize(.small)
                            }
                        }
                        if let username = inbox.names[forge] {
                            Label("@" + username, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        if let problem = inbox.problems[forge] {
                            Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let code = inbox.codes[forge] {
                            Text(tr("Enter this code on GitHub")).font(.callout)
                            HStack {
                                Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
                                Button(tr("Copy code")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(code, forType: .string)
                                }
                            }
                        }
                        if inbox.authorizing == forge {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(tr("Waiting for authorization…"))
                                Spacer()
                                Button(tr("Cancel")) { inbox.cancel(forge) }
                            }
                        } else if forge == .gitea && !forge.linked && editingServer {
                            serverForm
                        } else if forge == .gitea && !forge.linked {
                            giteaLogin
                        } else if forge.clientID.isEmpty && !forge.linked {
                            Text(tr("Browser sign-in is unavailable in this build.")).foregroundStyle(.secondary)
                        } else {
                            if forge == .github && !forge.linked {
                                Toggle(tr("Include private repositories (repo scope)"), isOn: $includePrivate)
                                if includePrivate { Text(tr("GitHub grants write access with repo. This app only reads PR data.")).font(.caption) }
                            }
                            HStack {
                                if forge.linked && forge.keychainPaused {
                                    Button(tr("Retry Keychain")) { inbox.retry(forge) }
                                        .disabled(inbox.workers[forge] != nil)
                                } else if !forge.linked || (forge == .github && inbox.problems[forge] != nil) {
                                    Button(tr("Sign in with GitHub")) {
                                        inbox.connect(forge, includePrivate)
                                    }.buttonStyle(.borderedProminent).disabled(inbox.authorizing != nil)
                                }
                                if forge.linked {
                                    Button(tr("Sign out")) { inbox.disconnect(forge) }
                                }
                            }
                        }
                    }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                }
                Text(tr("Tokens are stored in macOS Keychain. Signing out removes them from this Mac only.")).font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 14).padding(.horizontal, 2)
        }
    }
}

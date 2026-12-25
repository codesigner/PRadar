import CryptoKit
import SwiftUI
import Security

struct Forge: Hashable, Identifiable, Codable {
    let rawValue: String
    static let github = Forge(rawValue: "github")
    static let gitea = Forge(rawValue: "gitea")
    static let allCases = [gitea, github]
    var isAccount: Bool { !Self.allCases.contains(self) }
    var platform: Forge { host == "github.com" ? .github : .gitea }
    static func account(_ session: [String:Any]) -> Forge? {
        guard let host = session["host"] as? String, let uid = session["uid"] as? Int, uid > 0,
              host == "github.com" || server(host) == host else { return nil }
        return Forge(rawValue: host + "-" + String(uid))
    }
    var id: String { rawValue }
    var tool: String { platform == .github ? "gh" : "gt" }
    var name: String { platform == .github ? "GitHub" : "Gitea" }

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
    var host: String {
        if isAccount, let split = rawValue.lastIndex(of: "-") { return String(rawValue[..<split]) }
        if self == .github { return "github.com" }
        return Self.server(UserDefaults.standard.string(forKey: "giteaHost") ?? "") ?? ""
    }
    func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              let domain = url.host, !host.isEmpty else { return false }
        let suffix = url.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        return domain.lowercased() + suffix == host
    }
    var clientID: String {
        if platform == .gitea {
            guard !host.isEmpty else { return "" }
            if let local = UserDefaults.standard.dictionary(forKey: "giteaClientIDs")?[host] as? String { return local }
            return ""
        }
        return (Bundle.main.object(forInfoDictionaryKey: name + "ClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var linked: Bool {
        get { UserDefaults.standard.bool(forKey: "linked." + host) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "linked." + host) }
    }
    var usesFile: Bool {
        get { UserDefaults.standard.bool(forKey: "localFile." + host) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "localFile." + host) }
    }
    var keychainPaused: Bool {
        get { UserDefaults.standard.bool(forKey: "keychainPaused." + rawValue) }
        nonmutating set {
            let key = "keychainPaused." + rawValue
            if newValue { UserDefaults.standard.set(true, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "PRadar",
         kSecAttrAccount as String: host]
    }
    func load(startup: Bool) throws -> [String: Any] {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = try KeychainAccess.perform(startup: startup) {
            SecItemCopyMatching(q as CFDictionary, &result)
        }
        if startup && status == errSecUserCanceled { throw LoginError.denied }
        guard status == errSecSuccess,
              let bytes = result as? Data,
              let session = try? JSONSerialization.jsonObject(with: bytes) as? [String:Any] else { throw LoginError.keychain }
        return session
    }
    func retire() throws {
        let result = try KeychainAccess.perform { SecItemDelete(query as CFDictionary) }
        guard result == errSecSuccess || result == errSecItemNotFound else { throw LoginError.keychain }
    }
}

enum LoginError: Error { case keychain, denied, file, invalid }

// The file-based login keychain uses a process-wide interaction setting.
// Serialize changes with startup reads and never wait for a dialog on the UI thread.
private enum KeychainAccess {
    static let lock = NSLock()
    static func perform<T>(startup: Bool = false, _ action: () throws -> T) throws -> T {
        if startup { lock.lock() }
        else if !lock.try() { throw LoginError.keychain }
        defer { lock.unlock() }
        if startup { return try action() }
        var prior = DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&prior) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { throw LoginError.keychain }
        defer { _ = SecKeychainSetUserInteractionAllowed(prior.boolValue) }
        return try action()
    }
}

struct CredentialFiles {
    var directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PRadar/Credentials", isDirectory: true)

    private func access<T>(_ host: String, _ action: (Int32, String) throws -> T) throws -> T {
        guard !host.isEmpty else { throw LoginError.file }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { throw LoginError.file }
            defer { close(dir) }
            var info = stat()
            guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
            else { throw LoginError.file }
            let name = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
            return try action(dir, name + ".json")
        } catch { throw LoginError.file }
    }

    func save(_ session: [String:Any], host: String) throws {
        try access(host) { dir, name in
            guard session["host"] as? String == host else { throw LoginError.file }
            let data = try JSONSerialization.data(withJSONObject: session)
            let tmp = UUID().uuidString
            let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw LoginError.file }
            defer { close(fd); unlinkat(dir, tmp, 0) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            guard renameat(dir, tmp, dir, name) == 0 else { throw LoginError.file }
        }
    }

    func load(_ host: String) throws -> [String:Any] {
        guard let value = try readIfPresent(host) else { throw LoginError.file }
        return value
    }

    func readIfPresent(_ host: String) throws -> [String:Any]? {
        try access(host) { dir, name in
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { return nil }
            guard fd >= 0 else { throw LoginError.file }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
                  let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
                  let value = try JSONSerialization.jsonObject(with: data) as? [String:Any],
                  value["host"] as? String == host else { throw LoginError.file }
            return value
        }
    }

    func remove(_ host: String) throws {
        try access(host) { dir, name in
            guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else { throw LoginError.file }
        }
    }
}

// Only the random wrapping key lives in Keychain. A unique account prevents
// an inaccessible key from being overwritten when protection is re-enabled.
struct VaultKeys {
    private static func query(_ id: String) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "PRadar.credentials",
         kSecAttrAccount as String: id]
    }
    var read: (String) throws -> SymmetricKey = { id in
        var q = query(id)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecUserCanceled { throw LoginError.denied }
        guard status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 else { throw LoginError.keychain }
        return SymmetricKey(data: bytes)
    }
    var create: (String, SymmetricKey) throws -> Void = { id, key in
        var q = query(id)
        q[kSecAttrLabel as String] = "PRadar"
        q[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        try KeychainAccess.perform {
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw LoginError.keychain }
        }
    }
    var delete: (String) -> Void = { id in
        _ = try? KeychainAccess.perform { SecItemDelete(query(id) as CFDictionary) }
    }
    var legacy: (Forge) throws -> [String:Any] = { try $0.load(startup: true) }
    var retire: (Forge) -> Void = { try? $0.retire() }
}

// Startup owns the store until prepare() finishes. All subsequent operations
// run on the main queue. Each commit atomically replaces the entire vault.
final class SessionCache {
    typealias Session = [String:Any]
    typealias Records = [String:Session]
    private let files: CredentialFiles
    private let keys: VaultKeys
    private let defaults: UserDefaults
    private let name = "PRadar/vault/v1"
    private var entries = Records()
    private var wrapping: (id: String, key: SymmetricKey)?
    private(set) var protected: Bool
    private(set) var ready = false

    init(files: CredentialFiles = CredentialFiles(), keys: VaultKeys = VaultKeys(), defaults: UserDefaults = .standard) {
        self.files = files
        self.keys = keys
        self.defaults = defaults
        protected = !defaults.bool(forKey: "unprotectedVault")
    }

    private func decode(_ value: Session, key: SymmetricKey?) throws -> Records {
        let records: Records
        if let key {
            guard let encoded = value["sealed"] as? String, let bytes = Data(base64Encoded: encoded),
                  let box = try? AES.GCM.SealedBox(combined: bytes),
                  let data = try? AES.GCM.open(box, using: key, authenticating: Data(name.utf8)),
                  let result = try? JSONSerialization.jsonObject(with: data) as? Records else { throw LoginError.file }
            records = result
        } else {
            guard let plain = value["records"] as? Records else { throw LoginError.file }
            records = plain
        }
        var normalized = Records()
        for (key, session) in records {
            guard let host = session["host"] as? String, !host.isEmpty else { throw LoginError.file }
            let target = Forge.account(session)?.rawValue ?? host
            guard (key == host || key == target), normalized[target] == nil else { throw LoginError.file }
            normalized[target] = session
        }
        return normalized
    }

    private func commit(_ records: Records, protect: Bool) throws {
        let old = wrapping
        var active = protect ? old : nil
        if !records.isEmpty && protect && active == nil {
            let id = UUID().uuidString
            let key = SymmetricKey(size: .bits256)
            try keys.create(id, key)
            active = (id, key)
        }
        do {
            if records.isEmpty {
                try files.remove(name)
                active = nil
            } else {
                var envelope: Session = ["host": name]
                if let active {
                    let data = try JSONSerialization.data(withJSONObject: records)
                    let box = try AES.GCM.seal(data, using: active.key, authenticating: Data(name.utf8))
                    guard let bytes = box.combined else { throw LoginError.file }
                    envelope["key"] = active.id
                    envelope["sealed"] = bytes.base64EncodedString()
                } else {
                    envelope["records"] = records
                }
                _ = try decode(envelope, key: active?.key)
                try files.save(envelope, host: name)
            }
        } catch {
            if let active, old == nil { keys.delete(active.id) }
            throw LoginError.file
        }
        entries = try decode(["records": records], key: nil)
        wrapping = active
        protected = protect
        defaults.removeObject(forKey: "skipLockedVault")
        defaults.set(!protect, forKey: "unprotectedVault")
        defaults.set(true, forKey: "vaultMigrated")
        ready = true
        if let old, active == nil { keys.delete(old.id) }
    }

    func prepare() throws {
        guard !ready else { return }
        let linked = Forge.allCases.filter { $0.linked }
        if defaults.bool(forKey: "skipLockedVault") {
            ready = true
        } else if let envelope = try files.readIfPresent(name) {
            if let id = envelope["key"] as? String {
                guard UUID(uuidString: id) != nil else { throw LoginError.file }
                let key = try keys.read(id)
                entries = try decode(envelope, key: key)
                wrapping = (id, key)
                protected = true
            } else {
                guard !protected else { throw LoginError.file }
                entries = try decode(envelope, key: nil)
            }
            ready = true
        } else if !defaults.bool(forKey: "vaultMigrated") && !linked.isEmpty {
            var records = Records()
            for f in linked {
                let session = try f.usesFile ? files.load(f.host) : keys.legacy(f)
                guard session["host"] as? String == f.host else { throw LoginError.file }
                records[f.host] = session
            }
            try commit(records, protect: linked.contains { !$0.usesFile })
            // Keep legacy items if the new file cannot be read back.
            guard (try? decode(files.load(name), key: wrapping?.key)) != nil else {
                ready = false
                entries.removeAll()
                wrapping = nil
                throw LoginError.file
            }
            for f in linked {
                if f.usesFile { try? files.remove(f.host) } else { keys.retire(f) }
                f.usesFile = false
            }
        } else {
            ready = true
        }
        for f in Forge.allCases {
            f.linked = accounts.contains { $0.host == f.host }
            f.keychainPaused = false
        }
    }

    func setProtection(_ enabled: Bool) throws {
        guard ready else { throw LoginError.keychain }
        if entries.isEmpty {
            // A denied vault stays untouched until the next successful sign-in.
            protected = enabled
            defaults.set(!enabled, forKey: "unprotectedVault")
            return
        }
        try commit(entries, protect: enabled)
    }

    func startWithoutKeychain() throws {
        guard !ready else { throw LoginError.invalid }
        // Never copy credentials out of a vault the user refused to unlock.
        defaults.set(true, forKey: "skipLockedVault")
        defaults.set(true, forKey: "vaultMigrated")
        defaults.set(true, forKey: "unprotectedVault")
        protected = false
        ready = true
        for f in Forge.allCases { f.linked = false; f.keychainPaused = false }
    }

    var accounts: [Forge] {
        entries.values.compactMap { record in
            Forge.account(record) ?? Forge.allCases.first { record["host"] as? String == $0.host }
        }.sorted { $0.rawValue < $1.rawValue }
    }

    private func key(for forge: Forge) -> String? {
        if forge.isAccount { return forge.rawValue }
        let matches = entries.filter { $0.value["host"] as? String == forge.host }
        return matches.count == 1 ? matches.first?.key : nil
    }
    func session(_ forge: Forge) -> Session? { key(for: forge).flatMap { entries[$0] } }

    func save(_ session: Session, for forge: Forge) throws {
        guard ready, !forge.host.isEmpty, session["host"] as? String == forge.host else { throw LoginError.invalid }
        var next = entries
        let target = Forge.account(session) ?? forge
        guard !forge.isAccount || Forge.account(session) == forge else { throw LoginError.invalid }
        next[forge.host] = nil
        next[target.isAccount ? target.rawValue : target.host] = session
        try commit(next, protect: protected)
        forge.linked = true
        forge.keychainPaused = false
    }

    func remove(_ forge: Forge) throws {
        guard ready else { throw LoginError.keychain }
        var next = entries
        guard let key = key(for: forge) else { throw LoginError.invalid }
        next[key] = nil
        try commit(next, protect: protected)
        forge.linked = accounts.contains { $0.host == forge.host }
    }

    func clearAll() { entries.removeAll(); wrapping = nil; ready = false }
}

struct GiteaCredentials {
    let host: String
    let username: String
    let password: String
    let otp: String

    init(host: String, username: String, password: String, otp: String) {
        self.host = host
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
        self.otp = otp.filter { !$0.isWhitespace }
    }

    var issue: String? {
        if host.isEmpty { return tr("Enter the Gitea server hostname without a page path.") }
        if username.isEmpty { return tr("Enter your Gitea username or email.") }
        let email = username.range(of: #"^[^@:/\\?#\s]+@[^@:/\\?#\s]+$"#, options: .regularExpression) != nil
        if !email && ([".", ".."].contains(username) || username.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) == nil) {
            return tr("Check your Gitea username or email address.")
        }
        if password.isEmpty { return tr("Enter your password.") }
        if !otp.isEmpty && otp.range(of: "^[0-9]{6}$", options: .regularExpression) == nil {
            return tr("Use a six-digit code or leave this empty if two-factor authentication is off.")
        }
        return nil
    }
    var valid: Bool { issue == nil }
}

final class Worker {
    let process = Process()
    private let input = Pipe()
    let forge: Forge
    let id = UUID()
    var cliUser: String?
    var suppliedClientID: String?
    var credentials: GiteaCredentials?
    var personalToken: String?
    init(_ forge: Forge) { self.forge = forge }
    func stop() { if process.isRunning { process.terminate() } }

    func submitCode(_ code: String) throws {
        guard process.isRunning, code.range(of: "^[0-9]{6}$", options: .regularExpression) != nil else {
            throw LoginError.invalid
        }
        try input.fileHandleForWriting.write(contentsOf: Data((code + "\n").utf8))
    }

    func run(login: Bool, includePrivate: Bool, session: SessionCache.Session?, result: @escaping ([String:Any]) -> Void) throws {
        var config: [String:Any] = ["host": forge.host, "client_id": suppliedClientID ?? forge.clientID,
                                    "login": login, "private": includePrivate, "progress": true]
        if let cliUser { config["cli_user"] = cliUser }
        if let credentials {
            self.credentials = nil
            guard login, forge == .gitea, credentials.valid, credentials.host == config["host"] as? String else {
                throw LoginError.invalid
            }
            config["credentials"] = ["username": credentials.username, "password": credentials.password, "otp": credentials.otp]
        }
        if let personalToken { config["personal_token"] = personalToken; self.personalToken = nil }
        if !login {
            guard let session, session["host"] as? String == forge.host else { throw LoginError.keychain }
            config["session"] = session
        }
        try execute(config, result: result)
    }

    func preview(_ repo: String, number: Int, session: SessionCache.Session) -> Details? {
        var response: Details?
        try? execute(["preview": repo, "number": number, "session": session]) { message in
            if let data = try? JSONSerialization.data(withJSONObject: message) {
                response = try? JSONDecoder().decode(Details.self, from: data)
            }
        }
        return response
    }

    func discover() -> [CLIAccount] {
        var accounts: [CLIAccount] = []
        try? execute(["discover": forge.tool]) { message in
            for row in message["accounts"] as? [[String:String]] ?? [] {
                guard let host = row["host"], let username = row["username"], !username.isEmpty,
                      self.forge == .github ? host == "github.com" : Forge.server(host) == host else { continue }
                accounts.append(CLIAccount(host: host, username: username))
            }
        }
        return accounts
    }

    private func execute(_ inputConfig: [String:Any], result: ([String:Any]) -> Void) throws {
        var config = inputConfig
        let output = Pipe()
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
        defer { try? sender.close() }
        _ = fcntl(sender.fileDescriptor, F_SETNOSIGPIPE, 1)
        try sender.write(contentsOf: JSONSerialization.data(withJSONObject: config) + Data([10]))
        config.removeAll()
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
        if let icon = Self.icons[forge.platform] {
            Image(nsImage: icon).renderingMode(.template).resizable()
                .frame(width: size, height: size)
                .foregroundColor(forge.platform == .gitea ? Color(nsColor: .systemGreen) : .primary)
                .help(forge.name).accessibilityLabel(forge.name)
        } else { Text(forge.name) }
    }
}

// Keep the password form's key loop local to its three AppKit editors.
// Once at either end, let macOS continue to the surrounding controls.
struct LoginFields: NSViewRepresentable {
    @Binding var username: String
    @Binding var password: String
    @Binding var otp: String
    let submit: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let fields: [NSTextField] = [NSTextField(), NSSecureTextField(), NSSecureTextField()]
        var form: LoginFields
        init(_ form: LoginFields) { self.form = form }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if field === fields[0] { form.username = field.stringValue }
            if field === fields[1] { form.password = field.stringValue }
            if field === fields[2] { form.otp = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            if control === fields[0] { return move(from: fields[0], by: 1) }
            form.submit()
            return true
        }

        func move(from field: NSTextField, by step: Int) -> Bool {
            guard let index = fields.firstIndex(where: { $0 === field }) else { return false }
            let target = index + step
            guard fields.indices.contains(target) else { return false }
            fields[target].selectText(nil)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let labels = [tr("Gitea username or email"), tr("Password"), tr("Two-factor code (if enabled)")]
        for (field, label) in zip(context.coordinator.fields, labels) {
            field.placeholderString = label
            field.setAccessibilityLabel(label)
            field.bezelStyle = .roundedBezel
            field.usesSingleLineMode = true
            field.delegate = context.coordinator
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }
    func updateNSView(_ stack: NSStackView, context: Context) {
        context.coordinator.form = self
        for (field, value) in zip(context.coordinator.fields, [username, password, otp]) {
            field.isEnabled = context.environment.isEnabled
            if field.stringValue != value { field.stringValue = value }
        }
    }
}

struct CLIAccount: Hashable {
    let host, username: String
}

struct AccountView: View {
    @ObservedObject var inbox: Inbox
    @State private var editingServer = Forge.gitea.host.isEmpty
    @State private var serverInput = Forge.gitea.host
    @State private var includePrivate = false

    @State private var showPasswordIssue = false
    private enum Method { case browser, password, cli }
    @State private var methods: [Forge:Method] = [:]
    private func method(_ forge: Forge) -> Method {
        #if DRAWER_TEST
        if forge == .gitea && methods[forge] == nil && ProcessInfo.processInfo.environment["LOGIN_PREVIEW"] != nil {
            return .password
        }
        #endif
        if let selected = methods[forge] { return selected }
        return inbox.suggested.contains(forge) ? .cli : .browser
    }
    private var usePassword: Bool { method(.gitea) == .password }
    @State private var username = ""
    @State private var password = ""
    @State private var otp = ""
    @State private var token = ""
    @State private var advanced = false
    private func select(_ method: Method, for forge: Forge) {
        methods[forge] = method
        inbox.suggested.remove(forge)
        inbox.problems[forge] = nil
        if forge == .gitea {
            showPasswordIssue = false
            password = ""; otp = ""; token = ""
            advanced = false
        }
        if method == .cli { inbox.discoverCLI(forge) }
    }
    private func loginMethod(_ forge: Forge) -> some View {
        Picker(tr("Sign-in method"), selection: Binding(
            get: { method(forge) }, set: { select($0, for: forge) }
        )) {
            Text(tr("Browser")).tag(Method.browser)
            if forge == .gitea { Text(tr("Password")).tag(Method.password) }
            Text(verbatim: forge.tool).tag(Method.cli)
        }.pickerStyle(.segmented).labelsHidden().controlSize(inbox.slim ? .small : .regular)
            .disabled(inbox.authorizing != nil)
    }
    private var credentials: GiteaCredentials {
        let server = editingServer ? Forge.server(serverInput) ?? "" : Forge.gitea.host
        return GiteaCredentials(host: server, username: username, password: password, otp: otp)
    }
    private func submitPassword() {
        let value = credentials
        guard inbox.authorizing == nil else { return }
        showPasswordIssue = !value.valid
        guard value.valid else {
            inbox.problems[.gitea] = nil
            return
        }
        if editingServer { selectServer(browser: false) }
        advanced = false
        password = ""
        otp = ""
        inbox.connect(.gitea, false, credentials: value)
    }
    private func submitNextCode() {
        let code = otp.filter { !$0.isWhitespace }
        guard code.range(of: "^[0-9]{6}$", options: .regularExpression) != nil else { return }
        otp = ""
        inbox.submitNextCode(code)
    }
    private var passwordForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            LoginFields(username: $username, password: $password, otp: $otp, submit: submitPassword)
                .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
            Text(tr("Creates a read-only PRadar token on Gitea. Your password and code are not saved."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue = credentials.issue, showPasswordIssue || !password.isEmpty || !otp.isEmpty {
                Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Button(tr("Sign in with password"), action: submitPassword)
                .buttonStyle(.borderedProminent).disabled(inbox.authorizing != nil)
        }.textFieldStyle(.roundedBorder).onDisappear { password = ""; otp = "" }
    }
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
                .onSubmit { if !usePassword { selectServer(browser: true) } }
                .onChange(of: serverInput) { _ in
                    if methods[.gitea] == nil { methods[.gitea] = .browser }
                    password = ""; otp = ""
                }
            if usePassword {
                passwordForm
                if !Forge.gitea.host.isEmpty {
                    Button(tr("Cancel")) { editingServer = false }
                }
            } else {
                let layout = inbox.narrow ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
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
    @ViewBuilder private func cliChoices(_ forge: Forge) -> some View {
        if let accounts = inbox.cliOptions[forge], !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(format: tr("Use an account signed in with %@?"), forge.tool)).bold()
                ForEach(accounts, id: \.self) { account in
                    Button {
                        if forge == .gitea {
                            serverInput = account.host
                            editingServer = false
                            password = ""; otp = ""; token = ""
                        }
                        inbox.connectCLI(forge, account)
                    } label: {
                        Label("@" + account.username + " · " + account.host, systemImage: "terminal")
                            .lineLimit(2).truncationMode(.middle)
                    }.buttonStyle(.borderedProminent)
                }
                Button(tr("Not Now")) {
                    select(.browser, for: forge)
                    inbox.cliOptions[forge] = nil
                    if inbox.suggested.isEmpty && !inbox.cliLinked.isEmpty { inbox.managing = false }
                }.controlSize(.small)
            }.disabled(inbox.authorizing != nil || inbox.locked)
        }
    }

    @ViewBuilder private func cliButton(_ forge: Forge) -> some View {
        if inbox.authorizing != forge && inbox.cliOptions[forge]?.isEmpty != false {
            Button {
                inbox.discoverCLI(forge)
            } label: {
                Label(String(format: tr("Sign in with %@"), forge.tool), systemImage: "terminal")
            }.disabled(inbox.authorizing != nil || inbox.scanning.contains(forge))
            if inbox.cliOptions[forge]?.isEmpty == true {
                Text(String(format: tr("No account found. Run %@ in Terminal, then try again."), forge.tool + " auth login"))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var giteaLogin: some View {
        VStack(alignment: .leading, spacing: 10) {
            if usePassword {
                passwordForm
            } else {
                Button(tr("Sign in with Gitea")) {
                    token = ""
                    inbox.connect(.gitea, false)
                }.buttonStyle(.borderedProminent).disabled(inbox.authorizing != nil)
            }
            DisclosureGroup(tr("Advanced"), isExpanded: $advanced) {
                Button(tr("Find PRadar in Gitea")) { inbox.openSetup() }
                    .disabled(inbox.authorizing != nil)
                Divider().padding(.vertical, 4)
                tokenForm.padding(.top, 6)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("Connect your accounts")).font(.title2.bold())
                Text(tr("Connect either service or both.")).foregroundStyle(.secondary)
                Toggle(tr("Protect tokens with macOS Keychain"), isOn: Binding(
                    get: { inbox.protection }, set: { inbox.switchProtection($0) }
                )).toggleStyle(.switch).disabled(inbox.busy)
                if !inbox.protection {
                    Text(tr("Local file · unencrypted")).foregroundStyle(.orange)
                }
                if let message = inbox.storageMessage {
                    Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(inbox.connected) { account in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            ForgeIcon(forge: account, size: 16)
                            Text("@" + (inbox.names[account] ?? "")).bold().lineLimit(1)
                            Spacer()
                            Button(tr("Sign out")) { inbox.disconnect(account) }.controlSize(.small)
                        }
                        Text(verbatim: account.host).foregroundStyle(.secondary)
                        if inbox.cliLinked.contains(account) {
                            Text(String(format: tr("Connected via %@. Signing out here keeps Terminal signed in."), account.tool)).font(.caption)
                        }
                        if let problem = inbox.problems[account] { Text(problem).foregroundStyle(.orange) }
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                if !inbox.connected.isEmpty { Text(tr("Add account")).font(.headline) }
                ForEach(Forge.allCases) { forge in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ForgeIcon(forge: forge, size: 20)
                            Text(forge.name).font(.headline)
                            Spacer()
                            if !inbox.slim && method(forge) != .cli { Text(forge.host).foregroundStyle(.secondary).lineLimit(1).help(forge.host) }
                            if forge == .gitea && !editingServer && method(forge) != .cli && inbox.workers[forge] == nil {
                                Button(tr("Change server")) {
                                    serverInput = forge.host
                                    token = ""
                                    editingServer = true
                                }.controlSize(.small)
                            }
                        }
                        if inbox.slim && !forge.host.isEmpty && method(forge) != .cli {
                            Text(forge.host).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(forge.host)
                        }
                        if let username = inbox.names[forge] {
                            Label("@" + username, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        if let problem = inbox.problems[forge] {
                            Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let code = inbox.codes[forge] {
                            Text(tr("Enter this code on GitHub")).font(.callout)
                            let layout = inbox.slim ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                            layout {
                                Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
                                Button(tr("Copy code")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(code, forType: .string)
                                }
                            }
                        }
                        if inbox.authorizing != forge { loginMethod(forge) }
                        if inbox.authorizing == forge {
                            if forge == .gitea && inbox.waitingForCode {
                                Text(tr("Email verified. Wait for your authenticator to show a new code, then enter it within two minutes."))
                                    .fixedSize(horizontal: false, vertical: true)
                                SecureField(tr("New six-digit code"), text: $otp)
                                    .textFieldStyle(.roundedBorder).onSubmit { submitNextCode() }
                                    .onDisappear { otp = "" }
                                HStack {
                                    Button(tr("Continue"), action: submitNextCode).buttonStyle(.borderedProminent)
                                    Button(tr("Cancel")) { inbox.cancel(forge) }
                                }
                            } else {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text(tr("Waiting for authorization…"))
                                    Spacer()
                                    Button(tr("Cancel")) { inbox.cancel(forge) }
                                }
                            }
                        } else if method(forge) == .cli {
                            if inbox.scanning.contains(forge) {
                                ProgressView().controlSize(.small)
                            } else {
                                cliChoices(forge)
                                cliButton(forge)
                            }
                        } else if forge == .gitea && editingServer {
                            serverForm
                        } else if forge == .gitea {
                            giteaLogin
                        } else if forge.clientID.isEmpty {
                            Text(tr("Browser sign-in is unavailable in this build.")).foregroundStyle(.secondary)
                        } else {
                            if forge == .github {
                                Toggle(tr("Include private repositories (repo scope)"), isOn: $includePrivate)
                                if includePrivate { Text(tr("GitHub grants write access with repo. This app only reads PR data.")).font(.caption) }
                            }
                            Button(tr("Sign in with GitHub")) {
                                inbox.connect(forge, includePrivate)
                            }.buttonStyle(.borderedProminent).disabled(inbox.authorizing != nil)
                        }
                    }.disabled(inbox.locked).padding(inbox.slim ? 9 : 15).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                }
                Text(tr("One key protects all accounts. Turning protection off saves tokens in plain text. If you deny access at launch, sign in again.")).font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 14).padding(.horizontal, 2)
        }.onReceive(inbox.drawerHidden) {
            showPasswordIssue = false
            password = ""
            otp = ""
            token = ""
        }
    }
}

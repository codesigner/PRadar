@preconcurrency import WebKit
import CryptoKit
import AppKit

extension Delegate {
    private func testSessionCache() throws {
        let a = Forge.gitea, b = Forge.github
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let files = CredentialFiles(directory: root)
        for f in Forge.allCases { f.linked = true; f.usesFile = false }
        defer {
            for f in Forge.allCases { f.linked = false; f.usesFile = false; f.keychainPaused = false }
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        var stored = [String:SymmetricKey]()
        var reads = 0, legacy = 0, retired = 0
        var denied = false, blocked = false
        let keys = VaultKeys(read: { id in
            reads += 1
            if denied { throw LoginError.denied }
            guard let key = stored[id] else { throw LoginError.keychain }
            return key
        }, create: { id, key in
            if blocked { throw LoginError.keychain }
            precondition(key.bitCount == 256)
            stored[id] = key
        }, delete: { id in stored[id] = nil }, legacy: { f in
            legacy += 1
            return ["host": f.host, "revision": 1, "marker": "synthetic-session"]
        }, retire: { _ in retired += 1 })
        func store() -> SessionCache { SessionCache(files: files, keys: keys, defaults: prefs) }
        let first = store()
        try first.prepare()
        precondition(first.protected && legacy == 2 && retired == 2 && stored.count == 1)
        let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        precondition(paths.count == 1)
        let path = paths[0]
        for (url, mode) in [(root, 0o700), (path, 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            precondition(attrs[.posixPermissions] as? Int == mode)
        }
        func visible() throws -> Bool { try String(contentsOf: path, encoding: .utf8).contains("synthetic-session") }
        let clear = try visible()
        precondition(!clear)
        let second = store()
        try second.prepare()
        for _ in 0..<60 {
            try second.prepare()
            precondition(second.session(a) != nil && second.session(b) != nil)
        }
        try second.save(["host": a.host, "revision": 2], for: a)
        precondition(reads == 1 && legacy == 2 && stored.count == 1)
        try second.setProtection(false)
        let plain = try visible()
        precondition(plain && stored.isEmpty)
        let third = store()
        try third.prepare()
        precondition(!third.protected && reads == 1 && third.session(a)?["revision"] as? Int == 2)
        blocked = true
        do { try third.setProtection(true); preconditionFailure() } catch LoginError.keychain {}
        precondition(!third.protected)
        blocked = false
        try third.setProtection(true)
        let valid = try Data(contentsOf: path)
        var json = try JSONSerialization.jsonObject(with: valid) as! [String:Any]
        var bytes = Data(base64Encoded: json["sealed"] as! String)!
        bytes[0] ^= 1
        json["sealed"] = bytes.base64EncodedString()
        try JSONSerialization.data(withJSONObject: json).write(to: path)
        do { try store().prepare(); preconditionFailure() } catch LoginError.file {}
        try valid.write(to: path)
        denied = true
        let fourth = store()
        do { try fourth.prepare(); preconditionFailure() } catch LoginError.denied {}
        try fourth.startWithoutKeychain()
        precondition(!a.linked && !b.linked && !fourth.protected)
        let count = reads
        try store().prepare()
        try fourth.save(["host": a.host], for: a)
        try fourth.save(["host": b.host], for: b)
        try fourth.remove(a)
        let fifth = store()
        try fifth.prepare()
        precondition(fifth.session(a) == nil && fifth.session(b) != nil && reads == count)
        try fifth.remove(b)
        precondition(!FileManager.default.fileExists(atPath: path.path))
        try fifth.save(["host": b.host, "cli_user": "alice", "uid": 12], for: b)
        let restored = store()
        try restored.prepare()
        precondition(b.linked && restored.session(b)?["cli_user"] as? String == "alice")
        try restored.remove(b)
        precondition(!b.linked && restored.session(b) == nil)
        try restored.save(["host": b.host, "cli_user": "bob", "uid": 13], for: b)
        precondition(restored.session(b)?["cli_user"] as? String == "bob")
        try restored.remove(b)
        print("Vault migration, one startup read, authentication, rotation, opt-out, denial and sign-out passed")
    }

    private func testPasswordTabOrder() {
        func editors(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap(editors)
        }
        let fields = editors(surface)
        guard let email = fields.first(where: { $0.placeholderString == tr("Gitea username or email") }),
              let password = fields.first(where: { $0.placeholderString == tr("Password") }),
              let code = fields.first(where: { $0.placeholderString == tr("Two-factor code (if enabled)") }) else {
            print("Login editors missing"); exit(5)
        }
        precondition(password is NSSecureTextField && code is NSSecureTextField)
        email.selectText(nil)
        func tab(_ target: NSTextField, reverse: Bool = false) {
            let key = reverse ? "\u{19}" : "\t"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: reverse ? [.shift] : [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: key, charactersIgnoringModifiers: "\t",
                                         isARepeat: false, keyCode: 48)!
            window.sendEvent(event)
            guard let editor = target.currentEditor(), editor === window.firstResponder else {
                print("Tab missed", target.placeholderString ?? "field"); exit(6)
            }
        }
        tab(password)
        tab(code)
        tab(password, reverse: true)
        tab(email, reverse: true)
        window.makeFirstResponder(nil)
        print("Login Tab and Shift-Tab passed")
    }

    private func testSidebarSpace() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let visible = CGRect(x: 50, y: 0, width: 1550, height: 975)
        let space = SidebarSpace(screen: screen, visible: visible,
                                 sidebar: CGRect(x: 54, y: 8, width: 490, height: 959), primaryTop: 1000)
        precondition(space.work.minY == 25 && space.left == 548)
        precondition(space.adjusted(space.work) == CGRect(x: 548, y: 25, width: 1052, height: 975))
        precondition(space.adjusted(CGRect(x: 70, y: 45, width: 600, height: 460)) ==
                     CGRect(x: 548, y: 45, width: 600, height: 460))
        precondition(space.adjusted(CGRect(x: 600, y: 45, width: 600, height: 460)) == nil)
        precondition(space.adjusted(CGRect(x: -1200, y: 45, width: 1300, height: 460)) == nil)
        let second = SidebarSpace(screen: screen.offsetBy(dx: -1600, dy: 100),
                                  visible: visible.offsetBy(dx: -1600, dy: 100),
                                  sidebar: CGRect(x: -1546, y: 108, width: 360, height: 959), primaryTop: 1000)
        precondition(second.work.minY == -75 && second.adjusted(second.work)?.minX == -1182)
        let shifted = space.adjusted(space.work)!
        let record = WindowRoom.Placement(original: space.work, applied: shifted)
        let moved = shifted.offsetBy(dx: -70, dy: 0)
        precondition(record.restore(ifUnchanged: shifted) == space.work)
        precondition(record.restore(ifUnchanged: moved) == nil)
        precondition(WindowRoom.Placement.manuallyMoved(before: shifted, after: moved, dragged: true))
        precondition(!WindowRoom.Placement.manuallyMoved(before: shifted, after: shifted, dragged: true))
        precondition(!WindowRoom.Placement.manuallyMoved(before: shifted, after: moved, dragged: false))
        print("Dock, resize, manual positioning, restore and multiple display geometry passed")
    }

    func runDrawerTest() {
        precondition(BrandIcon.app.isValid && BrandIcon.app.representations.count >= 5)
        precondition(status.button?.image?.isTemplate == true && BrandIcon.menu.size == NSSize(width: 20, height: 18))
        testSidebarSpace()
        inbox.mini = false
        placeGrip()
        inbox.pinned = false
        let pinModel = Inbox()
        var trusted = false
        pinModel.pinChanged = { [weak pinModel] in pinModel?.updateWindowAccess(trusted: trusted) }
        pinModel.togglePin()
        precondition(pinModel.pinned && pinModel.showingPinGuide && pinModel.needsWindowAccess)
        pinModel.showingPinGuide = false
        pinModel.updateWindowAccess(trusted: false)
        precondition(pinModel.pinned && !pinModel.showingPinGuide && pinModel.needsWindowAccess)
        let restored = Inbox()
        restored.updateWindowAccess(trusted: false)
        precondition(restored.pinned && !restored.showingPinGuide && restored.needsWindowAccess)
        pinModel.togglePin()
        precondition(!pinModel.needsWindowAccess && !pinModel.showingPinGuide)
        pinModel.togglePin()
        precondition(pinModel.showingPinGuide)
        trusted = true
        pinModel.updateWindowAccess(trusted: trusted)
        precondition(!pinModel.showingPinGuide && !pinModel.needsWindowAccess)
        pinModel.togglePin()
        pinModel.togglePin()
        precondition(pinModel.pinned && !pinModel.showingPinGuide && !pinModel.needsWindowAccess)
        pinModel.togglePin()
        print("Pin guidance, deferral, restore and grant passed")
        let lang = Bundle.main.preferredLocalizations.first!
        if let expected = ProcessInfo.processInfo.environment["EXPECTED_LANG"] {
            precondition(lang == expected, "Expected \(expected), got \(lang)")
        }
        let name = ["en": "Mention", "zh-Hans": "评论提及", "zh-Hant": "留言提及"]
        precondition(eventName("评论提及") == name[lang])
        let notice = String(format: tr("PRadar · %ld pending"), 4)
        print(lang, notice, eventName("团队邀请"), tr("Review list"))
        precondition(notice.contains("4"))
        precondition(Forge.server("https://Git.Example.org:443/") == "git.example.org")
        precondition(Forge.server("git.example.org:3000") == "git.example.org:3000")
        for invalid in ["http://git.example.org", "github.com", "a@b", "abc/def", "host:99999", ""] {
            precondition(Forge.server(invalid) == nil)
        }
        UserDefaults.standard.set("git.example.org", forKey: "giteaHost")
        precondition(Forge.gitea.accepts(URL(string: "https://git.example.org/o/r")!))
        precondition(!Forge.gitea.accepts(URL(string: "https://git.example.org:3000/o/r")!))
        let path = "/user/settings/applications"
        for (url, valid) in [("https://git.example.org" + path, true),
                             ("https://git.example.org" + path + "/oauth2/12", true),
                             ("https://git.example.org/user/login", false),
                             ("https://other.example.org" + path, false),
                             ("https://git.example.org:3000" + path, false),
                             ("http://git.example.org" + path, false)] {
            precondition(GiteaSetup.settingsURL(URL(string: url)!, host: Forge.gitea.host) == valid)
        }
        func validPassword(_ name: String, _ otp: String) -> Bool {
            GiteaCredentials(host: Forge.gitea.host, username: name, password: "test", otp: otp).valid
        }
        precondition(validPassword("alice", "") && validPassword("alice", "012345"))
        precondition(validPassword(" alice ", "012 345") && validPassword("alice+pr@example.org", ""))
        precondition(!validPassword("alice", "123") && !validPassword("alice:bob", ""))
        let invalid = GiteaCredentials(host: Forge.gitea.host, username: "alice@@example.org", password: "test", otp: "")
        precondition(invalid.issue == tr("Check your Gitea username or email address."))
        precondition(GiteaCredentials(host: "", username: "alice", password: "test", otp: "").issue != nil)
        precondition(GiteaCredentials(host: Forge.gitea.host, username: "alice", password: "", otp: "").issue != nil)
        let login = Inbox()
        login.authorizing = .gitea
        login.receive(["next_otp":true], from:.gitea)
        precondition(login.waitingForCode)
        login.cancel(.gitea)
        precondition(!login.waitingForCode && login.authorizing == nil)
        try! testSessionCache()
        let model = Inbox()
        let pr = RosterPR(id: "pr", repo: "o/r", title: "Example", author: "bob", url: "https://git.example.org/o/r/pulls/1",
                          number: 1, updated: 1, personal: true, reviewed: true, groups: ["Alpha"])
        func event(_ id: String) -> Event {
            Event(id: id, kind: "评论提及", title: pr.title, repo: pr.repo, actor: pr.author, author: pr.author,
                  target: "alice", url: pr.url + "#comment", state: "open", number: 1, time: Int(Date().timeIntervalSince1970) - (id == "first" ? 120 : 420),
                  excerpt: "Please review this change", answered: false)
        }
        let account = UUID().uuidString
        func load(_ events: [Event]) {
            model.apply(Snapshot(account: account, login: "alice", error: "", updated: 0, items: events, roster: [pr]))
        }
        let first = event("first"), second = event("second")
        load([])
        precondition(model.pending == 0 && model.roster.count == 1)
        load([first, second, event("third"), event("fourth")])
        precondition(model.pendingNotices(for: .gitea).count == 4)
        load([first, second])
        precondition(model.roster.isEmpty && model.pending == 2)
        let notices = model.pendingNotices(for: .gitea)
        precondition(notices.count == 2 && notices[0].id != notices[1].id)
        let request = notices[1].request(announce: false)
        precondition(request.content.interruptionLevel == .passive && request.content.sound == nil)
        precondition(request.content.title == eventName(first.kind) + " · o/r #1")
        precondition(request.content.subtitle == first.title && request.content.body.contains("bob → alice"))
        precondition(request.content.body.contains("Please review this change"))
        precondition(request.content.userInfo["url"] as? String == first.url)
        precondition(notices[0].request(announce: true).content.interruptionLevel == .active)
        model.toggle(first)
        precondition(model.pendingNotices(for: .gitea) == [notices[0]])
        precondition(model.roster.isEmpty && model.pending == 1)
        model.toggle(second)
        precondition(model.roster.count == 1 && model.pending == 0)
        precondition(model.pendingNotices(for: .gitea).isEmpty)
        model.toggle(first)
        precondition(model.pendingNotices(for: .gitea) == [notices[1]])
        precondition(model.roster.isEmpty && model.pending == 1)
        let gitHubAccount = "github.com-" + account
        let gh = RosterPR(id: "gh", repo: pr.repo, title: pr.title, author: pr.author,
                          url: "https://github.com/o/r/pull/1", number: 1, updated: 1,
                          personal: true, reviewed: false, groups: [])
        model.apply(Snapshot(account: gitHubAccount, login: "me", error: "", updated: 0, items: [], roster: [gh]))
        precondition(model.roster.count == 1 && model.roster.first?.forge == .github)
        precondition(ForgeIcon.icons.count == 2 && model.multiplePlatforms)
        model.platform = .github
        precondition(model.visibleItems.isEmpty && model.visibleRoster.count == 1 && model.pending == 1)
        let gitEvent = Event(id: first.id, kind: "个人邀请", title: "GitHub review", repo: gh.repo,
            actor: "bob", author: "bob", target: "me", url: gh.url, state: "open", number: 1,
            time: Int(Date().timeIntervalSince1970), excerpt: nil, answered: false)
        let gitSnapshot = Snapshot(account: gitHubAccount, login: "me", error: "", updated: 0, items: [gitEvent], roster: [gh])
        model.apply(gitSnapshot)
        precondition(model.countPending(.github) == 1 && model.countPending(.gitea) == 1 && model.pending == 2)
        precondition(model.visibleItems.count == 1 && model.visibleRoster.isEmpty)
        precondition(model.pendingNotices(for: .github).first?.id != notices[1].id)
        precondition(model.pendingNotices(for: .gitea) == [notices[1]])
        print("Pending notification content, routing and account separation passed")
        model.toggle(model.visibleItems[0])
        precondition(model.pending == 1 && model.visibleRoster.count == 1 && model.countPending(.github) == 0)
        model.platform = .gitea
        precondition(model.visibleItems.count == 2 && model.visibleRoster.isEmpty)
        model.platform = nil
        precondition(model.visibleItems.count == 3 && model.visibleRoster.count == 1)
        func invite(_ id: String, _ target: String, _ time: Int, answered: Bool = false) -> Event {
            Event(id: id, kind: target == "alice" ? "个人邀请" : "团队邀请", title: pr.title,
                  repo: pr.repo, actor: "sam", author: pr.author, target: target, url: pr.url, state: "open",
                  number: 1, time: time, excerpt: nil, answered: answered)
        }
        let team = invite("team", "Alpha", 10), direct = invite("direct", "alice", 20)
        load([team])
        let teamNotice = model.pendingNotices(for: .gitea)[0]
        model.toggle(team)
        load([direct, team, invite("team2", "Beta", 15), first, second])
        let merged = model.items.first { $0.id == direct.id }!
        precondition(merged.kinds == ["个人邀请", "团队邀请"] && merged.time == 20)
        precondition(merged.invitations.map(\.target) == ["alice", "Alpha", "Beta"])
        precondition(model.countPending(.gitea) == 2 && model.visibleItems.count == 4)
        let mergedNotices = model.pendingNotices(for: .gitea)
        precondition(mergedNotices.count == 2 && mergedNotices.first?.id == teamNotice.id)
        precondition(mergedNotices.first?.body.contains("Alpha") == true)
        model.toggle(merged)
        load([team, direct])
        precondition(model.pending == 0 && model.pendingNotices(for: .gitea).isEmpty)
        model.toggle(model.items.first { $0.id == direct.id }!)
        precondition(model.pending == 1)
        load([invite("old", "Alpha", 10, answered: true), invite("new", "alice", 30)])
        precondition(model.pending == 1 && model.pendingNotices(for: .gitea).count == 1)
        precondition(model.pendingNotices(for: .gitea)[0].eventID == "new")
        let ghTeam = Event(id: "gh-team", kind: "团队邀请", title: gh.title, repo: gh.repo, actor: "sam",
                           author: gh.author, target: "Core", url: gh.url, state: "open", number: 1,
                           time: 40, excerpt: nil, answered: false)
        model.apply(Snapshot(account: gitHubAccount, login: "me", error: "", updated: 0,
                             items: [gitEvent, ghTeam], roster: [gh]))
        precondition(model.pending == 2 && model.pendingNotices(for: .github).count == 1)
        precondition(model.pendingNotices(for: .github)[0].id != teamNotice.id)
        print("Merged requests, independent mentions, per-account notices and reopening passed")
        UserDefaults.standard.removeObject(forKey: "done." + gitHubAccount)
        UserDefaults.standard.removeObject(forKey: "done." + account)
        print("Queue priority, multiple events, handling and restoration passed")
        func stroke(_ start: Float, _ end: Float) {
            func pair(_ x: Float) -> [Contact] {
                [Contact(id: 1, x: x, y: 0.5), Contact(id: 2, x: x + 0.1, y: 0.5)]
            }
            var swipe = Swipe()
            _ = swipe.sample(pair(start), time: 0)
            if let action = swipe.sample(pair(end), time: 0.2) { handle(action) }
        }
        if ProcessInfo.processInfo.environment["CLI_PREVIEW"] != nil {
            inbox.suggested = [.github, .gitea]
            inbox.cliOptions = [.github: [CLIAccount(host: "github.com", username: "alice")],
                                .gitea: [CLIAccount(host: "git.example.org", username: "alice")]]
        } else if ProcessInfo.processInfo.environment["MERGE_PREVIEW"] != nil {
            inbox.apply(Snapshot(account: account, login: "alice", error: "", updated: 0,
                                 items: [first, invite("direct", "alice", first.time + 60),
                                         invite("team", "Alpha", first.time - 30)], roster: [pr]))
        } else if ProcessInfo.processInfo.environment["LOGIN_PREVIEW"] == nil {
            inbox.apply(Snapshot(account: account, login: "example", error: "", updated: 0, items: [first,second], roster: [pr]))
            precondition(!inbox.multiplePlatforms)
            inbox.apply(gitSnapshot)
        }
        if let preview = ProcessInfo.processInfo.environment["CARD_PREVIEW"] {
            let now = Int(Date().timeIntervalSince1970)
            let repo = "open-source-team/observability-and-developer-tools"
            let previews = ["评论提及", "团队邀请", "个人邀请", "重新评审"].enumerated().map { index, kind in
                Event(id: "preview-\(index)", kind: kind,
                      title: index == 1 ? "修复筛选器更新后列表滚动位置丢失的问题" : "Keep selected filters when switching between review queues",
                      repo: index == 2 ? "example/app" : repo, actor: "developer-with-long-name",
                      author: "contributor-with-long-name", target: "reviewer-account", url: pr.url,
                      state: index == 3 ? "closed" : "open", number: 12345 + index,
                      time: now - 183900 - index * 23635,
                      excerpt: index == 0 ? "Could you check the empty state and the navigation after switching accounts?" : nil,
                      answered: preview == "done")
            }
            let review = RosterPR(id: "review", repo: repo, title: previews[0].title, author: previews[0].author,
                                  url: pr.url, number: 98765, updated: now, personal: true, reviewed: true,
                                  groups: ["Frontend Platform", "Design Systems"])
            inbox.apply(Snapshot(account: account, login: "reviewer-account", error: "", updated: 0,
                                 items: previews, roster: [review]))
            inbox.managing = false
        }
        precondition(!expanded && grip.isVisible)
        UserDefaults.standard.removeObject(forKey: "drawerWidth")
        precondition(preferredWidth == 245)
        stroke(0.35, 0.65)
        precondition(!expanded && !window.isVisible)
        stroke(0.02, 0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard self.expanded, self.window.isVisible,
                  let screen = self.window.screen,
                  abs(self.window.frame.minX - screen.visibleFrame.minX - 4) < 1,
                  self.surface.frame.minX == 0 else { print("Open failed"); exit(1) }
            precondition(self.window.frame.width == ResizeHandle.defaultWidth)
            print("Left drawer visible", self.window.frame)
            if ProcessInfo.processInfo.environment["LOGIN_PREVIEW"] != nil {
                self.testPasswordTabOrder()
            }
            if ProcessInfo.processInfo.environment["CARD_PREVIEW"] == "roster" {
                self.inbox.railSelection.send(.reviews)
            }
            if ProcessInfo.processInfo.environment["PIN_GUIDE_TEST"] != nil {
                self.resizeDrawer(160)
                self.inbox.pinChanged = { [weak self] in self?.inbox.updateWindowAccess(trusted: false) }
                self.inbox.togglePin()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    guard let sheet = self.window.attachedSheet, sheet.isVisible else {
                        print("Missing pin guide sheet")
                        exit(3)
                    }
                    print("Pin guide visible", sheet.frame.size)
                    self.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                    self.inbox.pinned = false
                    UserDefaults.standard.removeObject(forKey: "drawerWidth")
                    exit(0)
                }
                return
            }
            let origin = self.window.frame.minX
            self.inbox.pinned = true
            precondition(Inbox().pinned)
            self.hide()
            self.handle(.close)
            self.window.cancelOperation(nil)
            self.toggle()
            self.applicationDidChangeScreenParameters(Notification(name: NSApplication.didChangeScreenParametersNotification))
            precondition(self.expanded && self.window.isVisible && !self.grip.isVisible)
            precondition(self.window.frame.minX == origin)
            self.inbox.pinned = false
            precondition(!Inbox().pinned)
            print("Pinned drawer position, dismissal and persistence passed")
            func preview(_ suffix: String) {
                guard let dir = ProcessInfo.processInfo.environment["PREVIEW_DIR"] else { return }
                self.surface.layoutSubtreeIfNeeded()
                let bounds = self.surface.bounds
                let bitmap = self.surface.bitmapImageRepForCachingDisplay(in: bounds)!
                self.surface.cacheDisplay(in: bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: dir).appendingPathComponent(lang + suffix + ".png"))
            }
            preview("-wide")
            let handle = self.resizeHandle
            func event(_ type: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 120), modifierFlags: [],
                                   timestamp: 0, windowNumber: self.window.windowNumber, context: nil,
                                   eventNumber: 1, clickCount: clicks, pressure: 1)!
            }
            precondition(self.surface.hitTest(NSPoint(x: self.window.frame.width - 6, y: 120)) === handle)
            handle.mouseDown(with: event(.leftMouseDown, self.window.frame.width - 6))
            handle.mouseDragged(with: event(.leftMouseDragged, ResizeHandle.formWidth - 6))
            preview("-slim")
            handle.mouseDragged(with: event(.leftMouseDragged, self.inbox.minimumWidth - 6))
            precondition(self.inbox.atMinimum && !self.inbox.willMinimize && self.inbox.slim)
            handle.mouseUp(with: event(.leftMouseUp, self.inbox.minimumWidth - 6))
            precondition(!self.inbox.mini && self.preferredWidth == self.inbox.minimumWidth)
            precondition(self.window.frame.width == self.inbox.minimumWidth && self.window.frame.minX == origin)
            precondition(!self.inbox.atMinimum && !self.inbox.willMinimize)
            precondition(self.inbox.narrow)
            preview("")
            if !self.inbox.showAccounts {
                precondition(self.inbox.iconsOnly && self.window.frame.width == 160)
                self.inbox.managing = true
                self.show(focus: false)
                precondition(self.window.frame.width == 240 && !self.inbox.iconsOnly)
                self.inbox.managing = false
                self.show(focus: false)
                precondition(self.window.frame.width == 160 && self.inbox.iconsOnly)
            }
            handle.mouseDown(with: event(.leftMouseDown, self.inbox.minimumWidth - 6))
            handle.mouseDragged(with: event(.leftMouseDragged, 634))
            handle.mouseUp(with: event(.leftMouseUp, 634))
            precondition(self.window.frame.width == 640 && self.surface.frame.width == 640)
            precondition(self.preferredWidth == 640 && self.window.frame.minX == origin && !self.inbox.narrow)
            self.show()
            precondition(self.window.frame.width == 640 && handle.frame.maxX == 640)
            handle.mouseDown(with: event(.leftMouseDown, 634, clicks: 2))
            precondition(self.window.frame.width == ResizeHandle.defaultWidth && self.preferredWidth == ResizeHandle.defaultWidth)
            print("Width drag, persistence, left alignment and double-click reset passed")
            handle.mouseDown(with: event(.leftMouseDown, ResizeHandle.defaultWidth - 6))
            handle.mouseDragged(with: event(.leftMouseDragged, self.inbox.minimumWidth - ResizeHandle.collapseDistance - 7))
            precondition(self.inbox.willMinimize)
            handle.mouseUp(with: event(.leftMouseUp, self.inbox.minimumWidth - ResizeHandle.collapseDistance - 7))
            precondition(self.inbox.mini && Inbox().mini && self.rail.isVisible && !self.window.isVisible)
            let railFrame = self.rail.frame
            precondition(railFrame.minX == origin && railFrame.width == 46 && railFrame.maxY == screen.visibleFrame.maxY - 8)
            precondition(self.preferredWidth == ResizeHandle.defaultWidth && !self.grip.isVisible)
            if let dir = ProcessInfo.processInfo.environment["PREVIEW_DIR"], let view = self.rail.contentView {
                view.layoutSubtreeIfNeeded()
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: dir).appendingPathComponent("rail-" + lang + ".png"))
            }
            self.evaluateHover(at: CGPoint(x: railFrame.midX, y: railFrame.midY))
            precondition(self.expanded && self.window.frame.minX == railFrame.maxX + 4)
            precondition(self.window.frame.width == ResizeHandle.defaultWidth && self.reservedFrame == railFrame)
            self.evaluateHover(at: CGPoint(x: self.window.frame.midX, y: self.window.frame.midY))
            precondition(self.expanded)
            self.selectRail(.accounts)
            precondition(self.inbox.managing)
            self.selectRail(.events)
            precondition(!self.inbox.managing)
            self.evaluateHover(at: CGPoint(x: screen.frame.maxX, y: screen.frame.minY))
            precondition(!self.expanded && self.rail.isVisible)
            self.selectRail(.expand)
            precondition(!self.inbox.mini && !Inbox().mini && self.expanded && !self.rail.isVisible)
            precondition(self.window.frame.minX == origin && self.window.frame.width == ResizeHandle.defaultWidth)
            print("Compact mode, hover, queue shortcuts and previous width passed")
            stroke(0.5, 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard !self.expanded, !self.window.isVisible, self.grip.isVisible else { print("Close failed"); exit(2) }
                print("Drawer closed and grip restored")
                SetupPageTests.run()
            }
        }
    }
}

private final class SetupPageTests: NSObject, WKNavigationDelegate {
    private let page = WKWebView()
    private let host = "git.example.org"
    private var cases: [(String,String,String)] = []
    private static var running: SetupPageTests?

    static func run() {
        running = SetupPageTests()
        running?.start()
    }

    private func start() {
        let base = GiteaSetup.path
        let app = UUID().uuidString
        let form = """
        <details><form method="post" action="\(base)/oauth2">
        <input name="application_name"><textarea name="redirect_uris"></textarea>
        <input type="checkbox" name="confidential_client" checked></form></details>
        """
        let edit = """
        <input readonly id="client-id" value="\(app)">
        <input name="application_name" value="PRadar">
        <textarea name="redirect_uris">http://127.0.0.1/</textarea>
        <input type="checkbox" name="confidential_client">
        """
        let link = """
        <div class="flex-item"><div class="flex-item-title">PRadar</div>
        <a href="\(base)/oauth2/7">Edit</a></div>
        """
        cases = [(base, link + form, "edit:7"),
                 (base, form, "review"),
                 (base + "/oauth2", edit, app),
                 (base + "/oauth2/7", edit, app),
                 (base + "/oauth2/7", edit.replacingOccurrences(of: "127.0.0.1", with: "example.org"), ""),
                 (base + "/oauth2/7", edit.replacingOccurrences(of: "<input type=", with: "<input checked type="), ""),
                 ("/user/login", edit, "")]
        page.navigationDelegate = self
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { print("WebKit fixture timeout"); exit(4) }
        next()
    }

    private func next() {
        guard let (path, html, _) = cases.first else {
            print("Gitea setup pages passed")
            exit(0)
        }
        page.loadHTMLString(html, baseURL: URL(string: "https://" + host + path))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let expected = cases.removeFirst().2
        let script = """
        (() => {
            const result = \(GiteaSetup.script(host: host));
            if (result === 'review' && (!document.querySelector('details').open ||
                document.querySelector('input').value !== 'PRadar' ||
                document.querySelector('textarea').value !== 'http://127.0.0.1/' ||
                document.querySelector('input[type=checkbox]').checked)) return 'invalid';
            return result;
        })()
        """
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            guard (try? result.get()) as? String == expected else {
                print("WebKit fixture failed", expected, result)
                exit(3)
            }
            self.next()
        }
    }
}

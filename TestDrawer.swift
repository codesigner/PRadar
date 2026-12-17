import AppKit

extension Delegate {
    private func testSessionCache() throws {
        // The drawer test has its own preferences domain and never calls Security.
        let a = Forge.gitea, b = Forge.github
        for f in Forge.allCases { f.usesFile = false; f.linked = true; f.keychainPaused = false }
        defer {
            for f in Forge.allCases { f.linked = false; f.keychainPaused = false }
        }
        var reads: [Forge:Int] = [:]
        var writes = 0
        var denyWrite = false
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = CredentialFiles(directory: root)
        var prompts = 0
        let cache = SessionCache(files: files, read: { forge, startup in
            if startup { prompts += 1 }
            reads[forge, default: 0] += 1
            return ["host": forge.host, "revision": 1]
        }, write: { _,_ in
            writes += 1
            if denyWrite { throw LoginError.keychain }
        })
        let model = Inbox(sessions: cache)
        func sync(_ forge: Forge, revision: Int = 1) throws {
            let value = try cache.loader(for: forge, startup: reads[forge] == nil)()
            precondition(value["revision"] as? Int == revision)
            try cache.accept(value, for: forge, persist: false)
        }
        for _ in 0..<60 { try sync(a); try sync(b) }
        precondition(reads == [a:1, b:1] && writes == 0)
        model.receive(["session": ["host": a.host, "revision": 2]], from: a)
        try sync(a, revision: 2)
        precondition(writes == 1 && reads[a] == 1)
        model.receive(["failure":"keychain"], from: a)
        precondition(a.keychainPaused && !b.keychainPaused)
        try sync(b)
        precondition(reads[b] == 1)
        b.linked = false
        let restarted = Inbox(sessions: cache)
        for _ in 0..<60 { restarted.syncAccounts(manual: false) }
        precondition(restarted.workers.isEmpty && restarted.problems[a] != nil)
        try sync(a)
        precondition(!a.keychainPaused && reads[a] == 2)
        denyWrite = true
        model.receive(["session": ["host": a.host, "revision": 3]], from: a)
        precondition(a.keychainPaused && writes == 2)
        model.syncAccounts(manual: false)
        precondition(model.workers.isEmpty)
        try sync(a)
        precondition(reads[a] == 3)
        cache.clear(a)
        try sync(a)
        precondition(reads[a] == 4)
        model.shutdown()
        try sync(b)
        precondition(reads[b] == 2)
        precondition(prompts == 2 && !a.usesFile)
        model.receive(["failure":"denied"], from: a)
        precondition(!a.linked && a.usesFile && !b.usesFile)
        for revision in [4, 5] {
            model.receive(["session":["host":a.host, "revision":revision]], from:a)
            cache.clearAll()
            try sync(a, revision: revision)
        }
        precondition(a.linked && writes == 2 && reads[a] == 4 && prompts == 2)
        let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        precondition(paths.count == 1)
        for (path, mode) in [(root, 0o700), (paths[0], 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
            precondition(attrs[.posixPermissions] as? Int == mode)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths[0].path)
        do { _ = try files.load(a.host); preconditionFailure() } catch LoginError.file {}
        try cache.remove(a)
        precondition(!a.usesFile && !a.linked && !FileManager.default.fileExists(atPath: paths[0].path))
        print("Keychain cache, rotation, isolation, pause, resume and cleanup passed")
    }

    func runDrawerTest() {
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
        try! testSessionCache()
        let model = Inbox()
        let pr = RosterPR(id: "pr", repo: "o/r", title: "Example", author: "bob", url: "https://git.example.org/o/r/pulls/1",
                          number: 1, updated: 1, personal: true, reviewed: true, groups: ["Alpha"])
        func event(_ id: String) -> Event {
            Event(id: id, kind: "评论提及", title: pr.title, repo: pr.repo, actor: pr.author, author: pr.author,
                  target: "alice", url: pr.url + "#comment", state: "open", number: 1, time: Int(Date().timeIntervalSince1970) - (id == "first" ? 120 : 420),
                  excerpt: nil, answered: false)
        }
        let account = UUID().uuidString
        func load(_ events: [Event]) {
            model.apply(Snapshot(account: account, login: "alice", error: "", updated: 0, items: events, roster: [pr]))
        }
        let first = event("first"), second = event("second")
        load([])
        precondition(model.pending == 0 && model.roster.count == 1)
        load([first, second])
        precondition(model.roster.isEmpty && model.pending == 2)
        model.toggle(first)
        precondition(model.roster.isEmpty && model.pending == 1)
        model.toggle(second)
        precondition(model.roster.count == 1 && model.pending == 0)
        model.toggle(first)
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
        model.toggle(model.visibleItems[0])
        precondition(model.pending == 1 && model.visibleRoster.count == 1 && model.countPending(.github) == 0)
        model.platform = .gitea
        precondition(model.visibleItems.count == 2 && model.visibleRoster.isEmpty)
        model.platform = nil
        precondition(model.visibleItems.count == 3 && model.visibleRoster.count == 1)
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
        if ProcessInfo.processInfo.environment["LOGIN_PREVIEW"] == nil {
            inbox.apply(Snapshot(account: account, login: "example", error: "", updated: 0, items: [first,second], roster: [pr]))
            precondition(!inbox.multiplePlatforms)
            inbox.apply(gitSnapshot)
        }
        precondition(!expanded && grip.isVisible)
        stroke(0.35, 0.65)
        precondition(!expanded && !window.isVisible)
        stroke(0.02, 0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard self.expanded, self.window.isVisible,
                  let screen = self.window.screen,
                  abs(self.window.frame.minX - screen.visibleFrame.minX - 8) < 1,
                  self.surface.frame.minX == 0 else { print("Open failed"); exit(1) }
            print("Left drawer visible", self.window.frame)
            let origin = self.window.frame.minX
            let handle = self.resizeHandle
            func event(_ type: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 120), modifierFlags: [],
                                   timestamp: 0, windowNumber: self.window.windowNumber, context: nil,
                                   eventNumber: 1, clickCount: clicks, pressure: 1)!
            }
            precondition(self.surface.hitTest(NSPoint(x: self.window.frame.width - 6, y: 120)) === handle)
            handle.mouseDown(with: event(.leftMouseDown, self.window.frame.width - 6))
            handle.mouseDragged(with: event(.leftMouseDragged, 100))
            precondition(self.window.frame.width == 360 && self.window.frame.minX == origin)
            if let dir = ProcessInfo.processInfo.environment["PREVIEW_DIR"] {
                self.surface.layoutSubtreeIfNeeded()
                let bounds = self.surface.bounds
                let bitmap = self.surface.bitmapImageRepForCachingDisplay(in: bounds)!
                self.surface.cacheDisplay(in: bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: dir).appendingPathComponent(lang + ".png"))
            }
            handle.mouseDragged(with: event(.leftMouseDragged, 634))
            handle.mouseUp(with: event(.leftMouseUp, 634))
            precondition(self.window.frame.width == 640 && self.surface.frame.width == 640)
            precondition(self.preferredWidth == 640 && self.window.frame.minX == origin)
            self.show()
            precondition(self.window.frame.width == 640 && handle.frame.maxX == 640)
            handle.mouseDown(with: event(.leftMouseDown, 634, clicks: 2))
            precondition(self.window.frame.width == 490 && self.preferredWidth == 490)
            print("Width drag, persistence, left alignment and double-click reset passed")
            stroke(0.5, 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard !self.expanded, !self.window.isVisible, self.grip.isVisible else { print("Close failed"); exit(2) }
                print("Drawer closed and grip restored")
                exit(0)
            }
        }
    }
}

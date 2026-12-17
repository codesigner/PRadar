import AppKit
@preconcurrency import WebKit

// The temporary settings window discovers only the public registration.
// OAuth consent and the PKCE callback remain in the default browser.
final class GiteaSetup: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private let host: String
    private let window: NSWindow
    private let page: WKWebView
    private let status = NSTextField(wrappingLabelWithString: "")
    private var completion: ((String?) -> Void)?
    private var visited = Set<String>()
    static let path = "/user/settings/applications"

    init(host: String, completion: @escaping (String?) -> Void) {
        self.host = host
        self.completion = completion
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        page = WKWebView(frame: .zero, configuration: config)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 870, height: 690),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "PRadar · " + host
        window.minSize = NSSize(width: 530, height: 420)
        page.navigationDelegate = self
        status.stringValue = tr("Sign in to Gitea to find PRadar. Authorization will open in your default browser.")
        status.font = .systemFont(ofSize: 13, weight: .medium)
        let back = NSButton(title: tr("Applications"), target: self, action: #selector(applications))
        let top = NSStackView(views: [status, back])
        top.spacing = 14
        back.setContentHuggingPriority(.required, for: .horizontal)
        let view = window.contentView!
        for child in [top, page] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            page.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        applications()
    }

    @objc private func applications() {
        visited.removeAll()
        load(Self.path)
    }

    private func load(_ path: String) {
        guard let url = URL(string: "https://" + host + path) else { return }
        page.load(URLRequest(url: url))
    }

    func close() {
        completion = nil
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        page.stopLoading()
        page.navigationDelegate = nil
        let callback = completion
        completion = nil
        callback?(nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, url.scheme == "https", url.user == nil, url.password == nil
        else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        window.title = "PRadar · " + (webView.url?.host ?? host)
        status.stringValue = tr("Sign in to Gitea to find PRadar. Authorization will open in your default browser.")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled {
            status.stringValue = tr("Could not open Gitea settings. Click Applications to retry.")
        }
    }

    static func settingsURL(_ url: URL, host: String) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let domain = url.host,
              Forge.server(domain + (url.port.map { ":\($0)" } ?? "")) == host else { return false }
        return url.path == path || url.path == path + "/oauth2" || url.path.range(of: "^/user/settings/applications/oauth2/[0-9]+$", options: .regularExpression) != nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, Self.settingsURL(url, host: host) else { return }
        let script = Self.script(host: host)
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.page.url == url, self.completion != nil else { return }
            let value = (try? result.get()) as? String ?? ""
            if UUID(uuidString: value) != nil {
                let callback = self.completion
                self.close()
                callback?(value)
            } else if value.hasPrefix("edit:"), let id = UInt64(value.dropFirst(5)),
                      self.visited.insert(value).inserted {
                self.load(Self.path + "/oauth2/" + String(id))
            } else if value == "review" {
                self.status.stringValue = tr("Review the PRadar settings below and confirm creation on Gitea. PRadar will continue automatically.")
            } else {
                self.status.stringValue = tr("Open the PRadar public application with callback http://127.0.0.1/ or ask your administrator to enable sign-in.")
            }
        }
    }

    // Only run on this server's application settings pages. Never submit a form.
    static func script(host: String) -> String {
        guard Forge.server(host) == host else { return "null" }
        return #"""
        (() => {
          if (location.origin !== 'https://\#(host)') return '';
          const path = location.pathname.replace(/\/$/, '');
          const base = '/user/settings/applications';
          const name = document.querySelector('input[name="application_name"]');
          const redirects = document.querySelector('textarea[name="redirect_uris"]');
          const confidential = document.querySelector('input[type=checkbox][name="confidential_client"]');
          if (path === base + '/oauth2' || /^\/user\/settings\/applications\/oauth2\/\d+$/.test(path)) {
            if (name?.value.trim().toLowerCase() !== 'pradar' || !confidential || confidential.checked ||
                redirects?.value.trim() !== 'http://127.0.0.1/') return '';
            return document.querySelector('input#client-id[readonly]')?.value.trim() || '';
          }
          if (path !== base) return '';
          for (const link of document.querySelectorAll('a[href]')) {
            if (link.origin !== location.origin) continue;
            const match = link.pathname.match(/^\/user\/settings\/applications\/oauth2\/(\d+)$/);
            if (!match) continue;
            const title = link.closest('.item, .flex-item')?.querySelector('.item-title, .flex-item-title');
            if (title?.textContent.trim().toLowerCase() === 'pradar') return 'edit:' + match[1];
          }
          const form = name?.form;
          if (!form || redirects?.form !== form || confidential?.form !== form ||
              form.action !== location.origin + base + '/oauth2' || form.method !== 'post' ||
              name.value || redirects.value) return '';
          const details = form.closest('details');
          if (details) details.open = true;
          name.value = 'PRadar';
          redirects.value = 'http://127.0.0.1/';
          if (confidential.checked) confidential.click();
          if (confidential.checked) return '';
          form.scrollIntoView({block: 'center'});
          return 'review';
        })()
        """#
    }
}

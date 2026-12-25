using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static PRadar.Ui;

namespace PRadar;

internal sealed class AccountDialog : UserControl
{
    private readonly Accounts accounts;
    private readonly StackPanel connected = new(), forms = new(), prompt = new(), suggestions = new();
    private readonly CancellationTokenSource lifetime = new();
    private readonly TextBlock error = Note("", true);
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly ProgressBar progress = new() { Height = 5, Margin = new Thickness(0, 6, 0, 8) };
    private readonly TextBlock phase = Note("");
    private readonly TextBlock percentage = new() { HorizontalAlignment = HorizontalAlignment.Right,
        FontWeight = FontWeights.SemiBold, FontSize = 13 };
    private CancellationTokenSource? operation;
    private readonly Dictionary<string, CancellationTokenSource> scans = new();
    private readonly Dictionary<string, ComboBox> methodsByTool = new();
    private bool closed, discovered;
    public bool Working => !closed && operation != null;
    public event Action? Closed;

    public void Close() => Abort();

    internal void Abort()
    {
        if (closed) return;
        closed = true;
        accounts.Changed -= Reload;
        lifetime.Cancel();
        lifetime.Dispose();
        Closed?.Invoke();
    }

    private static TextBlock Note(string text, bool warning = false)
    {
        var label = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap,
            FontSize = 12, Opacity = warning ? 1 : .8, Margin = new Thickness(0, 3, 0, 4) };
        if (warning) label.Foreground = new SolidColorBrush(Color.FromRgb(220, 108, 32));
        return label;
    }

    private static TextBlock Heading(string text, double fontSize = 14) => new()
    {
        Text = text, FontWeight = FontWeights.SemiBold, FontSize = fontSize,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 6)
    };

    private static DockPanel Brand(string service)
    {
        var icon = Inbox.Logo(service);
        icon.Width = icon.Height = 19;
        icon.Margin = new Thickness(0, 0, 8, 0);
        var row = new DockPanel();
        row.Children.Add(icon);
        row.Children.Add(Heading(service));
        return row;
    }

    private static Button ActionButton(string text, Action action, bool primary = false)
    {
        var button = new Button { Content = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center, FontSize = 12 },
            Padding = new Thickness(5, 4, 5, 4), Margin = new Thickness(0, 3, 0, 3), MinWidth = 0,
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Center };
        System.Windows.Automation.AutomationProperties.SetName(button, text);
        if (primary)
        {
            button.Background = new SolidColorBrush(Color.FromRgb(0, 102, 211));
            button.Foreground = Brushes.White;
            button.BorderThickness = new Thickness(0);
        }
        button.Click += (_, _) => action();
        return button;
    }

    private static Border PanelCard(UIElement child) => new()
    {
        BorderBrush = Line, BorderThickness = new Thickness(1),
        Background = Dark ? ColorBrush(48, 50, 55) : Brushes.White,
        CornerRadius = new CornerRadius(10), Padding = new Thickness(9, 5, 9, 8),
        Margin = new Thickness(0, 4, 0, 7), Child = child
    };

    private static void Field(StackPanel panel, string title, Control field)
    {
        panel.Children.Add(Note(T(title)));
        field.MinWidth = 0;
        field.Padding = new Thickness(7, 5, 7, 5);
        field.Margin = new Thickness(0, 1, 0, 6);
        System.Windows.Automation.AutomationProperties.SetName(field, T(title));
        panel.Children.Add(field);
    }

    internal AccountDialog(Accounts owner, bool locked)
    {
        accounts = owner;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
        var body = new StackPanel { Margin = new Thickness(2, 4, 2, 8) };
        Foreground=Ink;
        scroll.Background=Surface;
        Content = new Border { Background=Surface, Child=scroll };
        scroll.Content = body;
        body.Children.Add(Heading(T("Connect your accounts"), 17));
        if (locked)
        {
            body.Children.Add(Note(T("Cannot access the local token file. Check its permissions."), true));
            return;
        }
        var protection = Note(Accounts.Local("Windows encrypts tokens locally.",
            "令牌由 Windows 在本机加密。", "權杖由 Windows 在本機加密。"));
        protection.ToolTip = "Windows Data Protection API (DPAPI)";
        body.Children.Add(protection);
        body.Children.Add(prompt);
        body.Children.Add(connected);
        body.Children.Add(error);
        error.Visibility = Visibility.Collapsed;
        body.Children.Add(forms);
        forms.Children.Add(suggestions);
        forms.Children.Add(GiteaForm());
        forms.Children.Add(GithubForm());
        Reload();
        owner.Changed += Reload;
        Loaded += async (_, _) =>
        {
            if (closed || discovered) return;
            discovered = true;
            if (!Ui.Test && owner.OfferCli()) await DiscoverBoth();
        };
    }

    internal Task DiscoverBoth() => Task.WhenAll(
        Discover("gh", suggestions, true), Discover("gt", suggestions, true));

    private void ShowError(string message)
    {
        error.Text = message;
        error.Visibility = message.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (message.Length > 0) error.BringIntoView();
    }

    // At narrow widths the native picker preserves full method names.
    private void Methods(StackPanel panel, UIElement? server, params (string label, UIElement page)[] methods)
    {
        var picker = new ComboBox { MinWidth = 0, FontSize = 12, Margin = new Thickness(0, 2, 0, 4),
            ItemsSource = methods.Select(m => m.label).ToArray() };
        System.Windows.Automation.AutomationProperties.SetName(picker, T("Sign-in method"));
        string tool = methods[^1].label;
        methodsByTool[tool] = picker;
        var row = new Grid { Margin = new Thickness(0, 0, 0, 3) };
        panel.Children.Add(row);
        panel.Children.Add(picker);
        if (server != null) panel.Children.Add(server);
        for (int i = 0; i < methods.Length; i++)
        {
            int index = i;
            var tab = ActionButton(methods[i].label, () => picker.SelectedIndex = index);
            tab.Padding = new Thickness(1, 2, 1, 2);
            tab.Margin = new Thickness(1, 1, 1, 1);
            tab.MinHeight = 25;
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(
                i == methods.Length - 1 ? .55 : 1, GridUnitType.Star) });
            Grid.SetColumn(tab, index);
            row.Children.Add(tab);
            panel.Children.Add(methods[i].page);
        }
        picker.SelectionChanged += (_, _) =>
        {
            ShowError("");
            if (server != null) server.Visibility = picker.SelectedIndex == methods.Length - 1
                ? Visibility.Collapsed : Visibility.Visible;
            for (int i = 0; i < methods.Length; i++)
            {
                bool selected = i == picker.SelectedIndex;
                methods[i].page.Visibility = selected ? Visibility.Visible : Visibility.Collapsed;
                var tab = (Button)row.Children[i];
                tab.Background = selected ? ColorBrush(0, 111, 218) : Surface;
                tab.Foreground = selected ? Brushes.White : Ink;
                tab.BorderThickness = new Thickness(0);
            }
        };
        picker.SelectedIndex = 0;
        panel.SizeChanged += (_, _) =>
        {
            bool narrow = panel.ActualWidth < (methods.Length == 3 ? (Zh ? 117 : 167) : 108);
            picker.Visibility = narrow ? Visibility.Visible : Visibility.Collapsed;
            row.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        };
    }

    private void Reload()
    {
        connected.Children.Clear();
        foreach (var src in accounts.Sources)
        {
            var panel = new StackPanel();
            var remove = ActionButton(T("Sign out"), () =>
            {
                try { accounts.Disconnect(src.Id); }
                catch (Exception ex) { ShowError(Accounts.Message(ex)); }
            });
            var identity = new DockPanel();
            identity.Children.Add(Inbox.Logo(src.Host == "github.com" ? "GitHub" : "Gitea"));
            identity.Children.Add(Heading("@" + src.Login));
            panel.Children.Add(identity);
            panel.Children.Add(Note(src.Host));
            if (accounts.IsCli(src.Id))
                panel.Children.Add(Note(T("Connected via %@. Signing out here keeps Terminal signed in.")
                    .Replace("%@", src.Host == "github.com" ? "gh" : "gt")));
            if (src.Error.Length > 0) panel.Children.Add(Note(src.Error, true));
            panel.Children.Add(remove);
            connected.Children.Add(PanelCard(panel));
        }
        if (accounts.Sources.Count > 0) connected.Children.Add(Heading(T("Add account")));
    }

    private Border GithubForm()
    {
        var panel = new StackPanel();
        panel.Children.Add(Brand("GitHub"));
        var browser = new StackPanel();
        var privateLabel = T("Include private repositories (repo scope)");
        var priv = new CheckBox
        {
            Width = 23, MinWidth = 0, VerticalAlignment = VerticalAlignment.Center
        };
        System.Windows.Automation.AutomationProperties.SetName(priv, privateLabel);
        var choice = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
        var caption = Note(privateLabel);
        caption.MouseLeftButtonUp += (_, _) => priv.IsChecked = priv.IsChecked != true;
        choice.Children.Add(priv);
        choice.Children.Add(caption);
        browser.Children.Add(choice);
        var warning = Note(T("GitHub grants write access with repo. This app only reads PR data."), true);
        warning.Visibility = Visibility.Collapsed;
        priv.Checked += (_, _) => warning.Visibility = Visibility.Visible;
        priv.Unchecked += (_, _) => warning.Visibility = Visibility.Collapsed;
        browser.Children.Add(warning);
        var cli = new StackPanel();
        browser.Children.Add(ActionButton(T("Sign in with GitHub"), () => BeginLogin("github.com",
            new { login = true, host = "github.com", client_id = "Ov23lixF3CmVwbzNIl6f", @private = priv.IsChecked == true }), true));
        var cliStatus = new StackPanel();
        cli.Children.Add(ActionButton(T("Sign in with %@").Replace("%@", "gh"), () => _ = Discover("gh", cliStatus), true));
        cli.Children.Add(cliStatus);
        Methods(panel, null, (T("Browser"), browser), ("gh", cli));
        return PanelCard(panel);
    }

    private Border GiteaForm()
    {
        var panel = new StackPanel();
        panel.Children.Add(Brand("Gitea"));
        var server = new TextBox
        {
            Text = accounts.LastServer,
            ToolTip = "git.example.org"
        };
        var form = new StackPanel();
        var address = new StackPanel();
        Field(address, "Gitea server (HTTPS)", server);
        form.Children.Add(address);
        if (server.Text.Length > 0)
        {
            string saved = server.Text;
            var summary = new StackPanel();
            summary.Children.Add(Note(saved));
            summary.Children.Add(ActionButton(T("Change server"), () =>
            {
                summary.Visibility = Visibility.Collapsed;
                address.Visibility = Visibility.Visible;
                server.Clear();
                server.Focus();
            }));
            address.Children.Add(ActionButton(T("Cancel"), () =>
            {
                server.Text = saved;
                address.Visibility = Visibility.Collapsed;
                summary.Visibility = Visibility.Visible;
                ShowError("");
            }));
            address.Visibility = Visibility.Collapsed;
            form.Children.Add(summary);
        }
        var browser = new StackPanel();
        var cli = new StackPanel();
        var username = new TextBox();
        var password = new PasswordBox();
        var otp = new PasswordBox { MaxLength = 16 };
        var token = new PasswordBox();
        var clientId = new TextBox { MaxLength = 128 };
        server.TextChanged += (_, _) => { password.Clear(); otp.Clear(); token.Clear(); clientId.Clear(); };
        void WithHost(Action<string> action)
        {
            ShowError("");
            if (Server(server.Text) is string host) action(host);
            else
            {
                ShowError(T("Enter the Gitea server hostname without a page path."));
                server.Focus();
                server.SelectAll();
                error.BringIntoView();
            }
        }
        void SubmitBrowser() => WithHost(host => BeginLogin(host, new { login = true, host, client_id = accounts.Client(host) }));
        browser.Children.Add(ActionButton(T("Sign in with Gitea"), SubmitBrowser, true));
        server.KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Enter && browser.IsVisible) { e.Handled = true; SubmitBrowser(); }
        };
        var cliStatus = new StackPanel();
        cli.Children.Add(ActionButton(T("Sign in with %@").Replace("%@", "gt"), () => _ = Discover("gt", cliStatus), true));
        cli.Children.Add(cliStatus);
        var credentials = new StackPanel();
        Field(credentials, "Gitea username or email", username);
        Field(credentials, "Password", password);
        Field(credentials, "Two-factor code (if enabled)", otp);
        credentials.Children.Add(Note(T("Creates a read-only PRadar token on Gitea. Your password and code are not saved.")));
        void SubmitPassword() => WithHost(host =>
        {
            string login = username.Text.Trim(), code = NormalizeCode(otp.Password);
            if (CredentialIssue(login, password.Password.Length, code) is { } issue)
            {
                ShowError(issue);
                return;
            }
            var value = new { username = login, password = password.Password, otp = code };
            password.Clear();
            otp.Clear();
            BeginLogin(host, new { login = true, host, credentials = value });
        });
        credentials.Children.Add(ActionButton(T("Sign in with password"), SubmitPassword, true));
        foreach (var input in new[] { password, otp }) input.KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Enter) { e.Handled = true; SubmitPassword(); }
        };
        credentials.IsVisibleChanged += (_, _) => { if (!credentials.IsVisible) { password.Clear(); otp.Clear(); } };
        var advanced = new StackPanel();
        advanced.Children.Add(ActionButton(T("Find PRadar in Gitea"), () => WithHost(host => BeginLogin(host, null))));
        Field(advanced, "OAuth Client ID", clientId);
        advanced.Children.Add(ActionButton(T("Sign in with Gitea"), () => WithHost(host =>
        {
            var id = clientId.Text.Trim();
            if (Regex.IsMatch(id, @"^[a-zA-Z0-9._~-]{1,128}$"))
                BeginLogin(host, new { login = true, host, client_id = id });
            else clientId.Focus();
        })));
        advanced.Children.Add(Note(T("Use a token with read access to users, organizations, repositories and issues.")));
        advanced.Children.Add(ActionButton(T("Open Gitea token settings"), () => WithHost(host =>
            Open("https://" + host + "/user/settings/applications"))));
        Field(advanced, "Personal access token", token);
        void SubmitToken() => WithHost(host =>
        {
            string value = token.Password.Trim();
            token.Clear();
            if (value.Length > 0) BeginLogin(host, new { login = true, host, personal_token = value });
            else token.Focus();
        });
        advanced.Children.Add(ActionButton(T("Sign in with token"), SubmitToken, true));
        token.KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Enter) { e.Handled = true; SubmitToken(); }
        };
        advanced.Visibility = Visibility.Collapsed;
        browser.Children.Add(ActionButton(T("Advanced"), () => advanced.Visibility =
            advanced.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible));
        advanced.IsVisibleChanged += (_, _) => { if (!advanced.IsVisible) token.Clear(); };
        browser.Children.Add(advanced);
        Methods(panel, form, (T("Browser"), browser), (T("Password"), credentials), ("gt", cli));
        return PanelCard(panel);
    }

    internal static string NormalizeCode(string input) => string.Concat(input.Where(c => !char.IsWhiteSpace(c)));

    internal static string? CredentialIssue(string username, int passwordLength, string code)
    {
        if (username.Length == 0) return T("Enter your Gitea username or email.");
        if (username is "." or ".." || !Regex.IsMatch(username, @"\A(?:[a-zA-Z0-9_.-]+|[^@:/\\?#\s]+@[^@:/\\?#\s]+)\z"))
            return T("Check your Gitea username or email address.");
        if (passwordLength == 0) return T("Enter your password.");
        if (code.Length > 0 && !Regex.IsMatch(code, @"\A[0-9]{6}\z"))
            return T("Use a six-digit code or leave this empty if two-factor authentication is off.");
        return null;
    }

    internal static string? Server(string input)
    {
        var text = input.Trim().ToLowerInvariant();
        if (text.StartsWith("https://")) text = text[8..];
        if (text.EndsWith('/')) text = text[..^1];
        var parts = text.Split(':');
        if (parts.Length > 2 || parts[0] is "github.com" or "api.github.com" || parts[0].Length > 253 ||
            parts[0].Split('.').Any(s => !Regex.IsMatch(s, @"\A[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\z"))) return null;
        if (parts.Length == 1) return text;
        if (!ushort.TryParse(parts[1], out var port) || port == 0 || parts[1] != port.ToString()) return null;
        return port == 443 ? parts[0] : text;
    }

    private async Task Discover(string tool, StackPanel parent, bool automatic = false)
    {
        if (closed || Working) return;
        if (scans.Remove(tool, out var prior)) prior.Cancel();
        using var scan = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        scans[tool] = scan;
        foreach (var stale in suggestions.Children.OfType<StackPanel>().Where(p => Equals(p.Tag, tool)).ToArray())
            suggestions.Children.Remove(stale);
        var box = new StackPanel { Tag = tool };
        if (!automatic) parent.Children.Clear();
        parent.Children.Add(box);
        if (!automatic)
        {
            box.Children.Add(Note(Accounts.Local("Looking for signed-in accounts…", "正在查找已登录的账号…", "正在尋找已登入的帳號…")));
            box.Children.Add(ActionButton(T("Cancel"), () => { scan.Cancel(); parent.Children.Remove(box); }));
        }
        try
        {
            var result = await Accounts.Run(new { discover = tool }, null, scan.Token);
            if (scan.IsCancellationRequested) return;
            var matches = result.GetProperty("accounts").EnumerateArray()
                .Select(row => (host: Accounts.Str(row, "host"), name: Accounts.Str(row, "username")))
                .Where(row => !string.IsNullOrWhiteSpace(row.name) && (tool == "gh" ? row.host == "github.com" :
                    Server(row.host) == row.host)).Distinct().ToArray();
            if (matches.Length > 0)
            {
                box.Children.Clear();
                box.Children.Add(Note(T("Use an account signed in with %@?").Replace("%@", tool)));
                foreach (var (host, name) in matches)
                {
                    box.Children.Add(ActionButton("@" + name + " · " + host, () =>
                    {
                        parent.Children.Remove(box);
                        BeginLogin(host, new { login = true, host, cli_user = name });
                    }, true));
                }
                box.Children.Add(ActionButton(T("Not Now"), () =>
                {
                    parent.Children.Remove(box);
                    methodsByTool[tool].SelectedIndex = 0;
                }));
                return;
            }
        }
        catch (Exception ex)
        {
            box.Children.Clear();
            if (!automatic && !scan.IsCancellationRequested) box.Children.Add(Note(Accounts.Message(ex), true));
            return;
        }
        finally
        {
            if (scans.GetValueOrDefault(tool) == scan) scans.Remove(tool);
        }
        box.Children.Clear();
        if (!automatic) box.Children.Add(Note(T("No account found. Run %@ in Terminal, then try again.")
            .Replace("%@", tool + " auth login")));
    }

    private async void BeginLogin(string host, object? config)
    {
        if (operation != null || closed) return;
        foreach (var scan in scans.Values.ToArray()) scan.Cancel();
        using var attempt = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        operation = attempt;
        accounts.WorkingChanged(this);
        forms.Visibility = Visibility.Collapsed;
        connected.Visibility = Visibility.Collapsed;
        ShowError("");
        ShowWaiting();
        try
        {
            if (config != null)
            {
                try
                {
                    await accounts.Login(config, host, this, attempt.Token);
                    return;
                }
                catch (AccountFailure e) when (e.Message == "discovery") { }
            }
            if (host == "github.com" || attempt.IsCancellationRequested) return;
            var setup = new AccountSetup(host) { Owner = Window.GetWindow(this) };
            using var close = attempt.Token.Register(() => Dispatcher.InvokeAsync(() =>
            {
                if (setup.IsVisible) setup.Close();
            }));
            if (setup.ShowDialog() == true)
            {
                await accounts.Login(new { login = true, host, client_id = setup.ClientId }, host, this, attempt.Token);
            }
        }
        catch (Exception ex)
        {
            if (!attempt.IsCancellationRequested) ShowError(Accounts.Message(ex));
        }
        finally
        {
            operation = null;
            accounts.WorkingChanged(this);
            prompt.Children.Clear();
            connected.Visibility = Visibility.Visible;
            forms.Visibility = Visibility.Visible;
            scroll.ScrollToTop();
        }
    }

    private void ShowWaiting()
    {
        prompt.Children.Clear();
        prompt.Children.Add(Note(T("Waiting for authorization…")));
        prompt.Children.Add(ActionButton(T("Cancel"), () => operation?.Cancel()));
        scroll.ScrollToEnd();
    }

    internal void Connected()
    {
        forms.Visibility = Visibility.Collapsed;
        connected.Visibility = Visibility.Collapsed;
        prompt.Children.Clear();
        prompt.Children.Add(phase);
        prompt.Children.Add(percentage);
        prompt.Children.Add(progress);
        prompt.Children.Add(Note(Accounts.Local("The first sync may take a few minutes.",
            "首次同步可能需要几分钟。", "首次同步可能需要幾分鐘。")));
        prompt.Children.Add(ActionButton(T("Cancel"), () => operation?.Cancel()));
        Progress(T("Syncing…"), 0, 0);
        scroll.ScrollToTop();
    }

    internal void Progress(string text, int done, int total)
    {
        if (closed) return;
        phase.Text = text;
        progress.IsIndeterminate = total <= 0;
        progress.Maximum = Math.Max(1, total);
        progress.Value = Math.Clamp(done, 0, Math.Max(0, total));
        percentage.Visibility = total > 0 && !text.Contains('%') ? Visibility.Visible : Visibility.Collapsed;
        percentage.Text = total > 0 ? $"{Math.Floor(progress.Value * 100 / total)}%" : "";
    }

    private void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch { ShowError(T("Sync failed. Check your network connection.")); }
    }

    internal void Authorize(string host, string url, string code)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var target) || target.Scheme != "https" ||
            target.Authority != host || target.UserInfo.Length != 0 ||
            target.AbsolutePath != (host == "github.com" ? "/login/device" : "/login/oauth/authorize"))
            throw new AccountFailure("auth");
        if (code.Length > 0)
        {
            prompt.Children.Insert(0, Note(T("Enter this code on GitHub")));
            prompt.Children.Insert(1, new Viewbox { Child = Heading(code, 22), Height = 36,
                StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left });
            prompt.Children.Insert(2, ActionButton(T("Copy code"), () =>
            {
                try { Clipboard.SetText(code); } catch (System.Runtime.InteropServices.COMException) { }
            }, true));
        }
        prompt.Children.Add(ActionButton(T("Browser"), () => Open(url)));
        Open(url);
    }

    internal async Task<string> NextCode(CancellationToken cancel)
    {
        prompt.Children.Clear();
        prompt.Children.Add(Note(T("Email verified. Wait for your authenticator to show a new code, then enter it within two minutes.")));
        var field = new PasswordBox { MaxLength = 16 };
        field.IsVisibleChanged += (_, _) => { if (!field.IsVisible) field.Clear(); };
        Field(prompt, "New six-digit code", field);
        var result = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        void Submit()
        {
            var code = NormalizeCode(field.Password);
            if (!Regex.IsMatch(code, "^[0-9]{6}$")) return;
            result.TrySetResult(code);
            field.Clear();
            ShowWaiting();
        }
        field.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) Submit(); };
        prompt.Children.Add(ActionButton(T("Continue"), Submit, true));
        prompt.Children.Add(ActionButton(T("Cancel"), () => operation?.Cancel()));
        field.Focus();
        try { return await result.Task.WaitAsync(TimeSpan.FromMinutes(2), cancel); }
        catch (TimeoutException) { throw new AccountFailure("otp"); }
    }
}

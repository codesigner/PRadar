using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace PRadar;

// Inbox rendering is not needed in this isolated account test.
internal static class Inbox
{
    internal static FrameworkElement Logo(string service) => new TextBlock { Text = service };
}

internal static class AccountTests
{
    [STAThread]
    public static int Main()
    {
        Ui.Init(["--smoke-test", "--en"]);
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.Startup += async (_, _) =>
        {
            try
            {
                await Test();
                Console.WriteLine("Account tests passed");
                app.Shutdown(0);
            }
            catch (Exception error)
            {
                Console.Error.WriteLine(error);
                app.Shutdown(1);
            }
        };
        return app.Run();
    }

    private static void Expect(bool value, string check)
    {
        if (!value) throw new InvalidDataException(check);
    }

    private static IEnumerable<DependencyObject> Descendants(DependencyObject node)
    {
        foreach (var child in LogicalTreeHelper.GetChildren(node).OfType<DependencyObject>())
        {
            yield return child;
            foreach (var next in Descendants(child)) yield return next;
        }
    }

    private static void Click(DependencyObject node, string label)
    {
        Window.GetWindow(node)?.UpdateLayout();
        var button = Descendants(node).OfType<Button>().Single(button => button.IsVisible &&
            System.Windows.Automation.AutomationProperties.GetName(button) == label);
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }

    private static async Task WaitFor(Func<bool> complete)
    {
        for (int i = 0; i < 400; i++)
        {
            if (complete()) return;
            await Task.Delay(25);
        }
        throw new TimeoutException("Account operation did not complete.");
    }

    private static async Task Test()
    {
        Expect(File.Exists(Path.Combine(AppContext.BaseDirectory, "python", "python.exe")),
            "Prepare build/python before running this test.");
        Expect(AccountDialog.Server("https://Git.Example.org:443/") == "git.example.org", "canonical host");
        Expect(AccountDialog.Server("bad.org@git.example.org") == null, "invalid origin");
        Expect(AccountDialog.CredentialIssue("alice@example.org", 5, AccountDialog.NormalizeCode(" 123 456 ")) == null,
            "email and grouped one-time code");
        Expect(AccountDialog.CredentialIssue("../alice", 5, "") != null &&
            AccountDialog.CredentialIssue("alice", 5, "12345") != null, "invalid login fields");
        using var app = new Accounts();
        Expect(app.OfferCli() && !app.OfferCli(), "only offer CLI discovery once");
        var view = new AccountDialog(app, false);
        var hostWindow = new Window { ShowInTaskbar = false, ShowActivated = false, Opacity = 0,
            WindowStyle = WindowStyle.None, Width = 160, Height = 515, Content = view };
        hostWindow.Show();
        hostWindow.UpdateLayout();
        Expect(view.ActualWidth > 0 && view.ActualWidth <= 160, "narrow account view");
        hostWindow.Width = 245;
        hostWindow.UpdateLayout();
        Expect(view.ActualWidth > 160 && view.ActualWidth <= 246, "default account view");
        const string server = "git.example.org:444";
        try
        {
            await app.Login(new { host = server, login = true, fail = true }, server, view, default);
            throw new InvalidDataException("failed login was accepted");
        }
        catch (AccountFailure error) when (error.Message == "auth") { }
        Expect(!app.Busy && app.Sources.Count == 0, "failed login state");

        foreach (string host in new[] { server, "github.com" })
            await app.Login(new { host, login = true, client_id = "public-client-id" }, host, view, default);
        Expect(app.Sources.Count == 2 && !app.Busy, "two accounts");
        var path = Path.Combine(Ui.Data, "accounts.dpapi");
        Expect(!File.ReadAllText(path).Contains("placeholder-test"), "vault should not contain plaintext");

        using var restored = new Accounts();
        Expect(restored.Sources.Count == 2 && restored.Sources.All(s =>
            s.Snapshot?.GetProperty("updated").GetInt32() == 123), "vault and offline snapshots");
        await restored.RefreshAsync();
        Expect(restored.Sources.All(s => s.Error == "" && s.Snapshot?.GetProperty("updated").GetInt32() == 456),
            "parallel refresh");

        var id = server + "-123";
        var preview = await restored.PreviewAsync(id, "owner/project", 42);
        Expect(preview?.GetProperty("summary").GetString() == "测试", "UTF-8 preview");
        var code = await Accounts.Run(new { second = true }, (_, input) => input.WriteLineAsync("123456"), default);
        Expect(code.GetProperty("ok").GetBoolean(), "second one-time code");
        using var timeout = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
        try
        {
            await Accounts.Run(new { preview = "owner/slow" }, null, timeout.Token).WaitAsync(TimeSpan.FromSeconds(5));
            throw new InvalidDataException("worker ran past deadline");
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested) { }

        var inFlight = restored.PreviewAsync(id, "owner/slow", 1);
        restored.Disconnect(id);
        Expect(await inFlight.WaitAsync(TimeSpan.FromSeconds(3)) == null, "sign out cancels in-flight previews");
        using var remaining = new Accounts();
        Expect(remaining.Sources.Single().Host == "github.com", "sign-out preserves unrelated account");
        remaining.Disconnect("github.com-123");
        using var empty = new Accounts();
        Expect(empty.Sources.Count == 0, "sign out all accounts");
        Expect(empty.LastServer == server && empty.Client(server) == "public-client-id" && !empty.OfferCli(),
            "reconnect remembers only the selected server and public client");
        view.Progress("Syncing…", 2, 4);
        int closeCount = 0;
        view.Closed += () => closeCount++;
        view.Close();
        view.Close();
        Expect(closeCount == 1 && !view.Working, "account view close");

        // Exercise the embedded UI's real button with the offline Python worker.
        var completed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        bool returnedEarly = false;
        bool receivedProgress = false;
        empty.ProgressChanged += () => {
            if(empty.Progress.Done==7 && empty.Progress.Total==20 && empty.Progress.Text.Contains("7/20"))
                receivedProgress=true;
        };
        empty.PageChanged += page =>
        {
            hostWindow.Content = page;
            if (page == null) completed.TrySetResult();
        };
        empty.Start(hostWindow);
        var embedded = (AccountDialog)hostWindow.Content;
        await embedded.DiscoverBoth();
        Expect(Descendants(embedded).OfType<Button>().Count(b =>
            System.Windows.Automation.AutomationProperties.GetName(b).StartsWith("@Bob")) == 2,
            "first-run suggestions for both CLI tools");
        Click(embedded, "Change server");
        Click(embedded, "Cancel");
        empty.Authenticated += () =>
        {
            if (empty.Sources.Count == 1 && empty.Sources[0].Snapshot == null)
                returnedEarly = !empty.Showing && empty.Refreshing && !empty.Working;
        };
        var includePrivate = Descendants(embedded).OfType<CheckBox>().Single();
        includePrivate.IsChecked = true;
        Click(embedded, "Sign in with GitHub");
        Click(embedded, "Cancel");
        await WaitFor(() => !empty.Working && !empty.Busy);
        Expect(empty.Showing && empty.Sources.Count == 0, "cancel login before authentication");
        includePrivate.IsChecked = false;
        Click(embedded, "Sign in with GitHub");
        await completed.Task.WaitAsync(TimeSpan.FromSeconds(10));
        await WaitFor(() => !empty.Busy);
        Expect(receivedProgress && returnedEarly && empty.Sources[0].Snapshot != null,
            "return to inbox on authentication and continue syncing there");

        empty.Show(hostWindow);
        embedded = (AccountDialog)hostWindow.Content;
        Click(embedded, "gh");
        Click(embedded, "Sign in with gh");
        Click(embedded, "Cancel");
        await Task.Delay(350);
        Expect(!Descendants(embedded).OfType<Button>().Any(b =>
            System.Windows.Automation.AutomationProperties.GetName(b).StartsWith("@Bob")), "cancel discovery");
        Click(embedded, "Sign in with gh");
        await WaitFor(() => Descendants(embedded).OfType<Button>().Any(b =>
            System.Windows.Automation.AutomationProperties.GetName(b).StartsWith("@Bob")));
        Click(embedded, "@Bob · github.com");
        await WaitFor(() => !empty.Busy);
        Expect(!empty.Showing && empty.Sources.Count == 2 && empty.IsCli("github.com-456"), "CLI account switch");
        empty.Show(hostWindow);
        embedded = (AccountDialog)hostWindow.Content;
        Descendants(embedded).OfType<CheckBox>().Single().IsChecked = true;
        Click(embedded, "Sign in with GitHub");
        await empty.RefreshAsync();
        Expect(empty.Working && !empty.Refreshing && empty.Sources.All(s =>
            s.Snapshot?.GetProperty("updated").GetInt32() == 456), "other accounts refresh during login");
        empty.Back();
        await WaitFor(() => !empty.Busy);
        string log=File.ReadAllText(Path.Combine(SyncLog.DirectoryPath,"sync.log"));
        Expect(log.Contains("stage=details") && log.Contains("http=401 exit=1") && log.Contains("result=cancelled"),"diagnostic metadata");
        Expect(log.Contains("op=comments code=timeout") && log.Contains("pr=142 attempt=1"),"PR retry diagnostic");
        foreach(string value in new[]{"placeholder-test","Alice",server,"owner/project","123456","access_token"})
            Expect(!log.Contains(value),"diagnostic log leaked data");
        Expect(!Accounts.Message(new AccountFailure("cli_timeout")).Contains("permissions"),"timeout is not a permission error");
        Expect(Accounts.Message(new AccountFailure("cli_identity")).Contains("changed"),"account mismatch");
        foreach (string locale in new[] { "--zh-Hans", "--zh-Hant" })
        {
            Ui.Init(["--smoke-test", locale]);
            using var local = new Accounts();
            local.PageChanged += page => hostWindow.Content = page;
            local.Start(hostWindow);
            var page = (AccountDialog)hostWindow.Content;
            await page.DiscoverBoth();
            var heading = locale == "--zh-Hans" ? "连接账号" : "連結帳號";
            Expect(Descendants(page).OfType<TextBlock>().Any(t => t.Text == heading), "localized account UI");
            Click(page, "@Bob · git.example.org:444");
            await WaitFor(() => !local.Busy);
            Expect(!local.Showing && local.IsCli("git.example.org:444-456"),
                "return to inbox after first CLI choice with another suggestion pending");
        }
        hostWindow.Close();
    }
}

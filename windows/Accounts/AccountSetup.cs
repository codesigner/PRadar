using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Web.WebView2.Wpf;
using static PRadar.Ui;

namespace PRadar;

// An isolated, private settings view. The user submits any registration.
// OAuth authorization and the PKCE callback stay in the default browser.
internal sealed class AccountSetup : Window
{
    private const string Applications = "/user/settings/applications";
    private readonly string origin;
    private readonly WebView2 page = new();
    private readonly TextBlock info = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(10) };
    private readonly HashSet<string> visited = new();
    private bool closed;
    internal string ClientId { get; private set; } = "";

    internal AccountSetup(string host)
    {
        if (AccountDialog.Server(host) != host) throw new ArgumentException(nameof(host));
        origin = "https://" + host;
        Title = "PRadar · " + host;
        Width = Math.Min(870, SystemParameters.WorkArea.Width * .9);
        Height = Math.Min(690, SystemParameters.WorkArea.Height * .9);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        var layout = new DockPanel();
        var header = new DockPanel();
        var back = new Button { Content = T("Applications"), Padding = new Thickness(10, 6, 10, 6),
            Margin = new Thickness(10), IsEnabled = false };
        DockPanel.SetDock(back, System.Windows.Controls.Dock.Right);
        header.Children.Add(back);
        header.Children.Add(info);
        DockPanel.SetDock(header, System.Windows.Controls.Dock.Top);
        layout.Children.Add(header);
        layout.Children.Add(page);
        Content = layout;
        back.Click += (_, _) =>
        {
            visited.Clear();
            page.Source = new Uri(origin + Applications);
        };
        Closed += (_, _) => { closed = true; page.Dispose(); };
        Loaded += async (_, _) =>
        {
            try
            {
                info.Text = T("Sign in to Gitea to find PRadar. Authorization will open in your default browser.");
                page.CreationProperties = new CoreWebView2CreationProperties
                {
                    UserDataFolder = Path.Combine(Data, "GiteaSetup"),
                    IsInPrivateModeEnabled = true
                };
                await page.EnsureCoreWebView2Async();
                if (closed) return;
                var browser = page.CoreWebView2;
                browser.Settings.IsPasswordAutosaveEnabled = false;
                browser.Settings.IsGeneralAutofillEnabled = false;
                browser.Settings.AreDevToolsEnabled = false;
                browser.Settings.IsWebMessageEnabled = false;
                browser.DownloadStarting += (_, e) => e.Cancel = true;
                browser.NewWindowRequested += (_, e) => e.Handled = true;
                browser.NavigationStarting += (_, e) =>
                {
                    if (!Uri.TryCreate(e.Uri, UriKind.Absolute, out var next) ||
                        next.Scheme != "https" || next.UserInfo.Length != 0)
                        e.Cancel = true;
                    else
                    {
                        Title = "PRadar · " + next.Authority;
                        info.Text = T("Sign in to Gitea to find PRadar. Authorization will open in your default browser.");
                    }
                };
                browser.NavigationCompleted += async (_, e) =>
                {
                    if (closed) return;
                    if (!e.IsSuccess) { info.Text = T("Could not open Gitea settings. Click Applications to retry."); return; }
                    try { await Inspect(); }
                    catch (Exception) { if (!closed) info.Text = T("Could not open Gitea settings. Click Applications to retry."); }
                };
                back.IsEnabled = true;
                page.Source = new Uri(origin + Applications);
            }
            catch (Exception)
            {
                info.Text = Accounts.Local(
                    "WebView2 is unavailable. Enter an OAuth Client ID or personal token under Advanced.",
                    "无法启动 WebView2。可在「高级」中填写 OAuth Client ID 或使用个人令牌。",
                    "無法啟動 WebView2。可在「進階」中填寫 OAuth Client ID 或使用個人權杖。");
            }
        };
    }

    private async System.Threading.Tasks.Task Inspect()
    {
        var url = page.Source;
        if (url == null || url.GetLeftPart(UriPartial.Authority) != origin ||
            !Regex.IsMatch(url.AbsolutePath, @"^/user/settings/applications(?:/oauth2(?:/[0-9]+)?)?/?$")) return;
        string script = Script.Replace("__ORIGIN__", origin);
        var json = await page.ExecuteScriptAsync(script);
        if (closed || page.Source != url) return;
        var value = JsonSerializer.Deserialize<string>(json) ?? "";
        if (Guid.TryParseExact(value, "D", out _))
        {
            ClientId = value;
            DialogResult = true;
        }
        else if (value.StartsWith("edit:") && ulong.TryParse(value[5..], out var id) && visited.Add(value))
            page.Source = new Uri(origin + Applications + "/oauth2/" + id);
        else if (value == "review")
            info.Text = T("Review the PRadar settings below and confirm creation on Gitea. PRadar will continue automatically.");
        else info.Text = T("Open the PRadar public application with callback http://127.0.0.1/ or ask your administrator to enable sign-in.");
    }

    private const string Script = """

        (() => {
          if (location.origin !== '__ORIGIN__') return '';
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
        """;
}

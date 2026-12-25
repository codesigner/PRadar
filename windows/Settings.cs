using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using static PRadar.Ui;

namespace PRadar;

sealed partial class Shell
{
    Action<int>? selectSettings;
    Action? pauseChanged;

    static TextBlock Caption(string key, bool small = false) => new()
    {
        Text = T(key), Foreground = small ? Dim : Ink, FontSize = small ? 12 : 13,
        TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center,
        Margin = new(0, 4, 0, 4)
    };

    static Button Command(string label, Action action, bool enabled = true)
    {
        Button b = new()
        {
            Content = T(label), Padding = new(11, 5, 11, 5), Margin = new(0, 4, 6, 4),
            HorizontalAlignment = HorizontalAlignment.Left, IsEnabled = enabled
        };
        b.Click += (_, _) => action();
        return b;
    }

    static DockPanel SettingRow(string title, FrameworkElement option)
    {
        DockPanel row = new() { Margin = new(0, 4, 0, 4) };
        DockPanel.SetDock(option, System.Windows.Controls.Dock.Right);
        row.Children.Add(option);
        row.Children.Add(Caption(title));
        return row;
    }

    static Border Section(string title, params FrameworkElement[] controls)
    {
        var area = new StackPanel();
        var header = Caption(title);
        header.FontWeight = FontWeights.SemiBold;
        header.FontSize = 14;
        header.Margin = new(0, 0, 0, 7);
        area.Children.Add(header);
        foreach (var control in controls) area.Children.Add(control);
        return new Border
        {
            Child = area, Background = Dark ? ColorBrush(49, 49, 53) : Brushes.White,
            BorderThickness = new(1), BorderBrush = Line, CornerRadius = new(11),
            Padding = new(16, 13, 16, 13), Margin = new(0, 0, 0, 12), VerticalAlignment = VerticalAlignment.Top
        };
    }

    static CheckBox ToggleSetting(string label, bool state, Action<bool> changed)
    {
        var check = new CheckBox { Content = T(label), IsChecked = state, Foreground = Ink, Margin = new(0, 3, 0, 3) };
        check.Click += (_, _) => { changed(check.IsChecked == true); SavePrefs(); };
        return check;
    }

    static ComboBox Choice(string[] labels, int index, Action<int> changed)
    {
        ComboBox combo = new() { ItemsSource = labels, SelectedIndex = index, MinWidth = 104 };
        combo.SelectionChanged += (_, _) =>
        {
            if (combo.SelectedIndex < 0) return;
            changed(combo.SelectedIndex);
            SavePrefs();
        };
        return combo;
    }

    void Settings(int selection = -1)
    {
        if(selection<0 && Prefs.Update!="")selection=3;
        if (preferences != null)
        {
            if (preferences.WindowState == WindowState.Minimized) preferences.WindowState = WindowState.Normal;
            preferences.Activate();
            if(selection>=0)selectSettings?.Invoke(selection);
            return;
        }
        inbox.DismissPreview();
        Window win = new()
        {
            Owner = this, WindowStartupLocation = WindowStartupLocation.CenterScreen,
            Title = "PRadar  ·  " + T("Settings"), ShowInTaskbar = false, Icon = Icon,
            Background = Surface, Foreground = Ink, Width = 492, Height = Math.Min(700, SystemParameters.WorkArea.Height - 24),
            MinWidth = 452, MinHeight = 350, UseLayoutRounding = true
        };
        var panel = new DockPanel();
        var group = new UniformGrid { Rows = 1, Columns = 4 };
        var segmented = new Border { Background = Line, Child = group, CornerRadius = new(9), Padding = new(2), Margin = new(0, 0, 0, 14) };
        DockPanel.SetDock(segmented, System.Windows.Controls.Dock.Top);
        panel.Children.Add(segmented);
        var scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        panel.Children.Add(scroll);
        win.Content = new Border { Padding = new(16, 16, 16, 4), Background = Surface, Child = panel };
        var labels = new[] { "General", "Sidebar", "Notifications", "About" };
        void Select(int index)
        {
            for (int i = 0; i < group.Children.Count; i++)
            {
                var button = (Button)group.Children[i];
                button.Background = i != index ? Brushes.Transparent : Dark ? ColorBrush(65, 65, 70) : Brushes.White;
                button.Foreground = i == index ? Ink : Dim;
                button.FontWeight = i == index ? FontWeights.SemiBold : FontWeights.Normal;
            }
            updateAbout = null;
            pauseChanged = null;
            scroll.Content = index switch
            {
                1 => SidebarSettings(), 2 => NotificationSettings(), 3 => AboutSettings(), _ => GeneralSettings()
            };
            scroll.ScrollToTop();
        }
        for (int i = 0; i < labels.Length; i++)
        {
            int index = i;
            var b = Command(labels[i], () => Select(index));
            b.HorizontalAlignment = HorizontalAlignment.Stretch;
            b.Padding = new(3, 6, 3, 6);
            b.Margin = new(0);
            b.BorderThickness = new(0);
            b.FontSize = 13;
            group.Children.Add(b);
        }
        selectSettings = Select;
        Select(Math.Max(0,selection));
        win.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) { e.Handled = true; win.Close(); }
        };
        win.Closed += (_, _) => { updateAbout = null; pauseChanged=null; preferences = null; selectSettings = null; };
        preferences = win;
        win.Show();
    }

    FrameworkElement GeneralSettings()
    {
        int[] seconds = [30, 60, 180, 300];
        var interval = Choice(seconds.Select(n => n == 30 ? T("30 seconds") : n / 60 + T("m")).ToArray(),
            Array.IndexOf(seconds, Prefs.Interval), index =>
            {
                Prefs.Interval = seconds[index];
                nextSync = DateTime.UtcNow;
            });
        var startup = new CheckBox { Content = T("Open at login"), Foreground = Ink, IsEnabled = !Demo,
            VerticalAlignment = VerticalAlignment.Center };
        try { startup.IsChecked = !Demo && Startup.Enabled; }
        catch (Exception e) { startup.ToolTip = e.Message; startup.IsEnabled = false; }
        startup.Click += (_, _) =>
        {
            try { Startup.Enabled = startup.IsChecked == true; }
            catch (Exception e)
            {
                startup.IsChecked = startup.IsChecked != true;
                MessageBox.Show(preferences!, e.Message, "PRadar", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        };
        var startupRow = new DockPanel();
        var startupSettings = Command(Zh ? "Open Login Items" : "Startup apps", () => Launch("ms-settings:startupapps"));
        DockPanel.SetDock(startupSettings, System.Windows.Controls.Dock.Right);
        startupRow.Children.Add(startupSettings);
        startupRow.Children.Add(startup);
        string logs = !Zh ? "Open diagnostic logs" : T("Accounts") == "账号" ? "打开诊断日志" : "開啟診斷記錄";
        var general = Section("General", startupRow, dock.ShortcutSettings(), SettingRow("Sync interval", interval),
            Command(logs, () => {
                try { System.IO.Directory.CreateDirectory(SyncLog.DirectoryPath); Launch(SyncLog.DirectoryPath); }
                catch(Exception ex) when(ex is UnauthorizedAccessException or System.IO.IOException)
                { MessageBox.Show(ex.Message, "PRadar"); }
            }));
        string safety = !Zh ? "Windows protects saved credentials with DPAPI for your Windows user account."
            : T("Accounts") == "账号" ? "登录凭据通过 Windows DPAPI 加密，仅当前 Windows 用户可解密。"
            : "登入憑證透過 Windows DPAPI 加密，僅目前的 Windows 使用者可解密。";
        string names = string.Join("\n", accounts.Sources.Select(s => $"@{s.Login} · {s.Host}"));
        var accountArea = Section("Accounts", SettingRow(names == "" ? "Connect your accounts" : names,
            Command("Accounts", ManageAccounts, !Demo)), Caption(safety, true));
        var keys = Section("Keyboard", Caption("↑ ↓ Select   Space Preview   ↩ Open   D Done   Esc Close"),
            Caption($"Ctrl + R   {T("Refresh")}       Ctrl + ,   {T("Settings")}", true));
        return new StackPanel { Children = { general, accountArea, keys } };
    }

    FrameworkElement SidebarSettings() => new StackPanel
    {
        Children =
        {
            Section("Sidebar", dock.Settings()),
            Section("Preview",
                ToggleSetting("Preview PRs on hover", Prefs.Hover, yes => Prefs.Hover = yes),
                ToggleSetting("Show author avatars", Prefs.Avatars, yes => { Prefs.Avatars = yes; inbox.Refresh(); }))
        }
    };

    FrameworkElement NotificationSettings()
    {
        string[] hours = Enumerable.Range(0, 24).Select(h => $"{h:00}:00").ToArray();
        var schedule = new StackPanel { Visibility = Prefs.WorkHours ? Visibility.Visible : Visibility.Collapsed };
        schedule.Children.Add(SettingRow("From", Choice(hours, Prefs.From, i => Prefs.From = i)));
        schedule.Children.Add(SettingRow("Until", Choice(hours, Prefs.Until, i => Prefs.Until = i)));
        var pause = new WrapPanel();
        void RenderPause()
        {
            pause.Children.Clear();
            if (Prefs.Pause > DateTime.Now)
                pause.Children.Add(Command(T("Resume now") + " · " + Prefs.Pause.ToString("t"), () => PauseFor(0)));
            else
            {
                pause.Children.Add(Caption(T("Pause notifications") + "    "));
                pause.Children.Add(Command("30 minutes", () => PauseFor(30)));
                pause.Children.Add(Command("1 hour", () => PauseFor(60)));
            }
        }
        pauseChanged=RenderPause;
        RenderPause();
        var alerts = ToggleSetting("Enable desktop notifications", Prefs.Alerts, yes => { Prefs.Alerts = yes; Update(); });
        alerts.IsEnabled = notices.Available;
        if (!notices.Available && !Demo) alerts.Content = T("Enable desktop notifications") + " · " + T("Unavailable");
        var system = Command("Notification settings", () => Launch("ms-settings:notifications"));
        var section = Section("Notifications", alerts, system,
            ToggleSetting("Mute weekends", Prefs.Weekdays, yes => Prefs.Weekdays = yes),
            ToggleSetting("Work hours only", Prefs.WorkHours, yes =>
            {
                Prefs.WorkHours = yes;
                schedule.Visibility = yes ? Visibility.Visible : Visibility.Collapsed;
            }), schedule, pause);
        var muted = Section("Muted repositories",
            Caption("Muted repositories are hidden from queues, badges and notifications.", true), inbox.MutedSettings());
        return new StackPanel { Children = { section, muted } };
    }

    FrameworkElement AboutSettings()
    {
        var identity = new StackPanel();
        var brand = Caption("PRadar   " + VersionName);
        brand.FontSize = 18;
        brand.FontWeight = FontWeights.Bold;
        identity.Children.Add(brand);
        identity.Children.Add(Caption("Never miss a review.", true));
        var heading = new DockPanel { Margin = new(0, 0, 0, 10) };
        heading.Children.Add(new Image { Source = Icon, Width = 62, Height = 62, Margin = new(0, 0, 12, 0) });
        heading.Children.Add(identity);
        var status = new StackPanel();
        void Postpone(bool skip)
        {
            if (skip) Prefs.Skip = Prefs.Update;
            Prefs.Update = "";
            Prefs.ReleaseNotes = "";
            Prefs.NextCheck = DateTime.UtcNow.AddDays(1);
            SavePrefs();
            Update();
            updateAbout?.Invoke();
        }
        updateAbout = () =>
        {
            status.Children.Clear();
            var check = Command("Check now", async () => await CheckUpdates(true), !checking && !Demo);
            status.Children.Add(SettingRow(checking ? "…" : message, check));
            if (Prefs.Update.Length == 0) return;
            var version = Prefs.Update;
            var actions = new WrapPanel();
            actions.Children.Add(Command("Get update", () => Launch(Download(version))));
            actions.Children.Add(Command("Skip version", () => Postpone(true)));
            actions.Children.Add(Command("Tomorrow", () => Postpone(false)));
            status.Children.Add(Caption(version));
            if(!string.IsNullOrWhiteSpace(Prefs.ReleaseNotes))
                status.Children.Add(new TextBox { Text=Prefs.ReleaseNotes, IsReadOnly=true,
                    TextWrapping=TextWrapping.Wrap, Background=Brushes.Transparent, BorderThickness=new(0),
                    Padding=new(0), MaxHeight=190, VerticalScrollBarVisibility=ScrollBarVisibility.Auto });
            status.Children.Add(actions);
        };
        updateAbout();
        var links = new WrapPanel();
        links.Children.Add(Command("GitHub", () => Launch(Project)));
        links.Children.Add(Command("Send feedback", () => Launch(Project + "/issues/new/choose")));
        return Section("About", heading, ToggleSetting("Check daily for updates", Prefs.Automatic, yes => Prefs.Automatic = yes), status, links);
    }
}

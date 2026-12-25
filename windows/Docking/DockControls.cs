using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using Screen = System.Windows.Forms.Screen;
using static PRadar.Ui;

namespace PRadar;

internal sealed partial class Dock
{
    private static Window PlainWindow() => new()
    {
        WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize,
        Background = Brushes.Transparent, AllowsTransparency = true,
        WindowStartupLocation = WindowStartupLocation.Manual, ShowActivated = false,
        ShowInTaskbar = false, Topmost = true, Title = "PRadar"
    };
    private readonly Window grip = PlainWindow();
    private readonly Border stripe = new() { CornerRadius = new(3) };
    private readonly Border marker = new() { Width = 6, Height = 6, CornerRadius = new(3) };
    private readonly TextBlock badge = new() { FontSize = 10, FontWeight = FontWeights.Bold, Foreground = Brushes.White };
    private bool gripCompact;
    private int pending;
    private string state = "idle";

    public void SetStatus(int pending, string state)
    {
        bool pulse = this.pending < pending;
        this.pending = pending;
        this.state = state;
        stripe.Background = state switch
        {
            "error" => Brushes.OrangeRed, "mention" => Brushes.Orange, "direct" => Brushes.MediumPurple,
            "pending" => Brushes.DodgerBlue, _ => Brushes.White
        };
        marker.Background = stripe.Background;
        marker.Visibility = state is "direct" or "mention" or "error" ? Visibility.Visible : Visibility.Collapsed;
        badge.Text = pending > 99 ? "99+" : pending.ToString();
        if (badge.Parent is Border dot) dot.Visibility = pending > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (grip.Content is Border bar && !Compact)
        {
            byte opacity = bar.IsMouseOver ? (byte)195 : state == "idle" ? (byte)70 : (byte)140;
            bar.Background = ColorBrush(0, 0, 0, opacity);
            int inset = bar.IsMouseOver ? 3 : 4;
            stripe.Margin = CanPin ? new(inset,14,inset,14) : new(14,inset,14,inset);
        }
        if (pulse && grip.IsVisible && SystemParameters.ClientAreaAnimation && !Ui.Prefs.Quiet(DateTime.Now))
            grip.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1,.35,TimeSpan.FromMilliseconds(320)) { AutoReverse = true });
    }

    private static Image Logo()
    {
        var image = new Image { Width = 23, Height = 23 };
        var logo = Path.Combine(AppContext.BaseDirectory, "Resources", "GitEye.png");
        if (File.Exists(logo)) image.Source = new BitmapImage(new Uri(logo));
        return image;
    }

    private void BuildHandle()
    {
        gripCompact = Compact;
        if (stripe.Parent is Grid oldBar) oldBar.Children.Clear();
        if (badge.Parent is Border oldBadge) oldBadge.Child = null;
        if (!Compact)
        {
            marker.Margin = CanPin ? new(0,6,0,0) : new(0,0,6,0);
            marker.HorizontalAlignment = CanPin ? HorizontalAlignment.Center : HorizontalAlignment.Right;
            marker.VerticalAlignment = CanPin ? VerticalAlignment.Top : VerticalAlignment.Center;
            var indicator = new Grid { Children = { stripe, marker } };
            var bar = new Border { Child = indicator, CornerRadius = new(6), Cursor = Cursors.Hand,
                ToolTip = T(prefs.Hover ? "Hover to open PRadar" : "Click to open PRadar") };
            double Inward()
            {
                var p = System.Windows.Forms.Cursor.Position;
                return Side switch { "left" => p.X, "right" => -p.X, "top" => p.Y, _ => -p.Y };
            }
            double start = 0;
            bar.MouseLeftButtonDown += (_, _) => { start = Inward(); bar.CaptureMouse(); };
            bar.MouseMove += (_, e) =>
            {
                if (!bar.IsMouseCaptured || e.LeftButton != MouseButtonState.Pressed || Inward() - start <= Px(8)) return;
                bar.ReleaseMouseCapture();
                Open();
            };
            bar.MouseLeftButtonUp += (_, _) =>
            {
                if (!bar.IsMouseCaptured) return;
                bar.ReleaseMouseCapture();
                Open();
            };
            bar.MouseEnter += (_, _) =>
            {
                if (!waitingForExit) entered = Environment.TickCount64;
                SetStatus(pending, state);
            };
            bar.MouseLeave += (_, _) =>
            {
                entered = 0;
                waitingForExit = false;
                SetStatus(pending, state);
            };
            grip.Content = bar;
        }
        else
        {
            var rail = new StackPanel { Orientation = CanPin ? Orientation.Vertical : Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            string[] labels = ["Pending", "Review list", "Accounts", "Restore sidebar"];
            string[] glyphs = ["", "\uE9D5", "\uE77B", "\uE740"];
            for (int i = 0; i < 4; i++)
            {
                int item = i;
                var face = new Grid { Width = 36, Height = 36 };
                if (i == 0)
                {
                    face.Children.Add(Logo());
                    face.Children.Add(new Border { Background = Brushes.Crimson, CornerRadius = new(8), MinWidth = 15,
                        Height = 15, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                        Padding = new(3,0,3,0), Child = badge });
                }
                else face.Children.Add(new TextBlock { Text = glyphs[i], FontFamily = new("Segoe MDL2 Assets"), FontSize = 18,
                    Foreground = Ink, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
                if (i == 3)
                    rail.Children.Add(new Border { Width = CanPin ? 26 : 1, Height = CanPin ? 1 : 26, Margin = new(2), Background = Line });
                var tile = new Border { Child = face, Background = Brushes.Transparent, CornerRadius = new(9) };
                tile.MouseEnter += (_, _) => tile.Background = Line;
                tile.MouseLeave += (_, _) => tile.Background = Brushes.Transparent;
                var button = new Button { Content = tile, Width = 36, Height = 36, ToolTip = T(labels[i]),
                    Margin = new(1.5), Padding = new(0), Background = Brushes.Transparent, BorderThickness = new(0), Cursor = Cursors.Hand,
                    Template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) } };
                System.Windows.Automation.AutomationProperties.SetName(button, T(labels[i]));
                button.Click += (_, _) =>
                {
                    if (item == 3) Expand();
                    else
                    {
                        Open();
                        if (Authorizing?.Invoke() != true) RailSelected?.Invoke(item);
                    }
                };
                rail.Children.Add(button);
            }
            grip.Content = new Border { Background = Surface, BorderThickness = new(1), BorderBrush = Line,
                CornerRadius = new(12), Child = rail };
        }
        SetStatus(pending, state);
    }

    private FrameworkElement Choose(string key, string[] captions, int selected, Action<int> changed)
    {
        var row = new DockPanel { Margin = new(0,6,0,6) };
        var combo = new ComboBox { ItemsSource = captions, SelectedIndex = selected, Width = 168, Padding = new(6,4,6,4) };
        System.Windows.Automation.AutomationProperties.SetName(combo, T(key));
        combo.SelectionChanged += (_, _) => { if (combo.SelectedIndex >= 0) { changed(combo.SelectedIndex); Save(); } };
        DockPanel.SetDock(combo, System.Windows.Controls.Dock.Right);
        row.Children.Add(combo);
        row.Children.Add(new TextBlock { Text = T(key), VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, Foreground = Ink });
        return row;
    }

    public FrameworkElement ShortcutSettings()
    {
        var panel = new StackPanel();
        var warning = new TextBlock { Foreground = Brushes.DarkOrange, TextWrapping = TextWrapping.Wrap,
            Text = T("Shortcut unavailable. Choose another combination.") };
        void Refresh() => warning.Visibility = ShortcutUnavailable ? Visibility.Visible : Visibility.Collapsed;
        string[] keys = ["",..Hotkeys];
        panel.Children.Add(Choose("Show or hide sidebar", [T("Off"),..Hotkeys], Array.IndexOf(keys, prefs.Hotkey), i =>
        {
            prefs.Hotkey = keys[i];
            SetHotkey();
            Refresh();
        }));
        Refresh();
        panel.Children.Add(warning);
        return panel;
    }

    public FrameworkElement Settings()
    {
        var panel = new StackPanel();
        void Note(string key) => panel.Children.Add(new TextBlock
        {
            Text = T(key), Foreground = Dim, TextWrapping = TextWrapping.Wrap, Margin = new(0,2,0,6)
        });
        void Check(string key, bool current, Action<bool> change)
        {
            var box = new CheckBox { Content = T(key), IsChecked = current, Margin = new(0,2,0,2), Foreground = Ink };
            box.Click += (_, _) => { change(box.IsChecked == true); Save(); };
            panel.Children.Add(box);
        }
        var monitors = Screen.AllScreens;
        string[] ids = ["pointer","main",..monitors.Select(m => m.DeviceName)];
        string[] names = [T("Follow pointer"), T("Main display"), ..monitors.Select((m,i) => $"{i+1} · {m.Bounds.Width} × {m.Bounds.Height}")];
        if (!ids.Contains(prefs.Display))
        {
            ids = [..ids, prefs.Display];
            names = [..names, T("Disconnected · using main display")];
        }
        var directions = new StackPanel { Orientation = Orientation.Horizontal, Margin = new(0,6,0,6) };
        string[] arrows = ["←","→","↑","↓"];
        void Refresh()
        {
            int index = Array.IndexOf(Sides, Side);
            for (int j = 0; j < 4; j++)
            {
                var button = (Button)directions.Children[j];
                button.Background = index == j ? Brushes.DodgerBlue : Line;
                button.Foreground = index == j ? Brushes.White : Ink;
            }
        }
        panel.Children.Add(Choose("Display", names, Array.IndexOf(ids, prefs.Display), i =>
        {
            prefs.Display = ids[i];
            prefs.Locked = "";
            var destination = SelectScreen();
            if (Pinned || Compact) prefs.Locked = destination.DeviceName;
            Place(destination);
            Refresh();
        }));
        for (int i = 0; i < Sides.Length; i++)
        {
            var side = Sides[i];
            var button = new Button { Content = arrows[i], Width = 34, Height = 28, FontSize = 17, Margin = new(0,0,4,0),
                Padding = new(0), MinHeight = 0, MinWidth = 0, FontFamily = new("Segoe UI Symbol"),
                HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
                ToolTip = T(char.ToUpperInvariant(side[0]) + side.Substring(1)), BorderThickness = new(0) };
            System.Windows.Automation.AutomationProperties.SetName(button, (string)button.ToolTip);
            button.Click += (_, _) => { DockAt(screen, side); Refresh(); };
            directions.Children.Add(button);
        }
        Refresh();
        var reset = new Button { Content = T("Reset position"), Padding = new(8,3,8,3), Margin = new(4,0,0,0) };
        reset.Click += (_, _) =>
        {
            prefs.Positions.Clear();
            prefs.Sides.Clear();
            DockAt(screen, "left");
            Refresh();
        };
        directions.Children.Add(reset);
        panel.Children.Add(directions);
        Note("Drag the header to a screen edge.");
        Check("Allow dragging", prefs.Drag, value => prefs.Drag = value);
        Check("Remember position per display", prefs.PerDisplay, value =>
        {
            prefs.PerDisplay = value;
            DockAt(screen, Side);
        });
        Check("Open on hover", prefs.Hover, value =>
        {
            prefs.Hover = value;
            if (!value) hovering = false;
            if (!Compact) BuildHandle();
        });
        Note("Move away for half a second to close a hover preview. Click the handle to keep it open.");
        var warning = new TextBlock { Foreground = Brushes.DarkOrange, TextWrapping = TextWrapping.Wrap, Text = T("Gesture unavailable") };
        void Errors() => warning.Visibility = Integrate && prefs.Gestures && !touch.Available() ? Visibility.Visible : Visibility.Collapsed;
        Check("Two-finger edge swipe", prefs.Gestures, value =>
        {
            prefs.Gestures = value;
            if (Integrate) touch.Set(value ? hwnd : 0);
            Errors();
        });
        Note(!Zh ? "Gestures are processed on this PC. Only swipes from the left edge open the panel." :
            T("Accounts") == "账号" ? "手势仅在本机处理。只有从触控板左边缘向右滑动才能展开侧栏。" :
            "手勢僅在本機處理。只有從觸控板左邊緣向右滑動才能展開側欄。");
        Errors();
        panel.Children.Add(warning);
        return panel;
    }
}

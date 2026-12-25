using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Xml.Linq;
using KeyCode = System.Windows.Input.Key;

namespace PRadar;

internal sealed partial class Inbox
{
    static string T(string key) => Ui.T(key);
    static SolidColorBrush ColorOf(uint rgb, byte alpha = 255)
    {
        var b = new SolidColorBrush(Color.FromArgb(alpha, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));
        b.Freeze();
        return b;
    }
    static Brush Ink => Ui.Dark ? Brushes.WhiteSmoke : ColorOf(0x242528);
    static Brush Muted => ColorOf(Ui.Dark ? 0xB5B8BEu : 0x676B73u);
    static Brush Edge => ColorOf(Ui.Dark ? 0xFFFFFFu : 0u, 27);
    static Brush Surface => Ui.Dark ? ColorOf(0x303237) : Brushes.White;
    static Brush Accent => ColorOf(Ui.Dark ? 0x66B2FFu : 0x0878E5u);
    static Brush Green => ColorOf(Ui.Dark ? 0x63D991u : 0x098443u);
    static Brush Red => ColorOf(Ui.Dark ? 0xFF8585u : 0xCB3636u);
    static readonly FontFamily Symbols = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    static TextBlock Text(string caption, double size = 12, Brush? color = null, bool bold = false) => new()
    {
        Text = caption, Foreground = color ?? Ink, FontSize = size, VerticalAlignment = VerticalAlignment.Center,
        FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal, TextTrimming = TextTrimming.CharacterEllipsis
    };

    static TextBlock Glyph(string glyph, Brush? color = null, double size = 14)
    {
        var label = Text(glyph, size, color);
        label.FontFamily = Symbols;
        label.TextAlignment = TextAlignment.Center;
        label.TextTrimming = TextTrimming.None;
        return label;
    }

    // Use the final child to fill spare width; right-hand commands never truncate.
    static DockPanel Line(UIElement fill, params FrameworkElement[] right)
    {
        DockPanel panel = new();
        foreach (var c in right.Reverse())
        {
            DockPanel.SetDock(c, System.Windows.Controls.Dock.Right);
            panel.Children.Add(c);
        }
        panel.Children.Add(fill);
        return panel;
    }
    static DockPanel Prefix(UIElement first, UIElement rest)
    {
        DockPanel panel = new();
        panel.Children.Add(first);
        panel.Children.Add(rest);
        return panel;
    }

    static StackPanel Row(params UIElement[] elements)
    {
        StackPanel row = new() { Orientation = Orientation.Horizontal };
        foreach (var e in elements) row.Children.Add(e);
        return row;
    }

    static readonly ControlTemplate Plain = new(typeof(Button))
    {
        VisualTree = new FrameworkElementFactory(typeof(ContentPresenter))
    };
    static Button ActionButton(FrameworkElement body, string tip, Action action)
    {
        var button = new Button
        {
            Template = Plain, ToolTip = tip, Content = body, Cursor = Cursors.Hand, Focusable = false,
            VerticalContentAlignment = VerticalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            HorizontalAlignment = HorizontalAlignment.Stretch
        };
        AutomationProperties.SetName(button, tip);
        button.Click += (_, _) => action();
        return button;
    }
    static Button Icon(string symbol, string tip, Action action, Brush? color = null, double size = 15)
    {
        Border holder = new()
        {
            Width = 24, Height = 24, CornerRadius = new(6), Background = Brushes.Transparent, Child = Glyph(symbol, color ?? Muted, size)
        };
        holder.MouseEnter += (_, _) => holder.Background = Edge;
        holder.MouseLeave += (_, _) => holder.Background = Brushes.Transparent;
        return ActionButton(holder, T(tip), action);
    }

    static readonly Dictionary<string, Geometry> Logos = new();
    internal static FrameworkElement Logo(string service)
    {
        if (!Logos.TryGetValue(service, out var path))
        {
            try
            {
                var xml = XElement.Load(Path.Combine(AppContext.BaseDirectory, "Resources", service.ToLowerInvariant() + ".svg"));
                path = Geometry.Parse(xml.Descendants().First(x => x.Name.LocalName == "path").Attribute("d")!.Value);
                path.Freeze();
                Logos.Add(service, path);
            }
            catch (Exception) { return Text(service + " ", 11, Muted); }
        }
        return new System.Windows.Shapes.Path
        {
            Data = path, Stretch = Stretch.Uniform, Fill = service == "GitHub" ? Ink : ColorOf(0x22B844),
            Width = 14, Height = 14, Margin = new Thickness(0, 0, 5, 0), ToolTip = service
        };
    }

    readonly Dock dock;
    readonly StackPanel tabs = new();
    readonly TextBlock retryCountdown = Text("", 11, Muted);
    bool renderedAvatars, renderedMultiple;
    readonly StackPanel cards = new() { Margin = new(1, 11, 1, 1) };
    readonly ScrollViewer scroll = new()
    {
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        Focusable = false, PanningMode = PanningMode.VerticalOnly
    };
    readonly Grid display = new();
    readonly ProgressBar syncLine = new()
    {
        Height = 4, MinHeight = 0, VerticalAlignment = VerticalAlignment.Bottom,
        Foreground = Accent, Visibility = Visibility.Hidden
    };
    readonly ProgressBar initialProgress = new() { Height = 6, MinHeight = 0, Foreground = Accent };
    readonly TextBlock initialStage = Wrapped("", 12.5, Ink, false, 2);
    readonly TextBlock initialCount = Text("", 12, Muted);
    readonly StackPanel initialSync = new() { VerticalAlignment = VerticalAlignment.Center, MaxWidth = 285, Margin = new(9, 0, 9, 0) };
    readonly Dictionary<string, Border> views = [];
    readonly List<(TextBlock label, long time)> times = [];
    string? selected;
    // Widths include the shell's 8-DIP padding and one-DIP outline on each side.
    bool Tiny => ActualWidth + 18 < 240;
    bool Slim => ActualWidth + 18 < 320;
    bool Narrow => ActualWidth + 18 < 460;
    int widthMode = -1;

    public Inbox(Accounts accounts, Dock dock)
    {
        this.accounts = accounts;
        this.dock = dock;
        DockPanel root = new();
        var head = new Grid();
        head.Children.Add(new Border { Child = tabs, Padding = new(0, 0, 0, 9), BorderThickness = new(0, 0, 0, 1), BorderBrush = Edge });
        head.Children.Add(syncLine);
        DockPanel.SetDock(head, System.Windows.Controls.Dock.Top);
        root.Children.Add(head);
        root.Children.Add(display);
        initialStage.Height = 2 * initialStage.LineHeight;
        initialStage.TextAlignment = TextAlignment.Center;
        initialStage.Margin = new(0, 12, 0, 6);
        initialCount.TextAlignment = TextAlignment.Center;
        initialCount.Margin = new(0, 7, 0, 0);
        initialCount.Height = 19;
        initialSync.Children.Add(Owl());
        initialSync.Children.Add(initialStage);
        initialSync.Children.Add(initialProgress);
        initialSync.Children.Add(initialCount);
        accounts.ProgressChanged += UpdateProgress;
        scroll.Content = cards;
        scroll.ScrollChanged += (_, e) => { if (e.VerticalChange != 0) DismissPreview(); };
        Content = root;
        SizeChanged += (_, _) =>
        {
            int mode = Tiny ? 0 : Slim ? 1 : Narrow ? 2 : ActualWidth < 560 ? 3 : 4;
            if (mode != widthMode) { widthMode = mode; Render(); }
        };
        IsVisibleChanged += (_, _) => { if (!IsVisible) ResetSelection(); };
        PreviewMouseDown += (_, e) => {
            if (e.OriginalSource is Visual v && PresentationSource.FromVisual(v)==PresentationSource.FromVisual(this))
                DismissPreview();
        };
        Refresh();
    }

    static Image Owl() => new()
    {
        Source = new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Resources", "GitEye.png"))),
        Width = 60, Height = 60
    };

    // Progress packets update only existing controls. The queue, scroll offset and
    // preview remain untouched, including during the transition to a known total.
    void UpdateProgress()
    {
        if (!Dispatcher.CheckAccess()) { Dispatcher.InvokeAsync(UpdateProgress); return; }
        bool empty = rows.Count == 0;
        syncLine.Visibility = Ui.Busy && !empty ? Visibility.Visible : Visibility.Hidden;
        if (!Ui.Busy) return;
        var (text, done, total) = accounts.Progress;
        string stage = string.IsNullOrWhiteSpace(text) ? T("Syncing…") : text;
        var bar = empty ? initialProgress : syncLine;
        bar.IsIndeterminate = total <= 0;
        bar.Maximum = Math.Max(1, total);
        bar.Value = Math.Clamp(done, 0, bar.Maximum);
        bar.ToolTip = stage;
        AutomationProperties.SetName(bar, stage);
        if (!empty) return;
        initialStage.Text = stage;
        initialStage.ToolTip = bar.ToolTip;
        initialCount.Text = total > 0 ? $"{(int)(100 * bar.Value / total)}%" : "";
    }

    public void SelectQueue(bool reviews)
    {
        this.reviews = reviews;
        ResetFilters();
    }

    public void ShowCurrent()
    {
        if (!IsVisible) SelectQueue(false);
    }

    public void SetRetryTime(DateTime nextSyncUtc)
    {
        double seconds = Math.Max(0, Math.Ceiling((nextSyncUtc - DateTime.UtcNow).TotalSeconds));
        retryCountdown.Text = seconds > 0 ? $"{(int)(seconds / 60)}:{seconds % 60:00}" : "";
    }

    void ResetFilters()
    {
        tab = Queue.Pending;
        kind = account = platform = repo = null;
        ChangeView();
    }

    void ChangeView()
    {
        ResetSelection();
        scroll.ScrollToTop();
        Render();
    }

    void Select(string? id)
    {
        if (selected != null && views.TryGetValue(selected, out var prev)) prev.BorderBrush = Edge;
        selected = id;
        if (id != null && views.TryGetValue(id, out var next))
        {
            next.BorderBrush = Accent;
            next.BringIntoView();
        }
    }

    public void ResetSelection()
    {
        DismissPreview();
        Select(null);
    }

    public bool Key(KeyCode key, bool repeat = false)
    {
        if(picking){
            if(key==KeyCode.Escape){DismissPicker();return true;}
            return false;
        }
        if (repeat && key is KeyCode.Space or KeyCode.Return or KeyCode.D or KeyCode.Escape) return true;
        if (key == KeyCode.Escape && PreviewOpen) { DismissPreview(); return true; }
        if (rows.Count == 0 || Keyboard.Modifiers != ModifierKeys.None) return false;
        int index = rows.FindIndex(e => e.Id == (previewId ?? selected));
        var item = rows[Math.Max(0, index)];
        switch (key)
        {
            case KeyCode.Up:
            case KeyCode.Down:
                DismissPreview();
                Select(rows[Math.Clamp(index + (key == KeyCode.Down ? 1 : -1), 0, rows.Count - 1)].Id);
                return true;
            case KeyCode.Space:
                Select(item.Id);
                if (previewId == item.Id) DismissPreview();
                else
                {
                    // Finish any selection-induced scroll before attaching the popover.
                    scroll.UpdateLayout();
                    Preview(item, false);
                }
                return true;
            case KeyCode.Return when index >= 0:
                DismissPreview();
                OpenItem(item);
                return true;
            case KeyCode.D when index >= 0 && !item.Roster && !Handled(item):
                Toggle(item);
                Select(rows.Count == 0 ? null : rows[Math.Min(index, rows.Count - 1)].Id);
                return true;
            default: return false;
        }
    }

    Button Tab(string title, string icon, int count, bool second)
    {
        bool active = reviews == second;
        var label = Text($"{title} {count}", 12.5, active ? Ink : Muted, active);
        label.TextAlignment = TextAlignment.Center;
        FrameworkElement content;
        if (Tiny)
        {
            content = Row(Glyph(icon, active ? Accent : Muted), Text(" " + count, 12, active ? Accent : Muted));
            content.HorizontalAlignment = HorizontalAlignment.Center;
        }
        else content = new Viewbox { StretchDirection = StretchDirection.DownOnly, Child = label };
        var holder = new Border
        {
            Child = content, CornerRadius = new(6), Height = 24, Padding = new(4, 1, 4, 1),
            Background = active ? Surface : Brushes.Transparent, BorderBrush = active ? Edge : Brushes.Transparent, BorderThickness = new(1)
        };
        return ActionButton(holder, label.Text, () => { reviews = second; ChangeView(); });
    }

    void Render(bool sync = false)
    {
        var (pending, other) = Filter();
        var next = reviews ? other : pending;
        bool multiple = accounts.Sources.Count > 1;
        bool keep = sync && rows.Count > 0 && rows.Count == next.Count &&
            renderedAvatars == Ui.Avatars && renderedMultiple == multiple &&
            rows.Zip(next).All(p => p.First.SameCard(p.Second));
        if (!keep)
        {
            DismissPreview();
            rows = next;
            renderedAvatars = Ui.Avatars;
            renderedMultiple = multiple;
        }
        if (rows.All(e => e.Id != selected)) selected = null;
        tabs.Children.Clear();
        string title = T(tab.ToString());
        var group = new UniformGrid { Rows = 1, Columns = 2 };
        group.Children.Add(Tab(title, tab == Queue.Done ? "\uE73E" : "\uE823", pending.Count, false));
        group.Children.Add(Tab(T("Review list"), "\uE8FD", other.Count, true));
        List<string> labels = [];
        if (repo != null) labels.Add(repo);
        if (platform != null) labels.Add(platform);
        if (account != null && accounts.Sources.FirstOrDefault(Matches) is { } source) labels.Add(Label(source));
        if (!reviews && kind != null) labels.Add(KindName(kind));
        if (!reviews && tab != Queue.Pending) labels.Add(title);
        Button? filter = null;
        filter = Icon("\uE71C", "Filters", () => ShowMenu(Filters(), filter!), labels.Count > 0 ? Accent : Ink);
        filter.Margin = new(4, 0, 0, 0);
        tabs.Children.Add(Line(new Border { Child = group, Background = Edge, CornerRadius = new(7), Padding = new(1) }, filter));
        if (labels.Count > 0)
        {
            var reset = ActionButton(Line(Text(string.Join(" · ", labels), 11, Accent), Glyph("\uE711", Accent, 11)), T("Reset filters"), ResetFilters);
            reset.Margin = new(4, 5, 4, 0);
            tabs.Children.Add(reset);
        }
        var errors = accounts.Sources.Where(s => !string.IsNullOrEmpty(s.Error))
            .Select(s => (accounts.Sources.Count > 1 ? Label(s)+" · " : "") + s.Error).ToArray();
        if (errors.Length > 0 && !Ui.Busy)
        {
            var warning = Wrapped(string.Join("\n", errors), 11.5, Ink, false, Tiny ? 3 : 2);
            warning.ToolTip = warning.Text;
            var retry = ActionButton(Text(T("Retry"), 11.5, Accent, true), T("Retry"), () => RetryRequested?.Invoke());
            retry.Margin = new(0, 0, 8, 0);
            if (retryCountdown.Parent is Panel parent) parent.Children.Remove(retryCountdown);
            var retryRow = Row(retry, retryCountdown);
            retryRow.Margin = new(0, 3, 0, 0);
            tabs.Children.Add(new Border
            {
                Child = new StackPanel { Children = { warning, retryRow } }, Padding = new(7, 5, 7, 5), CornerRadius = new(7),
                Background = ColorOf(0xFF9600, 37), Margin = new(0, 6, 0, 0)
            });
        }
        UpdateProgress();
        // A refresh of the same PRs should not disturb keyboard selection, a preview
        // being read, or the user's scroll position, even when another account syncs.
        if (keep) return;
        times.Clear();
        views.Clear();
        cards.Children.Clear();
        display.Children.Clear();
        if (rows.Count == 0 && Ui.Busy)
        {
            display.Children.Add(initialSync);
            return;
        }
        if (rows.Count == 0)
        {
            bool error = errors.Length > 0;
            var message = Text(T(error ? "Waiting to retry" : reviews ? "No other PRs to review"
                : labels.Count == 0 ? "You're all caught up" : "No matching events"), 13, Muted);
            message.TextWrapping = TextWrapping.Wrap;
            message.TextAlignment = TextAlignment.Center;
            message.Margin = new(0, 12, 0, 0);
            var empty = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            if (error) empty.Children.Add(Glyph("\uE7BA", Muted, 30));
            else empty.Children.Add(Owl());
            if (accounts.Sources.Count == 0)
            {
                message.Text = T("Connect your accounts");
                var connect = new Button { Content = T("Accounts"), Margin = new(5, 12, 5, 0), Padding = new(10, 5, 10, 5),
                    HorizontalAlignment = HorizontalAlignment.Center };
                connect.Click += (_, _) => accounts.Show(Window.GetWindow(this));
                empty.Children.Add(message);
                empty.Children.Add(connect);
                display.Children.Add(empty);
                return;
            }
            empty.Children.Add(message);
            display.Children.Add(empty);
        }
        else
        {
            foreach (var item in rows)
            {
                var card = Card(item);
                views[item.Id] = card;
                cards.Children.Add(card);
            }
            display.Children.Add(scroll);
        }
    }
}

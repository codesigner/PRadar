using System;
using System.Collections.Generic;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;

namespace PRadar;

internal sealed partial class Inbox
{
    sealed record Details(string? Summary, int? Approvals, int? Changes, string? Ci);
    readonly Dictionary<string, (long Expires, Details Data)> details = [];
    readonly Dictionary<string, Task<Details?>> fetching = [];
    readonly Popup popup = new() { AllowsTransparency = true, StaysOpen = true, PopupAnimation = PopupAnimation.Fade };
    string? previewId;
    bool byHover;
    int generation;
    public bool PreviewOpen => popup.IsOpen;
    internal FrameworkElement? PreviewContent => popup.Child as FrameworkElement;
    public bool IsOverPopup => picking || activeMenu?.IsOpen == true || popup.IsOpen && popup.Child?.IsMouseOver == true;

    public void DismissPreview()
    {
        DismissPicker();
        bool restore = popup.IsOpen && popup.Child?.IsKeyboardFocusWithin == true;
        generation++;
        previewId = null;
        popup.IsOpen = false;
        popup.Child = null;
        popup.PlacementTarget = null;
        if (restore && IsVisible && Window.GetWindow(this) is { IsActive: true } owner)
            Keyboard.Focus(owner);
    }

    async void Schedule(Item item)
    {
        if (!Ui.Hover || PreviewOpen || picking || activeMenu != null) return;
        int version = ++generation;
        await Task.Delay(750);
        if (generation == version && Ui.Hover && IsVisible && !PreviewOpen && !picking && activeMenu == null &&
            Mouse.LeftButton == MouseButtonState.Released && views.TryGetValue(item.Id, out var view) && view.IsMouseOver)
            Preview(item, true);
    }

    async void Leave(Item item)
    {
        if (!PreviewOpen) { generation++; return; }
        if (!byHover || item.Id != previewId) return;
        int version = generation;
        await Task.Delay(350);
        if (version == generation && byHover && item.Id == previewId && !IsOverPopup &&
            (!views.TryGetValue(item.Id, out var view) || !view.IsMouseOver))
        {
            DismissPreview();
            var next = rows.Find(e => views[e.Id].IsMouseOver);
            if (next != null) Schedule(next);
        }
    }

    async Task<Details?> Fetch(Item item)
    {
        try
        {
            var result = Ui.DemoPreview ?? await accounts.PreviewAsync(item.Owner.Id, item.Repo, item.Number);
            return result?.Deserialize<Details>(Json);
        }
        catch (Exception) { return null; }
    }

    async Task<Details?> GetDetails(Item item)
    {
        if (details.TryGetValue(item.Pr, out var cached) && cached.Expires > Now) return cached.Data;
        if (!fetching.TryGetValue(item.Pr, out var load)) fetching[item.Pr] = load = Fetch(item);
        var value = await load;
        fetching.Remove(item.Pr);
        if (value != null && (events.Exists(x => x.Pr == item.Pr) || roster.Exists(x => x.Pr == item.Pr)))
            details[item.Pr] = (Now + 120, value);
        return value;
    }

    async void Preview(Item item, bool hover)
    {
        if (!views.TryGetValue(item.Id, out var target) || !IsVisible) return;
        DismissPreview();
        int version = generation;
        byHover = hover;
        previewId = item.Id;
        var area = new StackPanel();
        void Add(FrameworkElement view)
        {
            if (area.Children.Count > 0) view.Margin = new(0, 9, 0, 0);
            area.Children.Add(view);
        }
        Add(Line(Repo(item), Icon("\uE711", "Esc", DismissPreview, Ink, 12)));
        Add(Wrapped(item.Title, 14, Ink, true, 3));
        Add(Text($"@{item.Author} · {Local(item.Time):g}", 12, Muted));
        if (Stats(item) is { } stats) Add(stats);
        Add(new Border { Height = 1, Background = Edge });
        StackPanel body = new() { MinHeight = 150 };
        body.Children.Add(Text(T("Syncing…"), 12, Muted));
        Add(body);
        var open = ActionButton(new Border
        {
            Background = Accent, CornerRadius = new(6), Padding = new(12, 5, 12, 5),
            Child = Text(T("Open PR"), 12, Brushes.White, true)
        }, T("Open PR"), () => { DismissPreview(); OpenItem(item); });
        Add(Line(Text(Label(item.Owner), 11, Muted), open));
        var panel = new Border
        {
            Width = 360, Padding = new(16), BorderThickness = new(1), BorderBrush = Edge,
            Background = Ui.Surface, CornerRadius = new(15), Child = area,
            Effect = new DropShadowEffect { BlurRadius = 12, Opacity = 0.24, ShadowDepth = 2 }
        };
        var wrapper = new Border { Background = Brushes.Transparent, Padding = new(9), Child = panel };
        wrapper.MouseLeave += (_, _) => Leave(item);
        // The selectable description lives in a separate HWND. Forward the inbox
        // shortcuts but leave standard text selection and copying alone.
        panel.PreviewKeyDown += (_, e) => { if (!e.Handled) e.Handled = Key(e.Key, e.IsRepeat); };
        popup.Child = wrapper;
        popup.PlacementTarget = target;
        popup.Placement = dock.Side switch
        {
            "top" => PlacementMode.Bottom, "bottom" => PlacementMode.Top,
            "right" => PlacementMode.Left, _ => PlacementMode.Right
        };
        popup.IsOpen = true;
        var data = await GetDetails(item);
        if (version != generation || previewId != item.Id) return;
        body.Children.Clear();
        if (data == null) { body.Children.Add(Text(T("Preview unavailable"), 13, Muted)); return; }
        string status = T(data.Ci switch
        {
            "success" => "Passed", "failure" => "Failed", "pending" => "Pending", _ => "Unavailable"
        });
        var counts = Row();
        if (data.Approvals is int yes)
        {
            var label = Row(Glyph("\uE930", Green), Text($"  {yes}   ", 13));
            label.ToolTip = T("Approvals");
            counts.Children.Add(label);
        }
        if (data.Changes is int no)
        {
            var label = Row(Glyph("\uE8BD", Ink), Text("  " + no, 13));
            label.ToolTip = T("Changes requested");
            counts.Children.Add(label);
        }
        body.Children.Add(Line(Text("CI · " + status, 13, data.Ci == "failure" ? Red : Muted), counts));
        body.Children.Add(new TextBox
        {
            Text = string.IsNullOrWhiteSpace(data.Summary) ? T("No description") : data.Summary,
            IsReadOnly = true, TextWrapping = TextWrapping.Wrap, Background = Brushes.Transparent,
            BorderThickness = new(0), Padding = new(0), Foreground = Ink, Height = 130, Margin = new(0, 9, 0, 0),
            FontSize = 13, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        });
    }
}

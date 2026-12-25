using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace PRadar;

internal sealed partial class Inbox
{
    ContextMenu? activeMenu;
    Popup? picker;
    bool picking => picker?.IsOpen==true;
    void DismissPicker()
    {
        if(picker is {} current)current.IsOpen=false;
    }
    static MenuItem Option(string caption, Action run, bool check = false)
    {
        MenuItem item = new() { Header = caption.Replace("_", "__"), IsChecked = check };
        item.Click += (_, _) => run();
        return item;
    }

    void ShowMenu(ContextMenu menu, FrameworkElement owner, bool mouse = false)
    {
        DismissPreview();
        activeMenu = menu;
        menu.PlacementTarget = owner;
        menu.Placement = mouse ? PlacementMode.MousePoint : PlacementMode.Bottom;
        menu.Closed += (_, _) => { if (activeMenu == menu) activeMenu = null; };
        menu.IsOpen = true;
    }

    ContextMenu Filters()
    {
        var menu = new ContextMenu();
        var list = menu.Items;
        void SourceFilter(string? id, string? site)
        {
            account = id;
            platform = site;
            repo = null;
            ChangeView();
        }
        if (accounts.Sources.Count > 1)
        {
            list.Add(Option(T("All"), () => SourceFilter(null, null), account == null && platform == null));
            var sites = accounts.Sources.Select(Platform).Distinct().ToList();
            if (accounts.Sources.Count > 2 && sites.Count > 1)
                foreach (var site in sites)
                    list.Add(Option($"{site} · {events.Count(e => Platform(e.Owner) == site && Active(e))}",
                        () => SourceFilter(null, site), platform == site));
            foreach (var s in accounts.Sources)
                list.Add(Option($"{Label(s)} · {events.Count(e => e.Owner.Id == s.Id && Active(e))}",
                    () => SourceFilter(s.Id, null), s.Id == account));
            list.Add(new Separator());
        }
        MenuItem repos = new() { Header = T("Repository") };
        repos.Items.Add(Option(T("All"), () => { repo = null; ChangeView(); }, repo == null));
        foreach (var r in events.Concat(roster).Where(e => Matches(e.Owner)).Select(e => e.Repo).Distinct().Order(StringComparer.Ordinal))
            repos.Items.Add(Option(r, () => { repo = r; ChangeView(); }, repo == r));
        list.Add(repos);
        if (!reviews)
        {
            MenuItem sort = new() { Header = T("Sort") };
            string[] modes = ["Newest first", "Smart priority", "Oldest first", "Repository"];
            foreach (int i in Enumerable.Range(0, modes.Length))
                sort.Items.Add(Option(T(modes[i]), () => { history.Sort = i; history.Save(); ChangeView(); }, history.Sort == i));
            list.Add(sort);
            list.Add(new Separator());
            foreach (Queue q in Enum.GetValues<Queue>())
            {
                string label = T(q.ToString());
                if (q == Queue.Snoozed) label += " · " + events.Count(e => VisibleRow(e) && Snoozed(e));
                list.Add(Option(label, () => { tab = q; ChangeView(); }, tab == q));
            }
            list.Add(new Separator());
            list.Add(Option(T("All types"), () => { kind = null; ChangeView(); }, kind == null));
            foreach (string type in Kinds)
                list.Add(Option(KindName(type), () => { kind = type; ChangeView(); }, type == kind));
        }
        list.Add(new Separator());
        list.Add(Option(T("Reset filters"), ResetFilters));
        return menu;
    }

    ContextMenu CardMenu(Item e)
    {
        ContextMenu menu = new();
        var items = menu.Items;
        items.Add(Option(T("Open in browser"), () => OpenItem(e)));
        items.Add(Option(T("Preview"), () => Preview(e, false)));
        items.Add(Option(T("Mute repository"), () => { history.Muted.Add(e.Project); Rebuild(true); }));
        if (!e.Roster && !Handled(e))
            items.Add(Option(T(Unread(e) ? "Mark as read" : "Mark as unread"), () => Read(e, Unread(e))));
        if (!e.Roster && !e.Answered)
            items.Add(Option(T(Handled(e) ? "Reopen" : "Mark done"), () => Toggle(e)));
        return menu;
    }

    ContextMenu Reminder(Item item)
    {
        ContextMenu menu = new();
        var options = menu.Items;
        if (Snoozed(item)) options.Add(Option(T("Resume now"), () => Defer(item, null)));
        options.Add(Option(T("In 15 minutes"), () => Defer(item, DateTimeOffset.Now.AddMinutes(15))));
        options.Add(Option(T("In 1 hour"), () => Defer(item, DateTimeOffset.Now.AddHours(1))));
        if (DateTime.Now < DateTime.Today.AddHours(15))
            options.Add(Option(T("Today at 3 PM"), () => Defer(item, DateTime.Today.AddHours(15))));
        options.Add(Option(T("Tomorrow at 9 AM"), () => Defer(item, DateTime.Today.AddDays(1).AddHours(9))));
        options.Add(Option(T("Choose time…"), () => Dispatcher.InvokeAsync(()=>PickTime(item))));
        return menu;
    }

    void PickTime(Item item)
    {
        if(!IsVisible || !views.TryGetValue(item.Id,out var anchor))return;
        DismissPreview();
        var start = DateTimeOffset.Now.AddHours(1).LocalDateTime;
        var date = new DatePicker { SelectedDate = start, DisplayDateStart = DateTime.Today };
        var hour = new ComboBox { ItemsSource = Enumerable.Range(0, 24).Select(h => h.ToString("00")), SelectedIndex = start.Hour, Width = 65 };
        var minute = new ComboBox { ItemsSource = Enumerable.Range(0, 60).Select(m => m.ToString("00")), SelectedIndex = start.Minute, Width = 65 };
        var clock = Row(hour, Text("  :  "), minute);
        clock.Margin = new(0, 12, 0, 12);
        var accept = new Button { Content = T("Remind me"), IsDefault = true, Padding = new(6), HorizontalAlignment = HorizontalAlignment.Stretch };
        var cancel = new Button { Content = T("Cancel"), IsCancel = true, Padding = new(6), Margin = new(0, 0, 6, 0), HorizontalAlignment = HorizontalAlignment.Stretch };
        var actions = new UniformGrid { Rows = 1, Children = { cancel, accept } };
        var title=Text(T("Remind me"),14,Ink,true);
        title.Margin=new(0,0,0,10);
        StackPanel area = new() { Margin = new(14), Children = { title,date,clock,actions } };
        var frame=new Border { Width=288, CornerRadius=new(12), Background=Ui.Surface,
            BorderBrush=Edge, BorderThickness=new(1), Child=area };
        var dialog = new Popup {
            PlacementTarget=anchor, StaysOpen=false, AllowsTransparency=true,
            Placement=dock.Side switch {"left"=>PlacementMode.Right,"right"=>PlacementMode.Left,
                "top"=>PlacementMode.Bottom,_=>PlacementMode.Top},
            PopupAnimation=PopupAnimation.Fade, Child=frame
        };
        cancel.Click+=(_,_)=>dialog.IsOpen=false;
        area.PreviewKeyDown+=(_,e)=>{
            if(e.Key!=System.Windows.Input.Key.Escape || hour.IsDropDownOpen || minute.IsDropDownOpen || date.IsDropDownOpen)return;
            e.Handled=true;
            dialog.IsOpen=false;
        };
        dialog.Closed+=(_,_)=>{
            if(picker==dialog)picker=null;
            dialog.PlacementTarget=null;
            dialog.Child=null;
        };
        DateTime? SelectedDate()
        {
            if (date.SelectedDate is not DateTime chosen || hour.SelectedIndex < 0 || minute.SelectedIndex < 0) return null;
            var time = chosen.Date.AddHours(hour.SelectedIndex).AddMinutes(minute.SelectedIndex);
            return time > DateTime.Now && !TimeZoneInfo.Local.IsInvalidTime(time) ? time : null;
        }
        void Validate(object? _, EventArgs args) => accept.IsEnabled = SelectedDate() != null;
        hour.SelectionChanged += Validate;
        minute.SelectionChanged += Validate;
        date.SelectedDateChanged += Validate;
        accept.IsEnabled = SelectedDate() != null;
        accept.Click += (_, _) =>
        {
            if (SelectedDate() is DateTime time && time > DateTime.Now)
            {
                dialog.IsOpen=false;
                Defer(item, time);
            }
            else accept.IsEnabled = false;
        };
        picker=dialog;
        dialog.IsOpen=true;
        date.Focus();
    }
}
